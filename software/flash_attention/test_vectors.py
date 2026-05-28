import numpy as np
from .fixed_point import Q8_8


def generate_test_vectors(N: int = 256, d: int = 64, seed: int = 42):
    """Generate a suite of test vectors for FlashAttention verification."""
    vectors = {}

    rng = np.random.default_rng(seed)
    Q = rng.uniform(-1.0, 1.0, (N, d))
    K = rng.uniform(-1.0, 1.0, (N, d))
    V = rng.uniform(-1.0, 1.0, (N, d))
    vectors["random"] = (Q, K, V)

    vectors["zeros"] = (
        np.zeros((N, d)),
        np.zeros((N, d)),
        np.zeros((N, d)),
    )

    vectors["ones"] = (
        np.ones((N, d)) * 0.5,
        np.ones((N, d)) * 0.5,
        np.ones((N, d)) * 0.5,
    )

    Q_inc = np.arange(N * d).reshape(N, d).astype(np.float64)
    Q_inc = (Q_inc / (N * d) - 0.5) * 2.0
    K_inc = Q_inc.copy()
    V_inc = Q_inc.copy()
    vectors["incremental"] = (Q_inc, K_inc, V_inc)

    Q_ext = rng.choice([-127.0 / 256, 127.0 / 256], size=(N, d))
    K_ext = rng.choice([-127.0 / 256, 127.0 / 256], size=(N, d))
    V_ext = rng.choice([-127.0 / 256, 127.0 / 256], size=(N, d))
    vectors["extreme"] = (Q_ext, K_ext, V_ext)

    Q_small = rng.uniform(-0.01, 0.01, (N, d))
    K_small = rng.uniform(-0.01, 0.01, (N, d))
    V_small = rng.uniform(-0.01, 0.01, (N, d))
    vectors["small_values"] = (Q_small, K_small, V_small)

    return vectors


def save_test_vector_binary(filepath: str, Q: np.ndarray, K: np.ndarray, V: np.ndarray):
    """Save Q/K/V as Q8.8 binary files for hardware simulation."""
    Q_q = Q8_8.from_float(Q)
    K_q = Q8_8.from_float(K)
    V_q = Q8_8.from_float(V)
    Q_q.tofile(f"{filepath}_Q.bin")
    K_q.tofile(f"{filepath}_K.bin")
    V_q.tofile(f"{filepath}_V.bin")


def save_output_binary(filepath: str, O: np.ndarray):
    """Save output O as Q8.8 binary for hardware comparison."""
    O_q = Q8_8.from_float(O)
    O_q.tofile(f"{filepath}_O.bin")
