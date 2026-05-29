// 512-entry exp LUT with linear interpolation, bit-exact match to
// software/flash_attention/hardware_model.py::exp_lut_piecewise.
//
//   _EXP_LUT_INPUT_MIN = -32768  (Q8.8)
//   _EXP_LUT_INPUT_MAX =  256    (Q8.8)
//   _EXP_LUT_STEP      = (256 - (-32768)) / 512 = 64
//   For x >= 0:   result = ACC_SCALE = 65536
//   For x < 0:    xm     = clip(x, -32768, -1)
//                 offset = xm - (-32768)
//                 idx    = offset / 64
//                 frac   = offset % 64
//                 y0, y1 = LUT[idx], LUT[idx+1]
//                 result = clip(y0 + ((y1 - y0) * frac) / 64, 0, ACC_SCALE)
//
// ROM loaded from fa_exp_lut.hex (513 entries, 20-bit hex each).

`timescale 1ns/1ps

module fa_exp_lut
    import fa_pkg::*;
(
    input  logic                     clk,
    input  logic                     rst_n,
    input  logic                     valid_in,
    input  logic signed [DATA_W-1:0] x_q8_8,
    output logic                     valid_out,
    output logic [16:0]              exp_q0_16  // 0..65536 (17-bit unsigned)
);

    // ROM holding 513 entries of 17-bit unsigned values (clipped to 65536 max).
    logic [16:0] lut_rom [0:EXP_LUT_SIZE];

    initial begin
        $readmemh("fa_exp_lut.hex", lut_rom);
    end

    // ---- Combinational lookup pipeline ----
    logic                     x_is_nonneg;
    logic signed [DATA_W-1:0] xm;
    logic signed [16:0]       offset;     // up to 32767, fits in 17 signed bits
    logic [8:0]               idx;        // 0..511
    logic [5:0]               frac;       // 0..63
    logic [16:0]              y0_w, y1_w;
    logic signed [17:0]       delta;      // y1-y0 signed
    logic signed [23:0]       interp;     // delta * frac (frac up to 63)
    logic signed [24:0]       sum_q;
    logic signed [24:0]       result_pre;
    logic [16:0]              result_pos;
    logic [16:0]              result_neg;
    logic [16:0]              result_unclamped;

    always_comb begin
        x_is_nonneg = (x_q8_8 >= 0);

        // Clip x to [-32768, -1] for the negative path.
        if (x_q8_8 <= -16'sd32768) begin
            xm = -16'sd32768;
        end else if (x_q8_8 > -16'sd1) begin
            xm = -16'sd1;
        end else begin
            xm = x_q8_8;
        end

        // offset = xm - (-32768) = xm + 32768 -> always non-negative, max 32767
        offset = $signed({xm[DATA_W-1], xm}) + 17'sh08000;

        // step = 64 => idx = offset[14:6], frac = offset[5:0]
        idx  = offset[14:6];
        frac = offset[5:0];

        y0_w  = lut_rom[idx];
        y1_w  = lut_rom[{1'b0, idx} + 10'd1];

        delta  = $signed({1'b0, y1_w}) - $signed({1'b0, y0_w});
        interp = delta * $signed({1'b0, frac});

        // Arithmetic shift right by 6 (==/64) to match Python integer division
        // for non-negative offsets; delta can be signed but offset is non-negative.
        sum_q = $signed({1'b0, y0_w, 6'b0}); // y0 << 6
        sum_q = sum_q + interp;              // (y0<<6) + delta*frac

        // Now divide by 64 with arithmetic shift right (signed).
        result_pre = sum_q >>> 6;

        // Clamp to [0, ACC_SCALE]
        if (result_pre < 0) begin
            result_neg = 17'd0;
        end else if (result_pre > 25'sd65536) begin
            result_neg = 17'd65536;
        end else begin
            result_neg = result_pre[16:0];
        end

        result_pos = 17'd65536;
        result_unclamped = x_is_nonneg ? result_pos : result_neg;
    end

    // Register output for one-cycle latency.
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            valid_out <= 1'b0;
            exp_q0_16 <= 17'd0;
        end else begin
            valid_out <= valid_in;
            if (valid_in) begin
                exp_q0_16 <= result_unclamped;
            end
        end
    end

endmodule
