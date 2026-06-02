// Newton-Raphson reciprocal approximation.
//
// Computes recip such that: (o_acc * recip) >> RECIP_FRAC
// approximates (o_acc * Q8_8_SCALE) / l_acc.
//
// Algorithm:
//   1. shift = number of bits to normalize l_acc into [ACC_SCALE/2, ACC_SCALE)
//      i.e. while tmp >= ACC_SCALE: tmp >>= 1; shift += 1
//   2. x0 from LUT (replaces integer division — avoids DW_divider)
//   3. for iter in 3 (each pipelined into 2 sub-cycles):
//        sub-A: product = (tmp * x) >> ACC_FRAC
//        sub-B: correction = 2*ACC_SCALE - product; x = (x * correction) >> ACC_FRAC
//   4. return (Q8_8_SCALE * x) >> (8 + shift)
//
// Multi-cycle: 1 (normalize+LUT) + 2*NR_ITERATIONS (pipelined NR) = 7 cycles.

`timescale 1ns/1ps

module fa_reciprocal
    import fa_pkg::*;
(
    input  logic         clk,
    input  logic         rst_n,
    input  logic         start,
    input  logic [63:0]  l_acc_in,
    output logic         done,
    output logic [31:0]  recip_out
);

    localparam int RECIP_LUT_ENTRIES = 256;

    // ---- ROM for initial x0 approximation ----
    // After normalization tmp is in [ACC_SCALE/2, ACC_SCALE).
    // Index = tmp[14:7] (8 bits), entry = 18-bit x0 value.
    logic [17:0] recip_lut [0:RECIP_LUT_ENTRIES-1];

    initial begin
        $readmemh("fa_recip_init_lut.hex", recip_lut);
    end

    // ---- State / datapath registers ----
    logic [63:0] tmp_q;
    logic [5:0]  shift_q;
    logic [63:0] x_q;
    logic [2:0]  iter_q;
    logic        busy_q;
    logic        nr_sub_q;     // 0 = sub-cycle A (product), 1 = sub-cycle B (correction)
    logic [63:0] product_q;   // pipeline register for product

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            busy_q    <= 1'b0;
            nr_sub_q  <= 1'b0;
            done      <= 1'b0;
            recip_out <= '0;
            tmp_q     <= '0;
            shift_q   <= '0;
            x_q       <= '0;
            iter_q    <= '0;
            product_q <= '0;
        end else begin
            done <= 1'b0;

            if (start && !busy_q) begin
                // Step 1: normalize l_acc + LUT lookup for x0
                busy_q  <= 1'b1;
                iter_q  <= '0;
                nr_sub_q <= 1'b0;
                if (l_acc_in == 0) begin
                    recip_out <= '0;
                    busy_q    <= 1'b0;
                    done      <= 1'b1;
                end else begin
                    automatic logic [63:0] t = l_acc_in;
                    automatic logic [5:0]  s = '0;
                    while (t >= ACC_SCALE) begin
                        t = t >> 1;
                        s = s + 1;
                    end
                    tmp_q   <= (t == 0) ? 64'd1 : t;
                    shift_q <= s;
                    // LUT lookup: x0 = recip_lut[tmp[14:7]]
                    x_q <= recip_lut[t[14:7]];
                end
            end else if (busy_q) begin
                if (!nr_sub_q) begin
                    // Sub-cycle A: compute product = (tmp * x) >> ACC_FRAC
                    product_q <= (tmp_q * x_q) >> ACC_FRAC;
                    nr_sub_q  <= 1'b1;
                end else begin
                    // Sub-cycle B: compute correction, update x
                    automatic logic [63:0] correction;
                    correction = (2 * ACC_SCALE) - product_q;
                    x_q <= (x_q * correction) >> ACC_FRAC;
                    nr_sub_q <= 1'b0;
                    if (iter_q < NR_ITERATIONS - 1) begin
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
    end

endmodule
