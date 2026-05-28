#!/usr/bin/env python3
"""
FlashAttention Software Golden Model Verification
- Floating-point reference (golden model)
- Fixed-point tiled online softmax (mixed precision)
- Hardware-aligned model (LUT exp, integer datapath)
- Quantized-input golden comparison (fair RTL reference)

Specs: N=256, d=64, Q8.8, causal, MAE<=0.03, MaxAE<=0.10
"""
import sys
import os
import time
import json
import numpy as np

from flash_attention import (
    flash_attention_float,
    flash_attention_tiled_fixed,
    flash_attention_hardware_model,
    generate_test_vectors,
    Q8_8,
)


def compute_errors(ref: np.ndarray, test: np.ndarray):
    abs_err = np.abs(ref - test)
    mae = np.mean(abs_err)
    max_ae = np.max(abs_err)
    per_row_max = np.max(abs_err, axis=1)
    return mae, max_ae, per_row_max


def golden_from_quantized_input(Q, K, V, causal=True, scale=None):
    """Compute golden output using quantized-then-dequantized inputs (fair RTL reference)."""
    Q_q = Q8_8.to_float(Q8_8.from_float(Q))
    K_q = Q8_8.to_float(Q8_8.from_float(K))
    V_q = Q8_8.to_float(Q8_8.from_float(V))
    return flash_attention_float(Q_q, K_q, V_q, causal=causal, scale=scale)


def main():
    N, d = 256, 64
    scale = 1.0 / np.sqrt(d)
    MAE_THRESH, MAXAE_THRESH = 0.03, 0.10

    print("=" * 70)
    print("FlashAttention Software Verification (Enhanced)")
    print(f"  N={N}, d={d}, Q8.8, causal=True")
    print(f"  Targets: MAE <= {MAE_THRESH}, MaxAE <= {MAXAE_THRESH}")
    print("=" * 70)

    vectors = generate_test_vectors(N=N, d=d)
    results = []
    all_pass = True

    # --- Tiled model regression (Br=1, Bc=64) ---
    print(f"\n{'─'*70}")
    print("  [1] Tiled Model (mixed precision) - Br=1, Bc=64")
    print(f"{'─'*70}")
    print(f"  {'Case':<16} {'MAE':>8} {'MaxAE':>8} {'RowMaxAE':>10} {'Status':>8}")
    for name, (Q, K, V) in vectors.items():
        O_ref = golden_from_quantized_input(Q, K, V, scale=scale)
        O_tiled = flash_attention_tiled_fixed(Q, K, V, Br=1, Bc=64, scale=scale)
        mae, max_ae, per_row = compute_errors(O_ref, O_tiled)
        ok = mae <= MAE_THRESH and max_ae <= MAXAE_THRESH
        if not ok:
            all_pass = False
        print(f"  {name:<16} {mae:>8.5f} {max_ae:>8.5f} {per_row.max():>10.5f} {'PASS' if ok else 'FAIL':>8}")
        results.append({"model": "tiled", "case": name, "mae": mae, "max_ae": max_ae})

    # --- Hardware model regression (Br=1, Bc=64) ---
    print(f"\n{'─'*70}")
    print("  [2] Hardware Model (LUT exp, integer datapath) - Br=1, Bc=64")
    print(f"{'─'*70}")
    print(f"  {'Case':<16} {'MAE':>8} {'MaxAE':>8} {'Status':>8} {'Cycles':>10}")
    for name, (Q, K, V) in vectors.items():
        O_ref = golden_from_quantized_input(Q, K, V, scale=scale)
        t0 = time.time()
        O_hw, stats = flash_attention_hardware_model(Q, K, V, Br=1, Bc=64, scale=scale)
        elapsed = time.time() - t0
        mae, max_ae, _ = compute_errors(O_ref, O_hw)
        ok = mae <= MAE_THRESH and max_ae <= MAXAE_THRESH
        if not ok:
            all_pass = False
        print(f"  {name:<16} {mae:>8.5f} {max_ae:>8.5f} {'PASS' if ok else 'FAIL':>8} {stats['cycle_estimate']:>10,}")
        results.append({"model": "hardware", "case": name, "mae": mae, "max_ae": max_ae,
                        "cycles": stats["cycle_estimate"], "rd_bytes": stats["rd_bytes"],
                        "wr_bytes": stats["wr_bytes"]})

    # --- Boundary row analysis (hardware model, random case) ---
    print(f"\n{'─'*70}")
    print("  [3] Boundary Row Analysis (hardware model, random)")
    print(f"{'─'*70}")
    Q, K, V = vectors["random"]
    O_ref = golden_from_quantized_input(Q, K, V, scale=scale)
    O_hw, _ = flash_attention_hardware_model(Q, K, V, Br=1, Bc=64, scale=scale)
    _, _, per_row = compute_errors(O_ref, O_hw)
    boundary_rows = [0, 1, N//2, N-2, N-1]
    print(f"  {'Row':<8} {'MaxAE':>10} {'Note':<30}")
    for r in boundary_rows:
        note = ""
        if r == 0:
            note = "first row (attends only to self)"
        elif r == N-1:
            note = "last row (attends to all)"
        print(f"  {r:<8} {per_row[r]:>10.6f} {note:<30}")

    # --- Summary ---
    print(f"\n{'='*70}")
    print(f"  RESULT: {'ALL TESTS PASSED' if all_pass else 'SOME TESTS FAILED'}")
    print(f"{'='*70}")

    # Save report
    os.makedirs("reports", exist_ok=True)
    report_path = "reports/verification_report.json"
    with open(report_path, "w") as f:
        json.dump({"pass": all_pass, "results": results}, f, indent=2)
    print(f"  Report saved to: {report_path}")

    return 0 if all_pass else 1


if __name__ == "__main__":
    sys.exit(main())
