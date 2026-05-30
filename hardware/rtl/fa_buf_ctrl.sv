// K/V ping-pong buffer controller for FlashAttention.
// Manages SRAM banks, DMA load/store, and core memory interface.

`timescale 1ns/1ps

module fa_buf_ctrl
    import fa_pkg::*;
(
    input  logic clk,
    input  logic rst_n,

    // Configuration (from CSR)
    input  logic [63:0] q_base,
    input  logic [63:0] k_base,
    input  logic [63:0] v_base,
    input  logic [63:0] o_base,
    input  logic [31:0] stride_bytes,

    // Control requests (from fa_ctrl)
    input  logic        req_load_q,
    input  logic [7:0]  req_row,
    input  logic        req_load_kv,
    input  logic [7:0]  req_tile_base,
    output logic        load_done,

    input  logic        req_store_o,
    output logic        store_done,

    input  logic        swap_banks,

    // AXI Master command interface
    output logic        cmd_valid,
    input  logic        cmd_ready,
    output logic [63:0] cmd_addr,
    output logic [15:0] cmd_bytes,
    output logic        cmd_is_write,

    // AXI Master read data
    input  logic        rd_data_valid,
    input  logic [31:0] rd_data,
    input  logic        rd_last,

    // AXI Master write data
    output logic        wr_data_valid,
    output logic [31:0] wr_data,
    output logic        wr_last,
    input  logic        wr_data_ready,

    // Core memory interface
    output logic signed [DATA_W-1:0] q_buf [0:D-1],
    input  logic [7:0]  k_row_addr,
    output logic signed [DATA_W-1:0] k_rdata [0:D-1],
    input  logic [7:0]  v_row_addr,
    output logic signed [DATA_W-1:0] v_rdata [0:D-1],
    input  logic         o_row_wr_en,
    input  logic [7:0]   o_row_addr,
    input  logic signed [DATA_W-1:0] o_row_data [0:D-1]
);

    // ============================================================
    // SRAM banks
    // ============================================================
    logic signed [DATA_W-1:0] k_a [0:KV_BUF_DEPTH-1];
    logic signed [DATA_W-1:0] k_b [0:KV_BUF_DEPTH-1];
    logic signed [DATA_W-1:0] v_a [0:KV_BUF_DEPTH-1];
    logic signed [DATA_W-1:0] v_b [0:KV_BUF_DEPTH-1];
    logic signed [DATA_W-1:0] q_buf_r  [0:D-1];
    logic signed [DATA_W-1:0] o_buf_r  [0:D-1];

    logic       bank_sel_q;
    logic [7:0] tile_base_q;

    // ============================================================
    // Core read mux
    // ============================================================
    logic [6:0] k_local, v_local;

    assign k_local = k_row_addr[6:0] - tile_base_q[6:0];
    assign v_local = v_row_addr[6:0] - tile_base_q[6:0];

    always_comb begin
        for (int k = 0; k < D; k++) begin
            if (!bank_sel_q) begin
                k_rdata[k] = k_a[k_local * D + k];
                v_rdata[k] = v_a[v_local * D + k];
            end else begin
                k_rdata[k] = k_b[k_local * D + k];
                v_rdata[k] = v_b[v_local * D + k];
            end
            q_buf[k] = q_buf_r[k];
        end
    end

    // ============================================================
    // O buffer capture from core (merged into main always_ff)
    // ============================================================

    // ============================================================
    // Internal DMA FSM
    // ============================================================
    typedef enum logic [2:0] {
        BC_IDLE,
        BC_LOAD_Q,
        BC_LOAD_K,
        BC_LOAD_V,
        BC_STORE_O,
        BC_STORE_WAIT
    } bc_state_t;

    bc_state_t bc_state_q;
    logic [12:0] dma_elem_q;
    logic [5:0]  o_beat_q;
    logic        inactive;

    assign inactive = ~bank_sel_q;

    logic [5:0] o_idx;
    assign o_idx = o_beat_q * 2;

    // ============================================================
    // Combinational: AXI command & write data outputs
    // ============================================================
    always_comb begin
        cmd_valid     = 1'b0;
        cmd_addr      = '0;
        cmd_bytes     = '0;
        cmd_is_write  = 1'b0;
        wr_data_valid = 1'b0;
        wr_data       = '0;
        wr_last       = 1'b0;

        case (bc_state_q)
            BC_LOAD_Q: begin
                cmd_valid    = 1'b1;
                cmd_addr     = q_base + req_row * stride_bytes;
                cmd_bytes    = D * 2;
                cmd_is_write = 1'b0;
            end
            BC_LOAD_K: begin
                cmd_valid    = 1'b1;
                cmd_addr     = k_base + req_tile_base * stride_bytes;
                cmd_bytes    = BC * D * 2;
                cmd_is_write = 1'b0;
            end
            BC_LOAD_V: begin
                cmd_valid    = 1'b1;
                cmd_addr     = v_base + req_tile_base * stride_bytes;
                cmd_bytes    = BC * D * 2;
                cmd_is_write = 1'b0;
            end
            BC_STORE_O: begin
                cmd_valid    = 1'b1;
                cmd_addr     = o_base + req_row * stride_bytes;
                cmd_bytes    = D * 2;
                cmd_is_write = 1'b1;
            end
            BC_STORE_WAIT: begin
                wr_data_valid = 1'b1;
                wr_data = {o_buf_r[o_idx + 1], o_buf_r[o_idx]};
                wr_last = (o_beat_q == D/2 - 1);
            end
        endcase
    end

    // ============================================================
    // Sequential: FSM + SRAM writes + pulse outputs
    // ============================================================
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            bc_state_q  <= BC_IDLE;
            bank_sel_q  <= 1'b0;
            tile_base_q <= '0;
            dma_elem_q  <= '0;
            o_beat_q    <= '0;
            load_done   <= 1'b0;
            store_done  <= 1'b0;
            for (int i = 0; i < KV_BUF_DEPTH; i++) begin
                k_a[i] <= '0; k_b[i] <= '0;
                v_a[i] <= '0; v_b[i] <= '0;
            end
            for (int i = 0; i < D; i++) begin
                q_buf_r[i] <= '0;
                o_buf_r[i] <= '0;
            end
        end else begin
            load_done  <= 1'b0;
            store_done <= 1'b0;

            // O buffer capture from core (independent of FSM state)
            if (o_row_wr_en) begin
                for (int k = 0; k < D; k++)
                    o_buf_r[k] <= o_row_data[k];
            end

            case (bc_state_q)
                BC_IDLE: begin
                    dma_elem_q <= '0;
                    o_beat_q   <= '0;
                    if (swap_banks) begin
                        bank_sel_q  <= ~bank_sel_q;
                        tile_base_q <= req_tile_base;
                    end
                    if (req_load_q)
                        bc_state_q <= BC_LOAD_Q;
                    else if (req_load_kv)
                        bc_state_q <= BC_LOAD_K;
                    else if (req_store_o)
                        bc_state_q <= BC_STORE_O;
                end

                BC_LOAD_Q: begin
                    if (rd_data_valid) begin
                        q_buf_r[dma_elem_q]     <= rd_data[15:0];
                        q_buf_r[dma_elem_q + 1] <= rd_data[31:16];
                        dma_elem_q <= dma_elem_q + 2;
                        if (rd_last) begin
                            bc_state_q <= BC_IDLE;
                            load_done  <= 1'b1;
                        end
                    end
                end

                BC_LOAD_K: begin
                    if (rd_data_valid) begin
                        if (!inactive) begin
                            k_b[dma_elem_q]     <= rd_data[15:0];
                            k_b[dma_elem_q + 1] <= rd_data[31:16];
                        end else begin
                            k_a[dma_elem_q]     <= rd_data[15:0];
                            k_a[dma_elem_q + 1] <= rd_data[31:16];
                        end
                        dma_elem_q <= dma_elem_q + 2;
                        if (rd_last) begin
                            bc_state_q <= BC_LOAD_V;
                            dma_elem_q <= '0;
                        end
                    end
                end

                BC_LOAD_V: begin
                    if (rd_data_valid) begin
                        if (!inactive) begin
                            v_b[dma_elem_q]     <= rd_data[15:0];
                            v_b[dma_elem_q + 1] <= rd_data[31:16];
                        end else begin
                            v_a[dma_elem_q]     <= rd_data[15:0];
                            v_a[dma_elem_q + 1] <= rd_data[31:16];
                        end
                        dma_elem_q <= dma_elem_q + 2;
                        if (rd_last) begin
                            bc_state_q <= BC_IDLE;
                            load_done  <= 1'b1;
                        end
                    end
                end

                BC_STORE_O: begin
                    if (cmd_ready) begin
                        bc_state_q <= BC_STORE_WAIT;
                        o_beat_q   <= '0;
                    end
                end

                BC_STORE_WAIT: begin
                    if (wr_data_ready) begin
                        if (o_beat_q == D/2 - 1) begin
                            bc_state_q <= BC_IDLE;
                            store_done <= 1'b1;
                        end else begin
                            o_beat_q <= o_beat_q + 1;
                        end
                    end
                end

                default: bc_state_q <= BC_IDLE;
            endcase
        end
    end

endmodule
