import numpy as np


def flash_attention_float(
    Q: np.ndarray,
    K: np.ndarray,
    V: np.ndarray,
    causal: bool = True,
    scale: float = None,
) -> np.ndarray:
    """
    Floating-point reference implementation of Scaled Dot-Product Attention.
    O = softmax((Q @ K^T) / sqrt(d) + mask) @ V

    Args:
        Q, K, V: [N, d] float64 arrays
        causal: whether to apply causal mask
        scale: scaling factor, defaults to 1/sqrt(d)
    Returns:
        O: [N, d] float64 output
    """
    N, d = Q.shape
    if scale is None:
        scale = 1.0 / np.sqrt(d)

    scores = Q @ K.T * scale

    if causal:
        mask = np.triu(np.ones((N, N), dtype=np.float64), k=1)
        scores = scores + mask * (-1e9)

    row_max = np.max(scores, axis=1, keepdims=True)
    exp_scores = np.exp(scores - row_max)
    row_sum = np.sum(exp_scores, axis=1, keepdims=True)
    P = exp_scores / row_sum

    O = P @ V
    return O
