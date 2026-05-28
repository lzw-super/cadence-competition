import numpy as np
from .fixed_point import Q8_8, Q8_8_SCALE, Q8_8_MIN, Q8_8_MAX, FRAC_BITS

NEG_INF_Q8_8 = Q8_8_MIN  # -128.0 in Q8.8


def _exp_fixed(x_q8_8: np.ndarray) -> np.ndarray:
    """
    Fixed-point exp approximation for Q8.8 input.
    Uses float exp internally then quantizes back to Q8.8.
    This models a hardware LUT + interpolation approach.
    Input x should be <= 0 (after subtracting row max).
    """
    x_float = x_q8_8.astype(np.float64) / Q8_8_SCALE
    exp_float = np.exp(x_float)
    exp_q8_8 = np.round(exp_float * Q8_8_SCALE).astype(np.int32)
    return np.clip(exp_q8_8, 0, Q8_8_MAX).astype(np.int16)


def _exp_fixed_high_prec(x_q8_8: np.ndarray) -> np.ndarray:
    """
    Higher precision exp for accumulator path.
    Returns result in 32-bit fixed-point (16 fractional bits).
    """
    x_float = x_q8_8.astype(np.float64) / Q8_8_SCALE
    exp_float = np.exp(x_float)
    scale_32 = 1 << 16
    exp_32 = np.round(exp_float * scale_32).astype(np.int64)
    return np.clip(exp_32, 0, (1 << 31) - 1)


def flash_attention_tiled_fixed(
    Q_fp: np.ndarray,
    K_fp: np.ndarray,
    V_fp: np.ndarray,
    Br: int = 1,
    Bc: int = 64,
    causal: bool = True,
    scale: float = None,
    acc_bits: int = 40,
    quantize_output: bool = False,
) -> np.ndarray:
    """
    Tiled online softmax FlashAttention in fixed-point arithmetic.
    Models the hardware datapath with Q8.8 I/O and wider internal accumulators.

    Args:
        Q_fp, K_fp, V_fp: [N, d] float64 (will be quantized to Q8.8)
        Br: query block size (rows)
        Bc: key/value block size (rows)
        causal: apply causal mask
        scale: 1/sqrt(d) by default
        acc_bits: internal accumulator bit width
    Returns:
        O: [N, d] float64 output (dequantized from Q8.8)
    """
    N, d = Q_fp.shape
    if scale is None:
        scale = 1.0 / np.sqrt(d)

    Q_q = Q8_8.from_float(Q_fp)
    K_q = Q8_8.from_float(K_fp)
    V_q = Q8_8.from_float(V_fp)
    scale_q = Q8_8.from_float(np.array([scale]))[0]

    ACC_FRAC = 16
    ACC_SCALE = 1 << ACC_FRAC

    O_out = np.zeros((N, d), dtype=np.float64)

    num_kv_blocks = (N + Bc - 1) // Bc

    for i_start in range(0, N, Br):
        i_end = min(i_start + Br, N)
        Qi = Q_q[i_start:i_end, :]  # [Br_actual, d] Q8.8
        Br_actual = i_end - i_start

        m = np.full(Br_actual, -1e30, dtype=np.float64)
        l = np.zeros(Br_actual, dtype=np.float64)
        acc = np.zeros((Br_actual, d), dtype=np.float64)

        for j_start in range(0, N, Bc):
            j_end = min(j_start + Bc, N)
            Kj = K_q[j_start:j_end, :]  # [Bc_actual, d]
            Vj = V_q[j_start:j_end, :]  # [Bc_actual, d]
            Bc_actual = j_end - j_start

            scores = np.zeros((Br_actual, Bc_actual), dtype=np.float64)
            for bi in range(Br_actual):
                for bj in range(Bc_actual):
                    dot = np.sum(
                        Qi[bi, :].astype(np.int64) * Kj[bj, :].astype(np.int64)
                    )
                    scaled = (dot * int(scale_q)) >> (2 * FRAC_BITS)
                    scores[bi, bj] = scaled / Q8_8_SCALE

            if causal:
                for bi in range(Br_actual):
                    for bj in range(Bc_actual):
                        if (j_start + bj) > (i_start + bi):
                            scores[bi, bj] = -128.0

            row_max_new = np.max(scores, axis=1)
            m_new = np.maximum(m, row_max_new)

            exp_scores = np.exp(scores - m_new[:, None])
            alpha = np.exp(m - m_new)

            l = l * alpha + np.sum(exp_scores, axis=1)
            acc = acc * alpha[:, None] + exp_scores @ Q8_8.to_float(Vj)
            m = m_new

        O_row = acc / l[:, None]
        O_out[i_start:i_end, :] = O_row

    if quantize_output:
        O_q = Q8_8.from_float(O_out)
        return Q8_8.to_float(O_q)
    return O_out
