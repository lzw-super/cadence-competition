// Top-level orchestration FSM for FlashAttention IP.
//
// Sequence: LOAD_KV (once) -> for each i_row: LOAD_Q -> START_CORE ->
//           CORE_RUNNING -> WRITEBACK_O -> NEXT_ROW -> DONE
//
// fa_core walks the full set of K/V tiles for one Q row internally, so the
// outer FSM only needs to load all K/V once per START and then iterate rows.
// cycle_count_q accumulates clk cycles for the whole START window and is
// exposed to the CSR via cycles_o (replaces the per-row core counter).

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
    output logic [31:0] cycles_o,

    // To fa_core
    output logic        core_start,
    input  logic        core_busy,
    input  logic        core_done,
    input  logic        core_error,

    // To fa_buf_ctrl
    output logic        req_load_q,
    output logic [7:0]  req_row,
    output logic        req_load_kv,
    input  logic        load_done,
    output logic        req_store_o,
    input  logic        store_done,

    // To fa_axi_master
    input  logic        dma_done,

    // Row tracking
    output logic [8:0]  cur_row
);

    typedef enum logic [3:0] {
        CTRL_IDLE,
        CTRL_LOAD_KV,
        CTRL_WAIT_KV,
        CTRL_LOAD_Q,
        CTRL_WAIT_Q,
        CTRL_START_CORE,
        CTRL_CORE_RUNNING,
        CTRL_WRITEBACK_O,
        CTRL_WAIT_O,
        CTRL_NEXT_ROW,
        CTRL_DONE
    } ctrl_state_t;

    ctrl_state_t state_q;
    logic [8:0]  i_row_q;
    logic        error_q;
    logic [31:0] cycle_count_q;

    assign cur_row  = i_row_q;
    assign cycles_o = cycle_count_q;

    // Tie off unused inputs to avoid synth warnings (they remain in port list
    // because they may be repurposed once DMA/compute overlap is wired up).
    logic _unused;
    assign _unused = &{1'b0, dma_done, k_base[0], v_base[0], o_base[0],
                       q_base[0], stride_bytes[0]};

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state_q       <= CTRL_IDLE;
            core_start    <= 1'b0;
            req_load_q    <= 1'b0;
            req_load_kv   <= 1'b0;
            req_store_o   <= 1'b0;
            req_row       <= '0;
            i_row_q       <= '0;
            busy          <= 1'b0;
            done_w1c      <= 1'b0;
            error_q       <= 1'b0;
            error_o       <= 1'b0;
            cycle_count_q <= '0;
        end else begin
            // Default pulses cleared every cycle.
            core_start  <= 1'b0;
            req_load_q  <= 1'b0;
            req_load_kv <= 1'b0;
            req_store_o <= 1'b0;
            done_w1c    <= 1'b0;

            // Global cycle counter accumulates the entire START window
            // (the user-visible REG_CYCLES is the whole-task latency, not
            // the last row's compute slice).
            if (busy)
                cycle_count_q <= cycle_count_q + 32'd1;

            case (state_q)
                CTRL_IDLE: begin
                    if (start_pulse) begin
                        busy          <= 1'b1;
                        i_row_q       <= '0;
                        error_q       <= 1'b0;
                        cycle_count_q <= '0;
                        state_q       <= CTRL_LOAD_KV;
                    end else begin
                        busy <= 1'b0;
                    end
                end

                CTRL_LOAD_KV: begin
                    req_load_kv <= 1'b1;
                    state_q     <= CTRL_WAIT_KV;
                end

                CTRL_WAIT_KV: begin
                    if (load_done) state_q <= CTRL_LOAD_Q;
                end

                CTRL_LOAD_Q: begin
                    req_row    <= i_row_q[7:0];
                    req_load_q <= 1'b1;
                    state_q    <= CTRL_WAIT_Q;
                end

                CTRL_WAIT_Q: begin
                    if (load_done) state_q <= CTRL_START_CORE;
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
                    if (store_done) state_q <= CTRL_NEXT_ROW;
                end

                CTRL_NEXT_ROW: begin
                    if (i_row_q >= N - 1) begin
                        state_q <= CTRL_DONE;
                    end else begin
                        i_row_q <= i_row_q + 9'd1;
                        state_q <= CTRL_LOAD_Q;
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
