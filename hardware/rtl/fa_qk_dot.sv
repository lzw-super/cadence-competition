// Combinational d=64 Q8.8 dot product with scale.
// Aligned with software hardware_model.py:
//   dot     = sum(Q_row[k] * K_row[k]) using int64 multiplies
//   scaled  = (dot * scale_q) >> (2 * FRAC_BITS)
//   score_q = clip(scaled, Q8_8_MIN, Q8_8_MAX)
//
// All inputs/outputs are signed Q8.8 (16-bit). Internal width is 40 bits for
// the dot accumulator and 56 bits for the scaled product before the >>16 shift.

`timescale 1ns/1ps

module fa_qk_dot
    import fa_pkg::*;
(
    input  logic signed [DATA_W-1:0] q_row   [0:D-1],
    input  logic signed [DATA_W-1:0] k_row   [0:D-1],
    input  logic signed [DATA_W-1:0] scale_q,
    output logic signed [DATA_W-1:0] score_q
);

    // ---- step 1: 64-way Q8.8 * Q8.8 -> 32-bit, sum to 40-bit ----
    logic signed [DOT_W-1:0] dot_acc;
    always_comb begin
        logic signed [DOT_W-1:0] sum;
        sum = '0;
        for (int k = 0; k < D; k++) begin
            sum += $signed({{(DOT_W-2*DATA_W){q_row[k][DATA_W-1]}},
                            q_row[k]}) *
                   $signed({{(DOT_W-2*DATA_W){k_row[k][DATA_W-1]}},
                            k_row[k]});
        end
        dot_acc = sum;
    end

    // ---- step 2: scale multiply and >> 2*FRAC_W ----
    // dot_acc fits in 40 bits, scale_q is 16 bits => product up to 56 bits.
    localparam int MUL_W = DOT_W + DATA_W; // 56
    logic signed [MUL_W-1:0] scaled_full;
    always_comb begin
        scaled_full = dot_acc * $signed({{(MUL_W-DATA_W){scale_q[DATA_W-1]}},
                                         scale_q});
    end

    // ---- step 3: arithmetic right shift by 2*FRAC_W (=16) ----
    // Match Python: (dot * scale_q) >> 16, which on positive numbers truncates,
    // on negative numbers Python performs floor division. SystemVerilog >>>
    // on a signed value matches Python's arithmetic shift behavior.
    logic signed [MUL_W-1:0] scaled_shifted;
    assign scaled_shifted = scaled_full >>> (2*FRAC_W);

    // ---- step 4: saturate to Q8.8 ----
    always_comb begin
        if (scaled_shifted > Q8_8_MAX) begin
            score_q = Q8_8_MAX[DATA_W-1:0];
        end else if (scaled_shifted < Q8_8_MIN) begin
            score_q = Q8_8_MIN[DATA_W-1:0];
        end else begin
            score_q = scaled_shifted[DATA_W-1:0];
        end
    end

endmodule
