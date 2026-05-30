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

MAE_THRESH = 0.03
MAXAE_THRESH = 0.10
N, D = 256, 64

TILE_CONFIGS = [
    (1, 64),
    (1, 32),
    (4, 64),
    (4, 32),
    (8, 32),
]


def compute_errors(ref: np.ndarray, test: np.ndarray):
    abs_err = np.abs(ref - test)
    mae = float(np.mean(abs_err))
    max_ae = float(np.max(abs_err))
    per_row_max = np.max(abs_err, axis=1)
    worst_row = int(np.argmax(per_row_max))
    worst_elem = int(np.argmax(abs_err[worst_row]))
    return mae, max_ae, per_row_max, worst_row, worst_elem


def golden_from_quantized_input(Q, K, V, causal=True, scale=None):
    Q_q = Q8_8.to_float(Q8_8.from_float(Q))
    K_q = Q8_8.to_float(Q8_8.from_float(K))
    V_q = Q8_8.to_float(Q8_8.from_float(V))
    return flash_attention_float(Q_q, K_q, V_q, causal=causal, scale=scale)


def run_tile_sweep(vectors, scale):
    """Item 1: Tile sweep across ALL test cases x ALL tile configs (6 x 5 = 30)."""
    print(f"\n{'─'*70}")
    print("  [1] Tiled Model Tile Sweep (full case x tile matrix)")
    print(f"{'─'*70}")
    all_pass = True
    results = []
    worst_mae = 0.0
    worst_max_ae = 0.0
    worst_combo = None

    print(f"  {'Case':<14} {'Br×Bc':<10} {'MAE':>9} {'MaxAE':>9} {'Status':>8}")
    for case_name, (Q, K, V) in vectors.items():
        O_ref = golden_from_quantized_input(Q, K, V, scale=scale)
        for Br, Bc in TILE_CONFIGS:
            O_t = flash_attention_tiled_fixed(Q, K, V, Br=Br, Bc=Bc, scale=scale)
            mae, max_ae, _, wr, we = compute_errors(O_ref, O_t)
            ok = mae <= MAE_THRESH and max_ae <= MAXAE_THRESH
            if not ok:
                all_pass = False
            if mae > worst_mae:
                worst_mae = mae
            if max_ae > worst_max_ae:
                worst_max_ae = max_ae
                worst_combo = (case_name, Br, Bc)
            tag = "PASS" if ok else "FAIL"
            print(f"  {case_name:<14} {Br}×{Bc:<6} {mae:>9.6f} {max_ae:>9.6f} {tag:>8}")
            results.append({
                "case": case_name, "Br": Br, "Bc": Bc,
                "mae": mae, "max_ae": max_ae,
                "worst_row": wr, "worst_elem": we, "pass": ok,
            })

    print(f"\n  worst MAE   = {worst_mae:.6f}")
    print(f"  worst MaxAE = {worst_max_ae:.6f}"
          + (f"  ({worst_combo[0]} Br={worst_combo[1]} Bc={worst_combo[2]})"
             if worst_combo else ""))
    return all_pass, {
        "configs": results,
        "worst_mae": worst_mae,
        "worst_max_ae": worst_max_ae,
        "worst_combo": worst_combo,
    }


def run_hardware_tests(vectors, scale):
    """Item 2+6+7: Hardware model with Newton-Raphson and refined cycles."""
    print(f"\n{'─'*70}")
    print("  [2] Hardware Model (LUT exp + Newton-Raphson reciprocal)")
    print(f"{'─'*70}")
    all_pass = True
    results = []
    print(f"  {'Case':<16} {'MAE':>8} {'MaxAE':>8} {'Status':>8} {'Cycles':>10}")
    for name, (Q, K, V) in vectors.items():
        O_ref = golden_from_quantized_input(Q, K, V, scale=scale)
        O_hw, stats = flash_attention_hardware_model(Q, K, V, Br=1, Bc=64, scale=scale)
        mae, max_ae, per_row, wr, we = compute_errors(O_ref, O_hw)
        ok = mae <= MAE_THRESH and max_ae <= MAXAE_THRESH
        if not ok:
            all_pass = False
        print(f"  {name:<16} {mae:>8.5f} {max_ae:>8.5f} "
              f"{'PASS' if ok else 'FAIL':>8} {stats['cycle_estimate']:>10,}")
        results.append({
            "model": "hardware", "case": name, "mae": mae, "max_ae": max_ae,
            "worst_row": wr, "worst_elem": we,
            "per_row_max": [float(x) for x in per_row],
            "cycles": stats["cycle_estimate"],
            "cycle_breakdown": stats["cycle_breakdown"],
            "rd_bytes": stats["rd_bytes"], "wr_bytes": stats["wr_bytes"],
        })
    return all_pass, results


def run_boundary_assertions(vectors, scale):
    """Item 5: Explicit assertions for row 0, block boundaries, last row."""
    print(f"\n{'─'*70}")
    print("  [3] Boundary Row Assertions")
    print(f"{'─'*70}")
    Q, K, V = vectors["random"]
    O_ref = golden_from_quantized_input(Q, K, V, scale=scale)
    O_hw, _ = flash_attention_hardware_model(Q, K, V, Br=1, Bc=64, scale=scale)
    _, _, per_row, _, _ = compute_errors(O_ref, O_hw)

    boundary_rows = [0, 1, 63, 64, 127, 128, N - 2, N - 1]
    all_pass = True
    print(f"  {'Row':<8} {'MaxAE':>10} {'Status':>8} {'Note':<30}")
    for r in boundary_rows:
        ok = per_row[r] <= MAXAE_THRESH
        if not ok:
            all_pass = False
        note = ""
        if r == 0:
            note = "first row (self-attend only)"
        elif r == N - 1:
            note = "last row (full context)"
        elif r in (63, 64, 127, 128):
            note = f"Bc=64 block boundary"
        print(f"  {r:<8} {per_row[r]:>10.6f} {'PASS' if ok else 'FAIL':>8} {note:<30}")

    assert all_pass, "Boundary row assertions failed!"
    return all_pass


def main():
    scale = 1.0 / np.sqrt(D)

    print("=" * 70)
    print("FlashAttention Software Verification (Full)")
    print(f"  N={N}, d={D}, Q8.8, causal=True")
    print(f"  Targets: MAE <= {MAE_THRESH}, MaxAE <= {MAXAE_THRESH}")
    print("=" * 70)

    vectors = generate_test_vectors(N=N, d=D)
    all_pass = True

    pass1, res_tile = run_tile_sweep(vectors, scale)
    all_pass &= pass1

    pass2, res_hw = run_hardware_tests(vectors, scale)
    all_pass &= pass2

    pass3 = run_boundary_assertions(vectors, scale)
    all_pass &= pass3

    print(f"\n{'='*70}")
    print(f"  RESULT: {'ALL TESTS PASSED' if all_pass else 'SOME TESTS FAILED'}")
    print(f"{'='*70}")

    os.makedirs("reports", exist_ok=True)
    report = {
        "pass": all_pass,
        "tile_sweep": res_tile,
        "hardware": res_hw,
    }
    with open("reports/verification_report.json", "w") as f:
        json.dump(report, f, indent=2)
    print("  Report saved to: reports/verification_report.json")

    return 0 if all_pass else 1


if __name__ == "__main__":
    sys.exit(main())
