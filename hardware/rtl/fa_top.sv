// FlashAttention core top — M0+M1 baseline (correctness-first, behavioral).
//
// Strict bit-exact alignment with software/flash_attention/hardware_model.py
// for Br=1, Bc=64, S=256, d=64, causal=True.
//
// FSM layout:
//   IDLE -> SETUP_Q (init row state) -> LOAD_K -> COMPUTE_SCORES (Bc cycles)
//        -> FIND_MAX -> ALPHA_REQ -> ALPHA_WAIT -> RESCALE
//        -> P_LOOP (Bc iterations of: exp request, exp wait, accumulate)
//        -> NEXT_TILE (-> LOAD_K) or NORMALIZE_REQ -> NORMALIZE_WAIT
//        -> WRITEBACK -> NEXT_ROW (-> SETUP_Q) or DONE
//
// All arithmetic uses the same operand widths as the Python model.

`timescale 1ns/1ps

module fa_top
    import fa_pkg::*;
(
    input  logic clk,
    input  logic rst_n,

    input  logic         start,
    input  logic         causal_en,
    output logic         busy,
    output logic         done_o,
    output logic         error_o,
    output logic [31:0]  cycle_count,

    // Local SRAM-like flat memories
    input  logic signed [DATA_W-1:0] q_mem  [0:N*D-1],
    input  logic signed [DATA_W-1:0] k_mem  [0:N*D-1],
    input  logic signed [DATA_W-1:0] v_mem  [0:N*D-1],

    input  logic signed [DATA_W-1:0] scale_q,
    input  logic signed [DATA_W-1:0] neg_large
);

    // Output memory is an internal register array, accessed hierarchically by TB.
    logic signed [DATA_W-1:0] o_mem [0:N*D-1];

    // ============================================================
    // Substate enumeration
    // ============================================================
    typedef enum logic [4:0] {
        S_IDLE,
        S_SETUP_Q,
        S_COMPUTE_SCORES,
        S_FIND_MAX,
        S_ALPHA_REQ,
        S_ALPHA_WAIT,
        S_RESCALE,
        S_P_REQ,
        S_P_WAIT,
        S_P_ACCUM,
        S_NEXT_TILE,
        S_NORM_REQ,
        S_NORM_WAIT,
        S_WRITEBACK,
        S_NEXT_ROW,
        S_DONE
    } state_t;

    state_t state_q, state_d;

    // ============================================================
    // Counters / row state
    // ============================================================
    logic [8:0]  i_row_q;        // 0..255 (need 9 bits to reach 256 for terminator)
    logic [8:0]  j_tile_q;       // 0..255 step BC
    logic [6:0]  bj_q;           // 0..BC-1 (need 7 bits, 0..63)
    logic [6:0]  dk_q;           // 0..D-1

    // Online softmax state
    logic signed [DATA_W-1:0] m_int_q;
    logic [63:0]              l_acc_q;
    logic signed [63:0]       o_acc_q [0:D-1];

    // Tile state
    logic signed [DATA_W-1:0] q_row_r [0:D-1];
    logic signed [DATA_W-1:0] scores_q [0:BC-1];
    logic signed [DATA_W-1:0] m_new_q;

    // Cycle counter
    logic [31:0] cycle_q;

    // ============================================================
    // QK dot-product instance — combinational
    // ============================================================
    logic signed [DATA_W-1:0] qk_q_row [0:D-1];
    logic signed [DATA_W-1:0] qk_k_row [0:D-1];
    logic signed [DATA_W-1:0] qk_score;

    fa_qk_dot u_qk_dot (
        .q_row   (qk_q_row),
        .k_row   (qk_k_row),
        .scale_q (scale_q),
        .score_q (qk_score)
    );

    always_comb begin
        for (int k = 0; k < D; k++) begin
            qk_q_row[k] = q_row_r[k];
            qk_k_row[k] = k_mem[(j_tile_q + bj_q) * D + k];
        end
    end

    // ============================================================
    // Exp LUT instance — 1-cycle latency
    // ============================================================
    logic         exp_valid_in;
    logic signed [DATA_W-1:0] exp_x_in;
    logic         exp_valid_out;
    logic [16:0]  exp_y_out;

    fa_exp_lut u_exp_lut (
        .clk      (clk),
        .rst_n    (rst_n),
        .valid_in (exp_valid_in),
        .x_q8_8   (exp_x_in),
        .valid_out(exp_valid_out),
        .exp_q0_16(exp_y_out)
    );

    // ============================================================
    // Newton-Raphson reciprocal — multi-cycle
    // ============================================================
    logic         nr_start;
    logic [63:0]  nr_l_acc;
    logic         nr_done;
    logic [31:0]  nr_recip;

    fa_reciprocal u_recip (
        .clk       (clk),
        .rst_n     (rst_n),
        .start     (nr_start),
        .l_acc_in  (nr_l_acc),
        .done      (nr_done),
        .recip_out (nr_recip)
    );

    // ============================================================
    // FSM — next state
    // ============================================================
    always_comb begin
        state_d = state_q;

        case (state_q)
            S_IDLE:           if (start)                  state_d = S_SETUP_Q;
            S_SETUP_Q:                                    state_d = S_COMPUTE_SCORES;
            S_COMPUTE_SCORES: if (bj_q == BC - 1)         state_d = S_FIND_MAX;
            S_FIND_MAX:                                   state_d = S_ALPHA_REQ;
            S_ALPHA_REQ:                                  state_d = S_ALPHA_WAIT;
            S_ALPHA_WAIT:     if (exp_valid_out)          state_d = S_RESCALE;
            S_RESCALE:                                    state_d = S_P_REQ;
            S_P_REQ:                                      state_d = S_P_WAIT;
            S_P_WAIT:         if (exp_valid_out)          state_d = S_P_ACCUM;
            S_P_ACCUM: begin
                if (bj_q == BC - 1)                       state_d = S_NEXT_TILE;
                else                                      state_d = S_P_REQ;
            end
            S_NEXT_TILE: begin
                if ((j_tile_q + BC) >= N)                 state_d = S_NORM_REQ;
                else                                      state_d = S_COMPUTE_SCORES;
            end
            S_NORM_REQ:                                   state_d = S_NORM_WAIT;
            S_NORM_WAIT:      if (nr_done)                state_d = S_WRITEBACK;
            S_WRITEBACK:                                  state_d = S_NEXT_ROW;
            S_NEXT_ROW: begin
                if (i_row_q >= N - 1)                     state_d = S_DONE;
                else                                      state_d = S_SETUP_Q;
            end
            S_DONE:                                       state_d = S_IDLE;
            default:                                      state_d = S_IDLE;
        endcase
    end

    // ============================================================
    // Sequential logic — datapath
    // ============================================================
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state_q       <= S_IDLE;
            i_row_q       <= '0;
            j_tile_q      <= '0;
            bj_q          <= '0;
            dk_q          <= '0;
            m_int_q       <= Q8_8_MIN[DATA_W-1:0];
            l_acc_q       <= '0;
            m_new_q       <= '0;
            cycle_q       <= '0;
            cycle_count   <= '0;
            busy          <= 1'b0;
            done_o        <= 1'b0;
            error_o       <= 1'b0;
            exp_valid_in  <= 1'b0;
            exp_x_in      <= '0;
            nr_start      <= 1'b0;
            nr_l_acc      <= '0;
            for (int k = 0; k < D;  k++) q_row_r[k]  <= '0;
            for (int k = 0; k < D;  k++) o_acc_q[k]  <= '0;
            for (int k = 0; k < BC; k++) scores_q[k] <= '0;
            for (int k = 0; k < N*D; k++) o_mem[k]   <= '0;
        end else begin
            // Defaults each cycle
            exp_valid_in <= 1'b0;
            nr_start     <= 1'b0;
            done_o       <= 1'b0;
            cycle_q      <= cycle_q + 32'd1;
            if (busy) cycle_count <= cycle_q + 32'd1;

            state_q <= state_d;

            case (state_q)
                // ============================================
                S_IDLE: begin
                    busy <= 1'b0;
                    if (start) begin
                        busy     <= 1'b1;
                        i_row_q  <= '0;
                        cycle_q  <= '0;
                        cycle_count <= '0;
                    end
                end

                // ============================================
                S_SETUP_Q: begin
                    // Reset per-row online softmax state
                    m_int_q  <= neg_large;
                    l_acc_q  <= '0;
                    for (int k = 0; k < D; k++) o_acc_q[k] <= '0;
                    // Latch query row
                    for (int k = 0; k < D; k++) q_row_r[k] <= q_mem[i_row_q * D + k];
                    j_tile_q <= '0;
                    bj_q     <= '0;
                end

                // ============================================
                S_COMPUTE_SCORES: begin
                    // qk_score is combinational on (q_row_r, k_mem[j_tile+bj])
                    // Apply causal mask: if (j_tile + bj) > i_row, use neg_large
                    if (causal_en && ((j_tile_q + {2'b0, bj_q}) > i_row_q)) begin
                        scores_q[bj_q] <= neg_large;
                    end else begin
                        scores_q[bj_q] <= qk_score;
                    end

                    if (bj_q == BC - 1) begin
                        bj_q <= '0;
                    end else begin
                        bj_q <= bj_q + 7'd1;
                    end
                end

                // ============================================
                S_FIND_MAX: begin
                    // Find row_max(scores) and compute m_new
                    automatic logic signed [DATA_W-1:0] rmax;
                    rmax = scores_q[0];
                    for (int j = 1; j < BC; j++) begin
                        if (scores_q[j] > rmax) rmax = scores_q[j];
                    end
                    m_new_q <= (m_int_q > rmax) ? m_int_q : rmax;
                end

                // ============================================
                S_ALPHA_REQ: begin
                    // diff_old = max(m_old - m_new, EXP_LUT_INPUT_MIN)
                    automatic logic signed [DATA_W:0] diff;
                    automatic logic signed [DATA_W:0] min_clip;
                    min_clip = 17'sh18000; // -32768 in 17-bit signed
                    diff = $signed({m_int_q[DATA_W-1], m_int_q}) -
                           $signed({m_new_q[DATA_W-1], m_new_q});
                    if (diff < min_clip)
                        diff = min_clip;
                    exp_x_in     <= diff[DATA_W-1:0];
                    exp_valid_in <= 1'b1;
                end

                // ============================================
                S_ALPHA_WAIT: begin
                    // exp_y_out valid when exp_valid_out asserted
                    if (exp_valid_out) begin
                        // alpha = exp_y_out (Q0.16, up to 65536)
                        // l_acc = (l_acc * alpha) >> ACC_FRAC
                        // o_acc[k] = (o_acc[k] * alpha) >> ACC_FRAC
                        automatic logic [63:0] alpha;
                        alpha = {{47{1'b0}}, exp_y_out}; // zero-extend to 64
                        l_acc_q <= (l_acc_q * alpha) >> ACC_FRAC;
                        for (int k = 0; k < D; k++) begin
                            o_acc_q[k] <= (o_acc_q[k] * $signed({1'b0, alpha})) >>> ACC_FRAC;
                        end
                    end
                end

                // ============================================
                S_RESCALE: begin
                    // commit m_int <- m_new
                    m_int_q <= m_new_q;
                    bj_q    <= '0;
                end

                // ============================================
                S_P_REQ: begin
                    // diff_score = max(scores[bj] - m_new, EXP_LUT_INPUT_MIN)
                    automatic logic signed [DATA_W:0] diff;
                    automatic logic signed [DATA_W:0] min_clip;
                    min_clip = 17'sh18000; // -32768 in 17-bit signed
                    diff = $signed({scores_q[bj_q][DATA_W-1], scores_q[bj_q]}) -
                           $signed({m_new_q[DATA_W-1], m_new_q});
                    if (diff < min_clip)
                        diff = min_clip;
                    exp_x_in     <= diff[DATA_W-1:0];
                    exp_valid_in <= 1'b1;
                end

                // ============================================
                S_P_WAIT: begin
                    // exp_valid_out is high here (1-cycle latency from S_P_REQ).
                    // Accumulate p and o_acc in-state, then advance to S_P_ACCUM
                    // which only handles loop counter / next state transition.
                    if (exp_valid_out) begin
                        automatic logic [63:0] p;
                        automatic logic signed [DATA_W-1:0] v_elem;
                        automatic logic signed [63:0] pv;
                        p = {{47{1'b0}}, exp_y_out};
                        l_acc_q <= l_acc_q + p;
                        for (int k = 0; k < D; k++) begin
                            v_elem = v_mem[(j_tile_q + bj_q) * D + k];
                            pv = $signed({1'b0, p}) * $signed({{(64-DATA_W){v_elem[DATA_W-1]}}, v_elem});
                            o_acc_q[k] <= o_acc_q[k] + (pv >>> FRAC_W);
                        end
                    end
                end

                // ============================================
                S_P_ACCUM: begin
                    // Accumulation already performed in S_P_WAIT.
                    // This state only advances the inner loop counter.
                    if (bj_q == BC - 1) begin
                        bj_q <= '0;
                    end else begin
                        bj_q <= bj_q + 7'd1;
                    end
                end

                // ============================================
                S_NEXT_TILE: begin
                    j_tile_q <= j_tile_q + BC;
                    bj_q     <= '0;
                end

                // ============================================
                S_NORM_REQ: begin
                    nr_start <= 1'b1;
                    nr_l_acc <= l_acc_q;
                end

                // ============================================
                S_NORM_WAIT: begin
                    // wait for nr_done
                end

                // ============================================
                S_WRITEBACK: begin
                    // O[i, k] = clip((o_acc[k] * recip) >> RECIP_FRAC)
                    // Special case: if l_acc_q == 0, write zeros (matches software)
                    for (int k = 0; k < D; k++) begin
                        automatic logic signed [95:0] val;
                        if (l_acc_q == 0) begin
                            o_mem[i_row_q * D + k] <= '0;
                        end else begin
                            val = o_acc_q[k] * $signed({64'b0, nr_recip});
                            val = val >>> RECIP_FRAC;
                            if (val > Q8_8_MAX) begin
                                o_mem[i_row_q * D + k] <= Q8_8_MAX[DATA_W-1:0];
                            end else if (val < Q8_8_MIN) begin
                                o_mem[i_row_q * D + k] <= Q8_8_MIN[DATA_W-1:0];
                            end else begin
                                o_mem[i_row_q * D + k] <= val[DATA_W-1:0];
                            end
                        end
                    end
                end

                // ============================================
                S_NEXT_ROW: begin
                    i_row_q <= i_row_q + 9'd1;
                end

                // ============================================
                S_DONE: begin
                    busy   <= 1'b0;
                    done_o <= 1'b1;
                end

                default: ;
            endcase
        end
    end

`ifdef SIM
    // Lightweight WRITEBACK summary for first few rows
    always_ff @(posedge clk) begin
        if (state_q == S_WRITEBACK && i_row_q < 4) begin
            $display("[DBG] WRITEBACK row=%0d l_acc=%0d recip=%0d",
                     i_row_q, l_acc_q, nr_recip);
        end
    end
`endif

endmodule
