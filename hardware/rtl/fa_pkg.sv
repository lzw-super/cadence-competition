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
    // QK dot-product with d=64 Q8.8 * Q8.8: each product is 32-bit,
    // summing 64 products needs 38 bits. Use 40-bit signed for safety.
    localparam int DOT_W      = 40;
    // Scale multiply: dot(40-bit) * scale_q(16-bit) => 56-bit, shift >> 2*FRAC_W = 16
    localparam int SCALED_W   = 40;

    // ---------- Reciprocal ----------
    localparam int RECIP_FRAC = 24;
    localparam int NR_ITERATIONS = 3;

    // ---------- Exp LUT ----------
    localparam int EXP_LUT_SIZE = 512;
    localparam int signed EXP_LUT_INPUT_MIN = -32768; // Q8.8
    localparam int signed EXP_LUT_INPUT_MAX = 256;    // Q8.8
    localparam int EXP_LUT_STEP = (EXP_LUT_INPUT_MAX - EXP_LUT_INPUT_MIN) / EXP_LUT_SIZE;

    // ---------- Tiling ----------
    localparam int BR = 1;            // query block rows (baseline)
    localparam int BC = 64;           // key/value block columns (baseline)

    // ---------- FSM states ----------
    typedef enum logic [3:0] {
        ST_IDLE       = 4'd0,
        ST_LOAD_Q     = 4'd1,
        ST_LOAD_KV    = 4'd2,
        ST_QK_DOT     = 4'd3,
        ST_MASK_SCALE = 4'd4,
        ST_SOFTMAX    = 4'd5,
        ST_PV_ACCUM   = 4'd6,
        ST_NEXT_TILE  = 4'd7,
        ST_NORMALIZE  = 4'd8,
        ST_WRITEBACK  = 4'd9,
        ST_DONE       = 4'd10
    } fa_state_t;

endpackage
