// AXI4 Master DMA engine for FlashAttention.
// Supports INCR bursts (up to 16 beats per burst, 32-bit data bus).
// Chained bursts for transfers larger than 64 bytes.
// All AXI outputs are registered for clean handshake protocol.

`timescale 1ns/1ps

module fa_axi_master
    import fa_pkg::*;
(
    input  logic        clk,
    input  logic        rst_n,

    // AXI4 Master — Read
    output logic [63:0] m_axi_araddr,
    output logic [7:0]  m_axi_arlen,
    output logic [2:0]  m_axi_arsize,
    output logic [1:0]  m_axi_arburst,
    output logic        m_axi_arvalid,
    input  logic        m_axi_arready,
    input  logic [31:0] m_axi_rdata,
    input  logic [1:0]  m_axi_rresp,
    input  logic        m_axi_rlast,
    input  logic        m_axi_rvalid,
    output logic        m_axi_rready,

    // AXI4 Master — Write Address
    output logic [63:0] m_axi_awaddr,
    output logic [7:0]  m_axi_awlen,
    output logic [2:0]  m_axi_awsize,
    output logic [1:0]  m_axi_awburst,
    output logic        m_axi_awvalid,
    input  logic        m_axi_awready,
    // AXI4 Master — Write Data
    output logic [31:0] m_axi_wdata,
    output logic [3:0]  m_axi_wstrb,
    output logic        m_axi_wlast,
    output logic        m_axi_wvalid,
    input  logic        m_axi_wready,
    // AXI4 Master — Write Response
    input  logic [1:0]  m_axi_bresp,
    input  logic        m_axi_bvalid,
    output logic        m_axi_bready,

    // Command interface
    input  logic        cmd_valid,
    output logic        cmd_ready,
    input  logic [63:0] cmd_addr,
    input  logic [15:0] cmd_bytes,
    input  logic        cmd_is_write,

    // Read data output
    output logic        rd_data_valid,
    output logic [31:0] rd_data,
    output logic        rd_last,

    // Write data input
    input  logic        wr_data_valid,
    input  logic [31:0] wr_data,
    input  logic        wr_last,
    output logic        wr_data_ready,

    // Transfer complete
    output logic        dma_done
);

    typedef enum logic [2:0] {
        DMA_IDLE,
        DMA_READ,       // AR channel active, may transition to R
        DMA_R,          // Receiving R beats
        DMA_WRITE,      // AW channel active, may transition to W
        DMA_W,          // Sending W beats
        DMA_B           // Waiting for B response
    } dma_state_t;

    dma_state_t state_q;

    logic [63:0] cur_addr_q;
    logic [15:0] bytes_left_q;
    logic [7:0]  burst_len_q;
    logic [8:0]  beat_count_q;
    logic        is_write_q;

    // Phase tracking within each state
    logic        ar_done_q;  // AR handshake completed
    logic        aw_done_q;  // AW handshake completed

    function automatic logic [7:0] calc_burst_len(input logic [15:0] remaining);
        logic [15:0] max_bytes;
        max_bytes = AXI_MAX_BURST_LEN * AXI_BYTES_PER_BEAT;
        if (remaining >= max_bytes)
            return 8'(AXI_MAX_BURST_LEN - 1);
        else
            return 8'((remaining >> 2) - 1);
    endfunction

    // ============================================================
    // Main FSM — all outputs registered
    // ============================================================
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state_q       <= DMA_IDLE;
            cmd_ready     <= 1'b0;
            cur_addr_q    <= '0;
            bytes_left_q  <= '0;
            burst_len_q   <= '0;
            beat_count_q  <= '0;
            is_write_q    <= 1'b0;
            ar_done_q     <= 1'b0;
            aw_done_q     <= 1'b0;
            rd_data_valid <= 1'b0;
            rd_data       <= '0;
            rd_last       <= 1'b0;
            dma_done      <= 1'b0;
            wr_data_ready <= 1'b0;
            // AXI outputs
            m_axi_arvalid <= 1'b0;
            m_axi_araddr  <= '0;
            m_axi_arlen   <= '0;
            m_axi_arsize  <= 3'd2;
            m_axi_arburst <= 2'b01;
            m_axi_rready  <= 1'b0;
            m_axi_awvalid <= 1'b0;
            m_axi_awaddr  <= '0;
            m_axi_awlen   <= '0;
            m_axi_awsize  <= 3'd2;
            m_axi_awburst <= 2'b01;
            m_axi_wvalid  <= 1'b0;
            m_axi_wdata   <= '0;
            m_axi_wstrb   <= 4'hF;
            m_axi_wlast   <= 1'b0;
            m_axi_bready  <= 1'b0;
        end else begin
            // Default: clear pulse signals
            rd_data_valid <= 1'b0;
            dma_done      <= 1'b0;
            wr_data_ready <= 1'b0;

            case (state_q)
                // ====================================================
                DMA_IDLE: begin
                    cmd_ready <= 1'b1;
                    if (cmd_valid && cmd_ready) begin
                        cmd_ready    <= 1'b0;
                        cur_addr_q  <= cmd_addr;
                        bytes_left_q <= cmd_bytes;
                        is_write_q  <= cmd_is_write;
                        burst_len_q <= calc_burst_len(cmd_bytes);
                        beat_count_q <= '0;
                        ar_done_q   <= 1'b0;
                        aw_done_q   <= 1'b0;
                        if (cmd_is_write) begin
                            state_q <= DMA_WRITE;
                            m_axi_awaddr  <= cmd_addr;
                            m_axi_awlen   <= calc_burst_len(cmd_bytes);
                            m_axi_awvalid <= 1'b1;
                        end else begin
                            state_q <= DMA_READ;
                            m_axi_araddr  <= cmd_addr;
                            m_axi_arlen   <= calc_burst_len(cmd_bytes);
                            m_axi_arvalid <= 1'b1;
                        end
                    end
                end

                // ====================================================
                DMA_READ: begin
                    // Drive AR channel until handshake
                    if (!ar_done_q && m_axi_arready) begin
                        m_axi_arvalid <= 1'b0;
                        ar_done_q     <= 1'b1;
                    end
                    // Once AR done, enable rready and transition to R phase
                    if (ar_done_q) begin
                        m_axi_rready <= 1'b1;
                        state_q      <= DMA_R;
                    end
                end

                // ====================================================
                DMA_R: begin
                    if (m_axi_rvalid) begin
                        rd_data       <= m_axi_rdata;
                        rd_data_valid <= 1'b1;
                        beat_count_q  <= beat_count_q + 9'd1;
                        cur_addr_q    <= cur_addr_q + 64'd4;
                        bytes_left_q  <= bytes_left_q - 16'd4;

                        if (beat_count_q == burst_len_q) begin
                            // Last beat of this burst
                            if (bytes_left_q == 16'd4)
                                rd_last <= 1'b1;
                            else
                                rd_last <= 1'b0;

                            if (bytes_left_q <= 16'd4) begin
                                // Transfer complete
                                m_axi_rready <= 1'b0;
                                state_q      <= DMA_IDLE;
                                dma_done     <= 1'b1;
                            end else begin
                                // Chain to next burst
                                m_axi_rready  <= 1'b0;
                                beat_count_q  <= '0;
                                burst_len_q   <= calc_burst_len(bytes_left_q);
                                ar_done_q     <= 1'b0;
                                m_axi_araddr  <= cur_addr_q + 64'd4;
                                m_axi_arlen   <= calc_burst_len(bytes_left_q);
                                m_axi_arvalid <= 1'b1;
                                state_q       <= DMA_READ;
                            end
                        end else begin
                            rd_last <= (bytes_left_q == 16'd4);
                        end
                    end
                end

                // ====================================================
                DMA_WRITE: begin
                    // Drive AW channel until handshake
                    if (!aw_done_q && m_axi_awready) begin
                        m_axi_awvalid <= 1'b0;
                        aw_done_q     <= 1'b1;
                    end
                    // Once AW done, transition to W phase
                    if (aw_done_q) begin
                        state_q <= DMA_W;
                    end
                end

                // ====================================================
                DMA_W: begin
                    // Sample new wr_data only when:
                    //   - producer asserts wr_data_valid
                    //   - AXI bus is idle (no in-flight beat)
                    //   - we did not just complete a handshake last cycle
                    //     (gives producer one cycle to update wr_data after
                    //      seeing wr_data_ready pulse; otherwise we would
                    //      re-sample the stale combinational wr_data)
                    if (wr_data_valid && !m_axi_wvalid && !wr_data_ready) begin
                        m_axi_wvalid <= 1'b1;
                        m_axi_wdata  <= wr_data;
                        m_axi_wstrb  <= 4'hF;
                        m_axi_wlast  <= (beat_count_q == burst_len_q);
                    end

                    if (m_axi_wvalid && m_axi_wready) begin
                        wr_data_ready <= 1'b1;
                        m_axi_wvalid  <= 1'b0;
                        beat_count_q  <= beat_count_q + 9'd1;
                        cur_addr_q    <= cur_addr_q + 64'd4;
                        bytes_left_q  <= bytes_left_q - 16'd4;

                        if (beat_count_q == burst_len_q) begin
                            // Last beat of this burst — always wait for B
                            m_axi_wlast  <= 1'b0;
                            beat_count_q <= '0;
                            m_axi_bready <= 1'b1;
                            state_q      <= DMA_B;
                        end
                    end
                end

                // ====================================================
                DMA_B: begin
                    if (m_axi_bvalid) begin
                        m_axi_bready <= 1'b0;
                        if (bytes_left_q <= 16'd4) begin
                            // Transfer complete
                            state_q  <= DMA_IDLE;
                            dma_done <= 1'b1;
                        end else begin
                            // Chain to next burst
                            burst_len_q   <= calc_burst_len(bytes_left_q);
                            aw_done_q     <= 1'b0;
                            m_axi_awaddr  <= cur_addr_q;
                            m_axi_awlen   <= calc_burst_len(bytes_left_q);
                            m_axi_awvalid <= 1'b1;
                            state_q       <= DMA_WRITE;
                        end
                    end
                end

                default: state_q <= DMA_IDLE;
            endcase
        end
    end

endmodule
