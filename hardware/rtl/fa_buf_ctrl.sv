// KV/Q/O buffer controller for FlashAttention.
//
// Whole-sequence resident KV: a single K and V SRAM each hold all N rows.
// fa_core indexes K/V with the absolute row index (j_tile + bj), so SRAM is
// addressed directly without a tile-base offset. Ping-pong banks were removed
// because there is no second tile to prefetch into.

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
    input  logic        req_load_kv,   // pulse: load the whole N*D K and V once
    output logic        load_done,

    input  logic        req_store_o,
    output logic        store_done,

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
    // SRAM banks — single K and V each, sized N*D
    // ============================================================
    logic signed [DATA_W-1:0] k_mem   [0:KV_BUF_DEPTH-1];
    logic signed [DATA_W-1:0] v_mem   [0:KV_BUF_DEPTH-1];
    logic signed [DATA_W-1:0] q_buf_r [0:D-1];
    logic signed [DATA_W-1:0] o_buf_r [0:D-1];

    // ============================================================
    // Core read mux — absolute row addressing
    // ============================================================
    always_comb begin
        for (int k = 0; k < D; k++) begin
            k_rdata[k] = k_mem[k_row_addr * D + k];
            v_rdata[k] = v_mem[v_row_addr * D + k];
            q_buf[k]   = q_buf_r[k];
        end
    end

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
    logic [14:0] dma_elem_q;   // wide enough for N*D = 16384
    logic [5:0]  o_beat_q;

    logic [5:0] o_idx;
    assign o_idx = o_beat_q * 2;

    // ============================================================
    // Combinational: AXI command & write data outputs
    // ============================================================
    // K and V each occupy N rows = N * stride_bytes. cmd_bytes is 16-bit
    // (max 65535), so for default N=256, D=64 the load fits in one command
    // (32768 bytes per tensor). The AXI master internally chains AXI bursts.
    logic [15:0] kv_load_bytes;
    assign kv_load_bytes = 16'(N * D * 2);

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
                cmd_bytes    = 16'(D * 2);
                cmd_is_write = 1'b0;
            end
            BC_LOAD_K: begin
                cmd_valid    = 1'b1;
                cmd_addr     = k_base;
                cmd_bytes    = kv_load_bytes;
                cmd_is_write = 1'b0;
            end
            BC_LOAD_V: begin
                cmd_valid    = 1'b1;
                cmd_addr     = v_base;
                cmd_bytes    = kv_load_bytes;
                cmd_is_write = 1'b0;
            end
            BC_STORE_O: begin
                cmd_valid    = 1'b1;
                cmd_addr     = o_base + req_row * stride_bytes;
                cmd_bytes    = 16'(D * 2);
                cmd_is_write = 1'b1;
            end
            BC_STORE_WAIT: begin
                wr_data_valid = 1'b1;
                wr_data = {o_buf_r[o_idx + 1], o_buf_r[o_idx]};
                wr_last = (o_beat_q == D/2 - 1);
            end
            default: ;
        endcase
    end

    // ============================================================
    // Sequential: FSM + SRAM writes + pulse outputs
    // ============================================================
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            bc_state_q  <= BC_IDLE;
            dma_elem_q  <= '0;
            o_beat_q    <= '0;
            load_done   <= 1'b0;
            store_done  <= 1'b0;
`ifndef SYNTHESIS
            for (int i = 0; i < KV_BUF_DEPTH; i++) begin
                k_mem[i] <= '0;
                v_mem[i] <= '0;
            end
`endif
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
                    if (req_load_q)
                        bc_state_q <= BC_LOAD_Q;
                    else if (req_load_kv)
                        bc_state_q <= BC_LOAD_K;
                    else if (req_store_o)
                        bc_state_q <= BC_STORE_O;
                end

                BC_LOAD_Q: begin
                    if (rd_data_valid) begin
                        q_buf_r[dma_elem_q[6:0]]     <= rd_data[15:0];
                        q_buf_r[dma_elem_q[6:0] + 1] <= rd_data[31:16];
                        dma_elem_q <= dma_elem_q + 15'd2;
                        if (rd_last) begin
                            bc_state_q <= BC_IDLE;
                            load_done  <= 1'b1;
                        end
                    end
                end

                BC_LOAD_K: begin
                    if (rd_data_valid) begin
                        k_mem[dma_elem_q]     <= rd_data[15:0];
                        k_mem[dma_elem_q + 1] <= rd_data[31:16];
                        dma_elem_q <= dma_elem_q + 15'd2;
                        if (rd_last) begin
                            bc_state_q <= BC_LOAD_V;
                            dma_elem_q <= '0;
                        end
                    end
                end

                BC_LOAD_V: begin
                    if (rd_data_valid) begin
                        v_mem[dma_elem_q]     <= rd_data[15:0];
                        v_mem[dma_elem_q + 1] <= rd_data[31:16];
                        dma_elem_q <= dma_elem_q + 15'd2;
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
                            o_beat_q <= o_beat_q + 6'd1;
                        end
                    end
                end

                default: bc_state_q <= BC_IDLE;
            endcase
        end
    end

endmodule
