#!/usr/bin/env python3
"""
FlashAttention Software Golden Model Verification
==================================================
Implements and verifies:
1. Floating-point reference (golden model)
2. Fixed-point tiled online softmax (hardware-aligned model)

Competition specs:
- N=256, d=64, Q8.8 fixed-point
- Causal mask support
- MAE <= 0.03, MaxAE <= 0.10
"""
import sys
import time
import numpy as np

from flash_attention import (
    flash_attention_float,
    flash_attention_tiled_fixed,
    generate_test_vectors,
    Q8_8,
)


def compute_errors(ref: np.ndarray, test: np.ndarray):
    """Compute MAE and MaxAE between reference and test outputs."""
    abs_err = np.abs(ref - test)
    mae = np.mean(abs_err)
    max_ae = np.max(abs_err)
    return mae, max_ae


def run_single_test(name, Q, K, V, Br, Bc):
    """Run a single test case and report errors."""
    N, d = Q.shape
    scale = 1.0 / np.sqrt(d)

    O_ref = flash_attention_float(Q, K, V, causal=True, scale=scale)

    O_tiled = flash_attention_tiled_fixed(
        Q, K, V, Br=Br, Bc=Bc, causal=True, scale=scale
    )

    O_ref_q = Q8_8.to_float(Q8_8.from_float(O_ref))

    mae, max_ae = compute_errors(O_ref_q, O_tiled)
    return mae, max_ae, O_ref, O_tiled


def main():
    N = 256
    d = 64
    print("=" * 70)
    print("FlashAttention Software Verification")
    print(f"  N={N}, d={d}, format=Q8.8, causal=True")
    print(f"  Target: MAE <= 0.03, MaxAE <= 0.10")
    print("=" * 70)

    vectors = generate_test_vectors(N=N, d=d)

    configs = [
        (1, 64),
        (1, 32),
        (4, 64),
        (4, 32),
        (8, 32),
    ]

    all_pass = True

    for Br, Bc in configs:
        print(f"\n{'─' * 70}")
        print(f"  Block config: Br={Br}, Bc={Bc}")
        print(f"{'─' * 70}")
        print(f"  {'Test Case':<20} {'MAE':>10} {'MaxAE':>10} {'Status':>10}")
        print(f"  {'─' * 52}")

        for name, (Q, K, V) in vectors.items():
            t0 = time.time()
            mae, max_ae, _, _ = run_single_test(name, Q, K, V, Br, Bc)
            elapsed = time.time() - t0

            mae_ok = mae <= 0.03
            max_ok = max_ae <= 0.10
            status = "PASS" if (mae_ok and max_ok) else "FAIL"
            if status == "FAIL":
                all_pass = False

            print(
                f"  {name:<20} {mae:>10.6f} {max_ae:>10.6f} "
                f"{status:>10} ({elapsed:.2f}s)"
            )

    print(f"\n{'=' * 70}")
    if all_pass:
        print("  RESULT: ALL TESTS PASSED")
    else:
        print("  RESULT: SOME TESTS FAILED")
    print(f"{'=' * 70}")

    return 0 if all_pass else 1


if __name__ == "__main__":
    sys.exit(main())
