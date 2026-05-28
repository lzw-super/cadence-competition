import numpy as np

FRAC_BITS = 8
INT_BITS = 8
TOTAL_BITS = 16
Q8_8_SCALE = 1 << FRAC_BITS  # 256
Q8_8_MIN = -(1 << (TOTAL_BITS - 1))  # -32768
Q8_8_MAX = (1 << (TOTAL_BITS - 1)) - 1  # 32767


class Q8_8:
    """Q8.8 signed fixed-point arithmetic utilities."""

    @staticmethod
    def from_float(x: np.ndarray) -> np.ndarray:
        scaled = np.round(x * Q8_8_SCALE).astype(np.int32)
        return np.clip(scaled, Q8_8_MIN, Q8_8_MAX).astype(np.int16)

    @staticmethod
    def to_float(x: np.ndarray) -> np.ndarray:
        return x.astype(np.float64) / Q8_8_SCALE

    @staticmethod
    def mul(a: np.ndarray, b: np.ndarray) -> np.ndarray:
        """Multiply two Q8.8 values, return Q8.8 result."""
        product = a.astype(np.int32) * b.astype(np.int32)
        result = (product + (1 << (FRAC_BITS - 1))) >> FRAC_BITS
        return np.clip(result, Q8_8_MIN, Q8_8_MAX).astype(np.int16)

    @staticmethod
    def dot_product(a: np.ndarray, b: np.ndarray, acc_bits: int = 40) -> np.int64:
        """Dot product with extended accumulator precision."""
        products = a.astype(np.int64) * b.astype(np.int64)
        acc = np.sum(products)
        result = (acc + (1 << (FRAC_BITS - 1))) >> FRAC_BITS
        return np.clip(result, Q8_8_MIN, Q8_8_MAX).astype(np.int16)

    @staticmethod
    def matmul(a: np.ndarray, b: np.ndarray) -> np.ndarray:
        """Matrix multiply [M,K] x [K,N] -> [M,N] in Q8.8."""
        M, K = a.shape
        N = b.shape[1]
        result = np.zeros((M, N), dtype=np.int16)
        for i in range(M):
            for j in range(N):
                acc = np.sum(a[i, :].astype(np.int64) * b[:, j].astype(np.int64))
                val = (acc + (1 << (FRAC_BITS - 1))) >> FRAC_BITS
                result[i, j] = np.clip(val, Q8_8_MIN, Q8_8_MAX)
        return result
