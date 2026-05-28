import numpy as np
from .fixed_point import Q8_8, Q8_8_SCALE, Q8_8_MIN, Q8_8_MAX, FRAC_BITS

NEG_INF_Q8_8 = Q8_8_MIN
ACC_FRAC = 16
ACC_SCALE = 1 << ACC_FRAC

# 512-entry LUT for exp(x), x in Q8.8 range [-128, 0]
_EXP_LUT_SIZE = 512
_EXP_LUT_INPUT_MIN = -32768
_EXP_LUT_INPUT_MAX = 256
_EXP_LUT_STEP = (_EXP_LUT_INPUT_MAX - _EXP_LUT_INPUT_MIN) // _EXP_LUT_SIZE

_EXP_LUT = np.zeros(_EXP_LUT_SIZE + 1, dtype=np.int64)
for _i in range(_EXP_LUT_SIZE + 1):
    _x_q8_8 = _EXP_LUT_INPUT_MIN + _i * _EXP_LUT_STEP
    _x_float = _x_q8_8 / Q8_8_SCALE
    _EXP_LUT[_i] = min(int(np.round(np.exp(_x_float) * ACC_SCALE)), ACC_SCALE)


def exp_lut_piecewise(x_q8_8: np.ndarray) -> np.ndarray:
    """LUT + linear interpolation exp. Input Q8.8, output Q0.16 [0, 65536]."""
    x = np.asarray(x_q8_8, dtype=np.int64)
    result = np.where(x >= 0, np.int64(ACC_SCALE), np.int64(0))
    mask = x < 0
    if np.any(mask):
        xm = np.clip(x[mask], _EXP_LUT_INPUT_MIN, -1)
        offset = xm - _EXP_LUT_INPUT_MIN
        idx = np.clip(offset // _EXP_LUT_STEP, 0, _EXP_LUT_SIZE - 1)
        frac = offset % _EXP_LUT_STEP
        y0 = _EXP_LUT[idx]
        y1 = _EXP_LUT[idx + 1]
        result[mask] = np.clip(y0 + ((y1 - y0) * frac) // _EXP_LUT_STEP, 0, ACC_SCALE)
    return result


def flash_attention_hardware_model(
    Q_fp: np.ndarray, K_fp: np.ndarray, V_fp: np.ndarray,
    Br: int = 1, Bc: int = 64, causal: bool = True, scale: float = None,
) -> tuple[np.ndarray, dict]:
    """Hardware-aligned FlashAttention with LUT exp and integer datapath."""
    N, d = Q_fp.shape
    if scale is None:
        scale = 1.0 / np.sqrt(d)

    Q_q = Q8_8.from_float(Q_fp)
    K_q = Q8_8.from_float(K_fp)
    V_q = Q8_8.from_float(V_fp)
    scale_q = Q8_8.from_float(np.array([scale]))[0]

    O_out = np.zeros((N, d), dtype=np.int16)
    rd_bytes, wr_bytes, total_macs, cycle_est = 0, 0, 0, 0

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

            scores_q = np.full((Br_actual, Bc_actual), Q8_8_MIN, dtype=np.int16)
            for bi in range(Br_actual):
                for bj in range(Bc_actual):
                    if causal and (j_start + bj) > (i_start + bi):
                        continue
                    dot = np.sum(Qi[bi, :].astype(np.int64) * Kj[bj, :].astype(np.int64))
                    scaled = (dot * int(scale_q)) >> (2 * FRAC_BITS)
                    scores_q[bi, bj] = np.clip(scaled, Q8_8_MIN, Q8_8_MAX)
                    total_macs += d

            for bi in range(Br_actual):
                row_max_new = int(np.max(scores_q[bi, :]))
                m_new = max(int(m_int[bi]), row_max_new)

                diff_old = max(int(m_int[bi]) - m_new, Q8_8_MIN)
                alpha = int(exp_lut_piecewise(np.array([diff_old]))[0])

                l_acc[bi] = (l_acc[bi] * alpha) >> ACC_FRAC
                o_acc[bi, :] = (o_acc[bi, :] * alpha) >> ACC_FRAC

                for bj in range(Bc_actual):
                    diff_score = max(int(scores_q[bi, bj]) - m_new, Q8_8_MIN)
                    p = int(exp_lut_piecewise(np.array([diff_score]))[0])
                    l_acc[bi] += p
                    for dk in range(d):
                        o_acc[bi, dk] += (p * int(Vj[bj, dk])) >> FRAC_BITS
                    total_macs += d

                m_int[bi] = np.int16(np.clip(m_new, Q8_8_MIN, Q8_8_MAX))

            cycle_est += Br_actual * Bc_actual * (d // 8 + 4)

        for bi in range(Br_actual):
            if l_acc[bi] > 0:
                for dk in range(d):
                    val = (o_acc[bi, dk] * Q8_8_SCALE) // l_acc[bi]
                    O_out[i_start + bi, dk] = np.clip(int(val), Q8_8_MIN, Q8_8_MAX)

        wr_bytes += Br_actual * d * 2
        cycle_est += Br_actual * d * 2

    stats = {
        "rd_bytes": rd_bytes, "wr_bytes": wr_bytes,
        "total_macs": total_macs, "cycle_estimate": cycle_est,
        "num_q_blocks": (N + Br - 1) // Br, "num_kv_blocks": (N + Bc - 1) // Bc,
    }
    return Q8_8.to_float(O_out), stats
