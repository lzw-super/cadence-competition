"""Pytest regression tests for FlashAttention software verification."""
import sys
import os
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

import numpy as np
import pytest

from flash_attention import (
    flash_attention_float,
    flash_attention_tiled_fixed,
    flash_attention_hardware_model,
    generate_test_vectors,
    Q8_8,
)

N, D = 256, 64
SCALE = 1.0 / np.sqrt(D)
MAE_THRESH = 0.03
MAXAE_THRESH = 0.10


@pytest.fixture(scope="module")
def vectors():
    return generate_test_vectors(N=N, d=D)


def _golden_quantized(Q, K, V):
    Q_q = Q8_8.to_float(Q8_8.from_float(Q))
    K_q = Q8_8.to_float(Q8_8.from_float(K))
    V_q = Q8_8.to_float(Q8_8.from_float(V))
    return flash_attention_float(Q_q, K_q, V_q, causal=True, scale=SCALE)


class TestTiledModel:
    @pytest.mark.parametrize("Br,Bc", [(1, 64), (1, 32), (4, 64), (4, 32), (8, 32)])
    def test_tile_configs(self, vectors, Br, Bc):
        Q, K, V = vectors["random"]
        O_ref = _golden_quantized(Q, K, V)
        O_t = flash_attention_tiled_fixed(Q, K, V, Br=Br, Bc=Bc, scale=SCALE)
        mae = float(np.mean(np.abs(O_ref - O_t)))
        max_ae = float(np.max(np.abs(O_ref - O_t)))
        assert mae <= MAE_THRESH, f"Br={Br},Bc={Bc} MAE={mae:.5f}"
        assert max_ae <= MAXAE_THRESH, f"Br={Br},Bc={Bc} MaxAE={max_ae:.5f}"

    @pytest.mark.parametrize("case", ["random", "zeros", "ones", "incremental",
                                       "extreme", "small_values"])
    @pytest.mark.parametrize("Br,Bc", [(1, 64), (1, 32), (4, 64), (4, 32), (8, 32)])
    def test_full_case_tile_matrix(self, vectors, case, Br, Bc):
        """6 case x 5 tile = 30 combinations full sweep."""
        Q, K, V = vectors[case]
        O_ref = _golden_quantized(Q, K, V)
        O_t = flash_attention_tiled_fixed(Q, K, V, Br=Br, Bc=Bc, scale=SCALE)
        mae = float(np.mean(np.abs(O_ref - O_t)))
        max_ae = float(np.max(np.abs(O_ref - O_t)))
        assert mae <= MAE_THRESH, f"{case} Br={Br},Bc={Bc} MAE={mae:.5f}"
        assert max_ae <= MAXAE_THRESH, f"{case} Br={Br},Bc={Bc} MaxAE={max_ae:.5f}"

    def test_quantize_output(self, vectors):
        Q, K, V = vectors["random"]
        O_q = flash_attention_tiled_fixed(Q, K, V, Br=1, Bc=64, scale=SCALE,
                                          quantize_output=True)
        O_q_roundtrip = Q8_8.to_float(Q8_8.from_float(O_q))
        np.testing.assert_array_equal(O_q, O_q_roundtrip)


class TestHardwareModel:
    @pytest.mark.parametrize("case", ["random", "ones", "small_values"])
    def test_accuracy(self, vectors, case):
        Q, K, V = vectors[case]
        O_ref = _golden_quantized(Q, K, V)
        O_hw, stats = flash_attention_hardware_model(Q, K, V, Br=1, Bc=64, scale=SCALE)
        mae = float(np.mean(np.abs(O_ref - O_hw)))
        max_ae = float(np.max(np.abs(O_ref - O_hw)))
        assert mae <= MAE_THRESH, f"{case} MAE={mae:.5f}"
        assert max_ae <= MAXAE_THRESH, f"{case} MaxAE={max_ae:.5f}"

    def test_newton_vs_division(self, vectors):
        Q, K, V = vectors["random"]
        O_nr, _ = flash_attention_hardware_model(Q, K, V, Br=1, Bc=64, scale=SCALE,
                                                  use_newton_reciprocal=True)
        O_div, _ = flash_attention_hardware_model(Q, K, V, Br=1, Bc=64, scale=SCALE,
                                                   use_newton_reciprocal=False)
        diff = float(np.max(np.abs(O_nr - O_div)))
        assert diff < 0.02, f"Newton vs division diff={diff:.5f}"

    def test_cycle_breakdown(self, vectors):
        Q, K, V = vectors["random"]
        _, stats = flash_attention_hardware_model(Q, K, V, Br=1, Bc=64, scale=SCALE)
        assert "cycle_breakdown" in stats
        assert stats["cycle_estimate"] > 0
        assert stats["config"]["mac_lanes"] == 8

    def test_boundary_rows(self, vectors):
        Q, K, V = vectors["random"]
        O_ref = _golden_quantized(Q, K, V)
        O_hw, _ = flash_attention_hardware_model(Q, K, V, Br=1, Bc=64, scale=SCALE)
        abs_err = np.abs(O_ref - O_hw)
        per_row = np.max(abs_err, axis=1)
        for r in [0, 1, 63, 64, 127, 128, N - 2, N - 1]:
            assert per_row[r] <= MAXAE_THRESH, f"Row {r} MaxAE={per_row[r]:.5f}"


class TestFixedPoint:
    def test_roundtrip(self):
        x = np.array([0.5, -0.5, 1.0, -1.0, 0.0])
        q = Q8_8.from_float(x)
        y = Q8_8.to_float(q)
        np.testing.assert_allclose(x, y, atol=1.0 / 256)

    def test_saturation(self):
        x = np.array([200.0, -200.0])
        q = Q8_8.from_float(x)
        assert q[0] == 32767
        assert q[1] == -32768


class TestQ88BoundarySweep:
    """Systematic scan near Q8.8 saturation / underflow edges."""

    @pytest.mark.parametrize("val,expected", [
        (127.99609375, 32767),    # +max representable
        (-128.0, -32768),         # -max representable
        (127.996, 32767),         # just below +max -> still +max after round
        (128.0, 32767),           # +overflow -> saturate
        (-128.5, -32768),         # -overflow -> saturate
        (1000.0, 32767),
        (-1000.0, -32768),
    ])
    def test_saturation_edges(self, val, expected):
        q = Q8_8.from_float(np.array([val]))
        assert int(q[0]) == expected, f"from_float({val}) = {int(q[0])} != {expected}"

    def test_underflow_to_zero(self):
        tiny = np.array([1e-6, -1e-6, 1.0 / 512, -1.0 / 512])
        q = Q8_8.from_float(tiny)
        np.testing.assert_array_equal(q, np.zeros_like(q))

    def test_just_above_lsb(self):
        x = np.array([1.0 / 256, -1.0 / 256, 2.0 / 256])
        q = Q8_8.from_float(x)
        np.testing.assert_array_equal(q, np.array([1, -1, 2], dtype=np.int16))

    def test_roundtrip_sweep_full_range(self):
        x = np.linspace(-127.99, 127.99, 4096)
        q = Q8_8.from_float(x)
        y = Q8_8.to_float(q)
        np.testing.assert_allclose(x, y, atol=1.0 / 256 + 1e-9)

    def test_mul_saturation(self):
        a = Q8_8.from_float(np.array([100.0, -100.0, 100.0]))
        b = Q8_8.from_float(np.array([100.0,  100.0, -100.0]))
        out = Q8_8.mul(a, b)
        assert int(out[0]) == 32767
        assert int(out[1]) == -32768
        assert int(out[2]) == -32768

    def test_mul_lsb_precision(self):
        a = Q8_8.from_float(np.array([1.0, 0.5, 0.25]))
        b = Q8_8.from_float(np.array([1.0, 0.5, 0.25]))
        out = Q8_8.mul(a, b)
        np.testing.assert_array_equal(
            Q8_8.to_float(out), np.array([1.0, 0.25, 0.0625])
        )

    def test_dot_product_saturation(self):
        a = Q8_8.from_float(np.full(64, 1.0))
        b = Q8_8.from_float(np.full(64, 2.0))
        out = Q8_8.dot_product(a, b)
        assert int(out) == 32767

    def test_dot_product_zero(self):
        a = Q8_8.from_float(np.zeros(64))
        b = Q8_8.from_float(np.ones(64))
        out = Q8_8.dot_product(a, b)
        assert int(out) == 0
