// FlashAttention shared parameters and types.
// Aligned with software/flash_attention/hardware_model.py.

package fa_pkg;

    // ---------- Dimensions ----------
    localparam int N = 256;           // sequence length
    localparam int D = 64;            // head dimension

    // ---------- Q8.8 fixed-point ----------
    localparam int DATA_W  = 16;      // total bit width
    localparam int FRAC_W  = 8;       // fractional bits
    localparam int INT_W   = 8;       // integer bits (including sign)
    localparam int Q8_8_SCALE = 1 << FRAC_W; // 256
    localparam int signed Q8_8_MIN = -(1 << (DATA_W - 1)); // -32768
    localparam int signed Q8_8_MAX =  (1 << (DATA_W - 1)) - 1; // 32767

    // ---------- Internal accumulator ----------
    localparam int ACC_FRAC   = 16;   // exp/softmax accumulator fractional bits
    localparam int ACC_SCALE  = 1 << ACC_FRAC; // 65536
    localparam int DOT_W      = 40;
    localparam int SCALED_W   = 40;

    // ---------- Reciprocal ----------
    localparam int RECIP_FRAC = 24;
    localparam int NR_ITERATIONS = 3;

    // ---------- Exp LUT ----------
    localparam int EXP_LUT_SIZE = 512;
    localparam int signed EXP_LUT_INPUT_MIN = -32768;
    localparam int signed EXP_LUT_INPUT_MAX = 256;
    localparam int EXP_LUT_STEP = (EXP_LUT_INPUT_MAX - EXP_LUT_INPUT_MIN) / EXP_LUT_SIZE;

    // ---------- Tiling ----------
    localparam int BR = 1;
    localparam int BC = 64;

    // ---------- AXI4-Lite register offsets ----------
    localparam logic [7:0] REG_CTRL         = 8'h00;
    localparam logic [7:0] REG_STATUS       = 8'h04;
    localparam logic [7:0] REG_CFG          = 8'h08;
    localparam logic [7:0] REG_Q_BASE_L     = 8'h14;
    localparam logic [7:0] REG_Q_BASE_H     = 8'h18;
    localparam logic [7:0] REG_K_BASE_L     = 8'h1C;
    localparam logic [7:0] REG_K_BASE_H     = 8'h20;
    localparam logic [7:0] REG_V_BASE_L     = 8'h24;
    localparam logic [7:0] REG_V_BASE_H     = 8'h28;
    localparam logic [7:0] REG_O_BASE_L     = 8'h2C;
    localparam logic [7:0] REG_O_BASE_H     = 8'h30;
    localparam logic [7:0] REG_STRIDE_BYTES = 8'h34;
    localparam logic [7:0] REG_NEG_LARGE    = 8'h38;
    localparam logic [7:0] REG_SCALE        = 8'h3C;
    localparam logic [7:0] REG_CYCLES       = 8'h40;
    localparam logic [7:0] REG_RD_BYTES     = 8'h44;
    localparam logic [7:0] REG_WR_BYTES     = 8'h48;

    // ---------- AXI burst parameters ----------
    localparam int AXI_DATA_W       = 32;
    localparam int AXI_BYTES_PER_BEAT = AXI_DATA_W / 8; // 4
    localparam int AXI_MAX_BURST_LEN  = 16;

    // ---------- Buffer sizes ----------
    // Whole-sequence KV resident: fa_core indexes K/V with row=j_tile+bj across
    // the full N rows, so the buffer must hold all N*D elements (32 KB at Q8.8).
    // SYN_SMALL_KV reduces KV buffer to 4 rows for memory-limited synthesis flows.
`ifdef SYN_SMALL_KV
    localparam int KV_BUF_DEPTH = 4 * D; // 256 elements — synthesis-only reduced config
`else
    localparam int KV_BUF_DEPTH = N * D; // 16384 elements (single bank)
`endif

endpackage
