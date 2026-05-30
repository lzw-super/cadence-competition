// Top-level orchestration FSM for FlashAttention IP.
// Sequences: LOAD_Q -> LOAD_KV -> START_CORE -> CORE_RUNNING ->
//            WRITEBACK_O -> NEXT_TILE/NEXT_ROW -> DONE
// DMA/compute overlap: core processes tile J while DMA prefetches tile J+1.

`timescale 1ns/1ps

module fa_ctrl
    import fa_pkg::*;
(
    input  logic clk,
    input  logic rst_n,

    // From CSR
    input  logic        start_pulse,
    input  logic        causal_en,
    input  logic [63:0] q_base,
    input  logic [63:0] k_base,
    input  logic [63:0] v_base,
    input  logic [63:0] o_base,
    input  logic [31:0] stride_bytes,

    // To CSR
    output logic        busy,
    output logic        done_w1c,
    output logic        error_o,

    // To fa_core
    output logic        core_start,
    input  logic        core_busy,
    input  logic        core_done,
    input  logic        core_error,

    // To fa_buf_ctrl
    output logic        req_load_q,
    output logic [7:0]  req_row,
    output logic        req_load_kv,
    output logic [7:0]  req_tile_base,
    input  logic        load_done,
    output logic        req_store_o,
    input  logic        store_done,
    output logic        swap_banks,

    // To fa_axi_master
    input  logic        dma_done,

    // Row/tile tracking
    output logic [8:0]  cur_row,
    output logic [8:0]  cur_tile
);

    typedef enum logic [3:0] {
        CTRL_IDLE,
        CTRL_LOAD_Q,
        CTRL_WAIT_Q,
        CTRL_LOAD_KV,
        CTRL_WAIT_KV,
        CTRL_START_CORE,
        CTRL_CORE_RUNNING,
        CTRL_WRITEBACK_O,
        CTRL_WAIT_O,
        CTRL_NEXT_TILE,
        CTRL_PREFETCH_KV,
        CTRL_WAIT_PREFETCH,
        CTRL_NEXT_ROW,
        CTRL_DONE
    } ctrl_state_t;

    ctrl_state_t state_q;
    logic [8:0]  i_row_q;
    logic [8:0]  j_tile_q;
    logic        prefetch_q;
    logic        error_q;

    assign cur_row  = i_row_q;
    assign cur_tile = j_tile_q;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state_q     <= CTRL_IDLE;
            core_start  <= 1'b0;
            req_load_q  <= 1'b0;
            req_load_kv <= 1'b0;
            req_store_o <= 1'b0;
            swap_banks  <= 1'b0;
            req_row     <= '0;
            req_tile_base <= '0;
            i_row_q     <= '0;
            j_tile_q    <= '0;
            prefetch_q  <= 1'b0;
            busy        <= 1'b0;
            done_w1c    <= 1'b0;
            error_q     <= 1'b0;
            error_o     <= 1'b0;
        end else begin
            core_start  <= 1'b0;
            req_load_q  <= 1'b0;
            req_load_kv <= 1'b0;
            req_store_o <= 1'b0;
            swap_banks  <= 1'b0;
            done_w1c    <= 1'b0;

            case (state_q)
                CTRL_IDLE: begin
                    if (start_pulse) begin
                        busy     <= 1'b1;
                        i_row_q  <= '0;
                        j_tile_q <= '0;
                        error_q  <= 1'b0;
                        state_q  <= CTRL_LOAD_Q;
                    end else begin
                        busy <= 1'b0;
                    end
                end

                CTRL_LOAD_Q: begin
                    req_row    <= i_row_q[7:0];
                    req_load_q <= 1'b1;
                    state_q    <= CTRL_WAIT_Q;
                end

                CTRL_WAIT_Q: begin
                    if (load_done) begin
                        j_tile_q <= '0;
                        state_q  <= CTRL_LOAD_KV;
                    end
                end

                CTRL_LOAD_KV: begin
                    req_tile_base <= j_tile_q[7:0];
                    req_load_kv   <= 1'b1;
                    state_q       <= CTRL_WAIT_KV;
                end

                CTRL_WAIT_KV: begin
                    if (load_done) begin
                        state_q <= CTRL_START_CORE;
                    end
                end

                CTRL_START_CORE: begin
                    core_start <= 1'b1;
                    state_q    <= CTRL_CORE_RUNNING;
                end

                CTRL_CORE_RUNNING: begin
                    if (core_done) begin
                        state_q <= CTRL_WRITEBACK_O;
                    end else if (core_error) begin
                        error_q <= 1'b1;
                        state_q <= CTRL_DONE;
                    end
                end

                CTRL_WRITEBACK_O: begin
                    req_row     <= i_row_q[7:0];
                    req_store_o <= 1'b1;
                    state_q     <= CTRL_WAIT_O;
                end

                CTRL_WAIT_O: begin
                    if (store_done) begin
                        state_q <= CTRL_NEXT_TILE;
                    end
                end

                CTRL_NEXT_TILE: begin
                    if ((j_tile_q + BC) >= N) begin
                        // No more tiles for this row
                        state_q <= CTRL_NEXT_ROW;
                    end else if (causal_en && (j_tile_q + BC) > i_row_q) begin
                        // Remaining tiles are masked, skip
                        state_q <= CTRL_NEXT_ROW;
                    end else begin
                        j_tile_q   <= j_tile_q + BC;
                        swap_banks <= 1'b1;
                        // Check if next tile needs prefetch (can overlap with core)
                        prefetch_q <= 1'b0;
                        state_q    <= CTRL_LOAD_KV;
                    end
                end

                CTRL_NEXT_ROW: begin
                    if (i_row_q >= N - 1) begin
                        state_q <= CTRL_DONE;
                    end else begin
                        i_row_q  <= i_row_q + 9'd1;
                        j_tile_q <= '0;
                        state_q  <= CTRL_LOAD_Q;
                    end
                end

                CTRL_DONE: begin
                    busy     <= 1'b0;
                    done_w1c <= 1'b1;
                    error_o  <= error_q;
                    state_q  <= CTRL_IDLE;
                end

                default: state_q <= CTRL_IDLE;
            endcase
        end
    end

endmodule
