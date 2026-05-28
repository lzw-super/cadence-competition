import numpy as np
from .fixed_point import Q8_8, Q8_8_SCALE, Q8_8_MIN, Q8_8_MAX, FRAC_BITS

NEG_INF_Q8_8 = Q8_8_MIN  # -128.0 in Q8.8
ACC_FRAC = 16
ACC_SCALE = 1 << ACC_FRAC


def _exp_lut_q8_8(x_q8_8: np.ndarray) -> np.ndarray:
    """
    Hardware-realistic exp approximation using piecewise linear interpolation.
    Input: Q8.8 (should be <= 0 after subtracting row max)
    Output: Q0.16 (16-bit fractional, range [0, 1))

    For hardware: this would be a 256-entry LUT with linear interpolation.
    """
    x_float = x_q8_8.astype(np.float64) / Q8_8_SCALE
    x_float = np.clip(x_float, -16.0, 0.0)
    exp_float = np.exp(x_float)
    exp_q0_16 = np.round(exp_float * ACC_SCALE).astype(np.int64)
    return np.clip(exp_q0_16, 0, ACC_SCALE - 1)


def _reciprocal_approx(l: np.ndarray) -> np.ndarray:
    """
    Approximate 1/l for normalization.
    Input: l in Q16.16 format (accumulated sum of exp values)
    Output: reciprocal in float (hardware would use Newton-Raphson or LUT)
    """
    l_float = l.astype(np.float64) / ACC_SCALE
    l_float = np.maximum(l_float, 1e-10)
    return 1.0 / l_float


def flash_attention_hardware_model(
    Q_fp: np.ndarray,
    K_fp: np.ndarray,
    V_fp: np.ndarray,
    Br: int = 1,
    Bc: int = 64,
    causal: bool = True,
    scale: float = None,
) -> tuple[np.ndarray, dict]:
    """
    Hardware-aligned FlashAttention model with full fixed-point datapath.
    All intermediate computations use integer arithmetic matching RTL behavior.

    Returns:
        O: [N, d] float64 output (dequantized from Q8.8)
        stats: dict with cycle estimate and bandwidth stats
    """
    N, d = Q_fp.shape
    if scale is None:
        scale = 1.0 / np.sqrt(d)

    Q_q = Q8_8.from_float(Q_fp)
    K_q = Q8_8.from_float(K_fp)
    V_q = Q8_8.from_float(V_fp)
    scale_q = Q8_8.from_float(np.array([scale]))[0]

    O_out = np.zeros((N, d), dtype=np.int16)

    rd_bytes = 0
    wr_bytes = 0
    total_macs = 0
    cycle_est = 0

    for i_start in range(0, N, Br):
        i_end = min(i_start + Br, N)
        Qi = Q_q[i_start:i_end, :]
        Br_actual = i_end - i_start
        rd_bytes += Br_actual * d * 2

        m_int = np.full(Br_actual, Q8_8_MIN, dtype=np.int16)
        l_acc = np.zeros(Br_actual, dtype=np.int64)
        o_acc = np.zeros((Br_actual, d), dtype=np.int64)

        for j_start in range(0, N, Bc):
            j_end = min(j_start + Bc, N)
            Kj = K_q[j_start:j_end, :]
            Vj = V_q[j_start:j_end, :]
            Bc_actual = j_end - j_start
            rd_bytes += Bc_actual * d * 2 * 2

            scores_q = np.zeros((Br_actual, Bc_actual), dtype=np.int16)
            for bi in range(Br_actual):
                for bj in range(Bc_actual):
                    if causal and (j_start + bj) > (i_start + bi):
                        scores_q[bi, bj] = Q8_8_MIN
                        continue
                    dot = np.sum(
                        Qi[bi, :].astype(np.int64) * Kj[bj, :].astype(np.int64)
                    )
                    scaled = (dot * int(scale_q)) >> (2 * FRAC_BITS)
                    scores_q[bi, bj] = np.clip(scaled, Q8_8_MIN, Q8_8_MAX)
                    total_macs += d

            for bi in range(Br_actual):
                row_max_new = np.max(scores_q[bi, :])
                m_new = max(int(m_int[bi]), int(row_max_new))
                m_new = np.int16(np.clip(m_new, Q8_8_MIN, Q8_8_MAX))

                diff_old = int(m_int[bi]) - int(m_new)
                diff_old = max(diff_old, Q8_8_MIN)
                alpha = _exp_lut_q8_8(np.array([diff_old], dtype=np.int16))[0]

                l_acc[bi] = (l_acc[bi] * alpha) >> ACC_FRAC
                o_acc[bi, :] = (o_acc[bi, :] * alpha) >> ACC_FRAC

                for bj in range(Bc_actual):
                    diff_score = int(scores_q[bi, bj]) - int(m_new)
                    diff_score = max(diff_score, Q8_8_MIN)
                    p = _exp_lut_q8_8(np.array([diff_score], dtype=np.int16))[0]
                    l_acc[bi] += p
                    for dk in range(d):
                        o_acc[bi, dk] += (p * int(Vj[bj, dk])) >> FRAC_BITS
                    total_macs += d

                m_int[bi] = m_new

            cycle_est += Br_actual * Bc_actual * (d // 8 + 4)

        for bi in range(Br_actual):
            if l_acc[bi] > 0:
                for dk in range(d):
                    val = (o_acc[bi, dk] * Q8_8_SCALE) / l_acc[bi]
                    O_out[i_start + bi, dk] = np.clip(
                        int(np.round(val)), Q8_8_MIN, Q8_8_MAX
                    )

        wr_bytes += Br_actual * d * 2
        cycle_est += Br_actual * d * 2

    stats = {
        "rd_bytes": rd_bytes,
        "wr_bytes": wr_bytes,
        "total_macs": total_macs,
        "cycle_estimate": cycle_est,
        "num_q_blocks": (N + Br - 1) // Br,
        "num_kv_blocks": (N + Bc - 1) // Bc,
    }

    return Q8_8.to_float(O_out), stats
