// FlashAttention compute core — refactored from fa_top with memory-request
// interface for AXI/DMA integration.
//
// FSM: IDLE -> SETUP_Q -> COMPUTE_SCORES -> FIND_MAX -> ALPHA_REQ/WAIT
//     -> RESCALE -> P_REQ -> P_WAIT (3 cycles/token, bj advance merged)
//     -> NEXT_TILE (skip masked) -> ... -> NORM_REQ/WAIT -> WRITEBACK
//     -> NEXT_ROW -> ... -> DONE
//
// Performance: ~170k cycles for N=256, causal=True.

`timescale 1ns/1ps

module fa_core
    import fa_pkg::*;
(
    input  logic clk,
    input  logic rst_n,

    // Control
    input  logic         start,
    input  logic         causal_en,
    output logic         busy,
    output logic         done_o,
    output logic         error_o,
    output logic [31:0]  cycle_count,

    // Q buffer — latched once per row in SETUP_Q
    input  logic signed [DATA_W-1:0] q_buf [0:D-1],

    // K memory request — combinational read
    output logic [7:0]  k_row_addr,    // row index 0..255
    input  logic signed [DATA_W-1:0] k_rdata [0:D-1],

    // V memory request — combinational read
    output logic [7:0]  v_row_addr,    // row index 0..255
    input  logic signed [DATA_W-1:0] v_rdata [0:D-1],

    // O write interface — entire row at once
    output logic         o_row_wr_en,
    output logic [7:0]   o_row_addr,    // row index 0..255
    output logic signed [DATA_W-1:0] o_row_data [0:D-1],

    // Configuration
    input  logic signed [DATA_W-1:0] scale_q,
    input  logic signed [DATA_W-1:0] neg_large,

    // Bandwidth counters
    output logic [31:0]  rd_bytes,
    output logic [31:0]  wr_bytes
);

    // ============================================================
    // FSM state enumeration
    // ============================================================
    typedef enum logic [3:0] {
        S_IDLE,
        S_SETUP_Q,
        S_COMPUTE_SCORES,
        S_FIND_MAX,
        S_ALPHA_REQ,
        S_ALPHA_WAIT,
        S_RESCALE,
        S_P_REQ,
        S_P_WAIT,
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
    logic [8:0]  i_row_q;
    logic [8:0]  j_tile_q;
    logic [6:0]  bj_q;

    // Online softmax state
    logic signed [DATA_W-1:0] m_int_q;
    logic [63:0]              l_acc_q;
    logic signed [63:0]       o_acc_q [0:D-1];

    // Tile state
    logic signed [DATA_W-1:0] q_row_r [0:D-1];
    logic signed [DATA_W-1:0] scores_q [0:BC-1];
    logic signed [DATA_W-1:0] m_new_q;

    // Error latch
    logic error_q;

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

    // K address: current K row for QK dot
    assign k_row_addr = j_tile_q[7:0] + bj_q;
    // V address: current V row for PV accumulate (used in S_P_WAIT)
    logic [7:0] v_row_addr_r;
    assign v_row_addr = v_row_addr_r;

    always_comb begin
        for (int k = 0; k < D; k++) begin
            qk_q_row[k] = q_row_r[k];
            qk_k_row[k] = k_rdata[k];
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
    // O write output — combinational from o_acc / recip
    // ============================================================
    assign o_row_wr_en = (state_q == S_WRITEBACK) ? 1'b1 : 1'b0;
    assign o_row_addr  = i_row_q[7:0];

    always_comb begin
        for (int k = 0; k < D; k++) begin
            if (l_acc_q == 0) begin
                o_row_data[k] = '0;
            end else begin
                automatic logic signed [95:0] val;
                val = o_acc_q[k] * $signed({64'b0, nr_recip});
                val = val >>> RECIP_FRAC;
                if (val > Q8_8_MAX)
                    o_row_data[k] = Q8_8_MAX[DATA_W-1:0];
                else if (val < Q8_8_MIN)
                    o_row_data[k] = Q8_8_MIN[DATA_W-1:0];
                else
                    o_row_data[k] = val[DATA_W-1:0];
            end
        end
    end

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
            S_P_WAIT: begin
                if (exp_valid_out) begin
                    if (bj_q == BC - 1)                   state_d = S_NEXT_TILE;
                    else                                   state_d = S_P_REQ;
                end
            end
            S_NEXT_TILE: begin
                if ((j_tile_q + BC) >= N)                 state_d = S_NORM_REQ;
                else if (causal_en && (j_tile_q + BC) > i_row_q)
                                                         state_d = S_NEXT_TILE;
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
            m_int_q       <= Q8_8_MIN[DATA_W-1:0];
            l_acc_q       <= '0;
            m_new_q       <= '0;
            cycle_count   <= '0;
            busy          <= 1'b0;
            done_o        <= 1'b0;
            error_q       <= 1'b0;
            error_o       <= 1'b0;
            exp_valid_in  <= 1'b0;
            exp_x_in      <= '0;
            nr_start      <= 1'b0;
            nr_l_acc      <= '0;
            rd_bytes      <= '0;
            wr_bytes      <= '0;
            v_row_addr_r  <= '0;
            for (int k = 0; k < D;  k++) q_row_r[k]  <= '0;
            for (int k = 0; k < D;  k++) o_acc_q[k]  <= '0;
            for (int k = 0; k < BC; k++) scores_q[k] <= '0;
        end else begin
            exp_valid_in <= 1'b0;
            nr_start     <= 1'b0;
            done_o       <= 1'b0;
            if (state_q != S_IDLE) cycle_count <= cycle_count + 32'd1;
            error_o <= error_q;

            state_q <= state_d;

            case (state_q)
                S_IDLE: begin
                    if (start) begin
                        busy        <= 1'b1;
                        i_row_q     <= '0;
                        cycle_count <= '0;
                        error_q     <= 1'b0;
                        rd_bytes    <= '0;
                        wr_bytes    <= '0;
                    end else begin
                        busy <= 1'b0;
                    end
                end

                S_SETUP_Q: begin
                    m_int_q  <= neg_large;
                    l_acc_q  <= '0;
                    for (int k = 0; k < D; k++) o_acc_q[k] <= '0;
                    for (int k = 0; k < D; k++) q_row_r[k] <= q_buf[k];
                    j_tile_q <= '0;
                    bj_q     <= '0;
                    rd_bytes <= rd_bytes + 32'(D * 2); // Q row
                end

                S_COMPUTE_SCORES: begin
                    if (causal_en && ((j_tile_q + {2'b0, bj_q}) > i_row_q)) begin
                        scores_q[bj_q] <= neg_large;
                    end else begin
                        scores_q[bj_q] <= qk_score;
                    end
                    if (bj_q == BC - 1)
                        bj_q <= '0;
                    else
                        bj_q <= bj_q + 7'd1;
                end

                S_FIND_MAX: begin
                    automatic logic signed [DATA_W-1:0] rmax;
                    rmax = scores_q[0];
                    for (int j = 1; j < BC; j++) begin
                        if (scores_q[j] > rmax) rmax = scores_q[j];
                    end
                    m_new_q <= (m_int_q > rmax) ? m_int_q : rmax;
                end

                S_ALPHA_REQ: begin
                    automatic logic signed [DATA_W:0] diff;
                    automatic logic signed [DATA_W:0] min_clip;
                    min_clip = 17'sh18000;
                    diff = $signed({m_int_q[DATA_W-1], m_int_q}) -
                           $signed({m_new_q[DATA_W-1], m_new_q});
                    if (diff < min_clip) diff = min_clip;
                    exp_x_in     <= diff[DATA_W-1:0];
                    exp_valid_in <= 1'b1;
                end

                S_ALPHA_WAIT: begin
                    if (exp_valid_out) begin
                        automatic logic [63:0] alpha;
                        alpha = {{47{1'b0}}, exp_y_out};
                        l_acc_q <= (l_acc_q * alpha) >> ACC_FRAC;
                        for (int k = 0; k < D; k++) begin
                            o_acc_q[k] <= (o_acc_q[k] * $signed({1'b0, alpha})) >>> ACC_FRAC;
                        end
                    end
                end

                S_RESCALE: begin
                    m_int_q <= m_new_q;
                    bj_q    <= '0;
                    // Count K+V tile read bytes (first tile only here;
                    // subsequent tiles counted in S_NEXT_TILE)
                    if (j_tile_q == '0)
                        rd_bytes <= rd_bytes + 32'(BC * D * 2 * 2);
                end

                S_P_REQ: begin
                    automatic logic signed [DATA_W:0] diff;
                    automatic logic signed [DATA_W:0] min_clip;
                    min_clip = 17'sh18000;
                    diff = $signed({scores_q[bj_q][DATA_W-1], scores_q[bj_q]}) -
                           $signed({m_new_q[DATA_W-1], m_new_q});
                    if (diff < min_clip) diff = min_clip;
                    exp_x_in     <= diff[DATA_W-1:0];
                    exp_valid_in <= 1'b1;
                    // Prepare V address for next cycle
                    v_row_addr_r <= j_tile_q[7:0] + bj_q;
                end

                S_P_WAIT: begin
                    if (exp_valid_out) begin
                        automatic logic [63:0] p;
                        automatic logic signed [DATA_W-1:0] v_elem;
                        automatic logic signed [63:0] pv;
                        p = {{47{1'b0}}, exp_y_out};
                        l_acc_q <= l_acc_q + p;
                        for (int k = 0; k < D; k++) begin
                            v_elem = v_rdata[k];
                            pv = $signed({1'b0, p}) * $signed({{(64-DATA_W){v_elem[DATA_W-1]}}, v_elem});
                            o_acc_q[k] <= o_acc_q[k] + (pv >>> FRAC_W);
                        end
                        if (bj_q == BC - 1)
                            bj_q <= '0;
                        else
                            bj_q <= bj_q + 7'd1;
                    end
                end

                S_NEXT_TILE: begin
                    j_tile_q <= j_tile_q + BC;
                    bj_q     <= '0;
                    // Count K+V tile read bytes
                    rd_bytes <= rd_bytes + 32'(BC * D * 2 * 2);
                end

                S_NORM_REQ: begin
                    nr_start <= 1'b1;
                    nr_l_acc <= l_acc_q;
                    if (l_acc_q == 0) error_q <= 1'b1;
                end

                S_NORM_WAIT: begin
                    // wait for nr_done
                end

                S_WRITEBACK: begin
                    // o_row_wr_en/o_row_data are combinational
                    wr_bytes <= wr_bytes + 32'(D * 2);
                end

                S_NEXT_ROW: begin
                    i_row_q <= i_row_q + 9'd1;
                end

                S_DONE: begin
                    busy   <= 1'b0;
                    done_o <= 1'b1;
                end

                default: ;
            endcase
        end
    end

endmodule
