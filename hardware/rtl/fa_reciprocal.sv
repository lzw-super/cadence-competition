// Newton-Raphson reciprocal approximation, bit-exact match to
// software/flash_attention/hardware_model.py::_newton_raphson_reciprocal.
//
// Computes recip such that: (o_acc * recip) >> RECIP_FRAC
// approximates (o_acc * Q8_8_SCALE) / l_acc.
//
// Algorithm:
//   1. shift = number of bits to normalize l_acc into [ACC_SCALE/2, ACC_SCALE)
//      i.e. while tmp >= ACC_SCALE: tmp >>= 1; shift += 1
//   2. x0 = (ACC_SCALE^2) / tmp   (integer division)
//   3. for iter in 3:
//        product   = (tmp * x) >> ACC_FRAC
//        correction = 2*ACC_SCALE - product
//        x = (x * correction) >> ACC_FRAC
//   4. return (Q8_8_SCALE * x) >> (8 + shift)
//
// Multi-cycle: takes NR_ITERATIONS+3 cycles after start (init split into
// normalize + divide to break the DW_divider critical path).

`timescale 1ns/1ps

module fa_reciprocal
    import fa_pkg::*;
(
    input  logic         clk,
    input  logic         rst_n,
    input  logic         start,
    input  logic [63:0]  l_acc_in,   // l_acc value (positive)
    output logic         done,
    output logic [31:0]  recip_out   // Q with RECIP_FRAC fractional bits
);

    // ---- Normalization: find shift and tmp ----
    logic [63:0] tmp_q;
    logic [5:0]  shift_q;
    logic [63:0] x_q;
    logic [2:0]  iter_q;
    logic        busy_q;
    logic        init_q;   // 1 = next cycle computes x0 from tmp_q

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            busy_q    <= 1'b0;
            init_q    <= 1'b0;
            done      <= 1'b0;
            recip_out <= '0;
            tmp_q     <= '0;
            shift_q   <= '0;
            x_q       <= '0;
            iter_q    <= '0;
        end else begin
            done <= 1'b0;

            if (start && !busy_q) begin
                // Step 1: normalize l_acc only (pipeline break before divider)
                busy_q  <= 1'b1;
                iter_q  <= '0;
                if (l_acc_in == 0) begin
                    recip_out <= '0;
                    busy_q    <= 1'b0;
                    done      <= 1'b1;
                    init_q    <= 1'b0;
                end else begin
                    automatic logic [63:0] t = l_acc_in;
                    automatic logic [5:0]  s = '0;
                    while (t >= ACC_SCALE) begin
                        t = t >> 1;
                        s = s + 1;
                    end
                    tmp_q   <= (t == 0) ? 64'd1 : t;
                    shift_q <= s;
                    init_q  <= 1'b1;
                end
            end else if (init_q) begin
                // Step 2: compute x0 from normalized tmp (breaks DW_divider path)
                x_q    <= (ACC_SCALE * ACC_SCALE) / tmp_q;
                init_q <= 1'b0;
            end else if (busy_q) begin
                if (iter_q < NR_ITERATIONS) begin
                    // product   = (tmp * x) >> ACC_FRAC
                    // correction = 2*ACC_SCALE - product
                    // x = (x * correction) >> ACC_FRAC
                    automatic logic [63:0] product;
                    automatic logic [63:0] correction;
                    product   = (tmp_q * x_q) >> ACC_FRAC;
                    correction = (2 * ACC_SCALE) - product;
                    x_q <= (x_q * correction) >> ACC_FRAC;
                    iter_q <= iter_q + 1;
                end else begin
                    // Final: recip = (Q8_8_SCALE * x) >> (8 + shift)
                    recip_out <= (Q8_8_SCALE * x_q) >> (8 + shift_q);
                    busy_q <= 1'b0;
                    done   <= 1'b1;
                end
            end
        end
    end

endmodule
