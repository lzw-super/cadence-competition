#!/usr/bin/env python3
"""
Generate test vectors for RTL simulation.
- Binary .bin (Q8.8 int16) for all 6 cases under test_vectors/<case>_{Q,K,V,O}.bin
- Hex (one 16-bit value per line) for all 6 cases under test_vectors/hex/<case>/{Q,K,V,O_ref}.hex
"""
import os
import numpy as np

from flash_attention import (
    flash_attention_float,
    generate_test_vectors,
    Q8_8,
    save_test_vector_binary,
    save_output_binary,
)


def _save_hex(path: str, data: np.ndarray):
    """Write Q8.8 int16 array as one 4-hex-digit value per line."""
    flat = data.flatten()
    with open(path, "w") as f:
        for val in flat:
            f.write(f"{int(val) & 0xFFFF:04X}\n")
    return len(flat)


def main():
    N = 256
    d = 64
    out_dir = os.path.join(os.path.dirname(__file__), "test_vectors")
    os.makedirs(out_dir, exist_ok=True)

    vectors = generate_test_vectors(N=N, d=d)

    print(f"Generating test vectors in: {out_dir}")
    print(f"  N={N}, d={d}, format=Q8.8 (int16, row-major)")
    print()

    hex_root = os.path.join(out_dir, "hex")
    os.makedirs(hex_root, exist_ok=True)

    total_files = 0
    for name, (Q, K, V) in vectors.items():
        prefix = os.path.join(out_dir, name)
        save_test_vector_binary(prefix, Q, K, V)

        Q_q = Q8_8.from_float(Q)
        K_q = Q8_8.from_float(K)
        V_q = Q8_8.from_float(V)
        O_ref_float = flash_attention_float(
            Q8_8.to_float(Q_q), Q8_8.to_float(K_q), Q8_8.to_float(V_q),
            causal=True,
        )
        save_output_binary(prefix, O_ref_float)
        O_q = Q8_8.from_float(O_ref_float)

        q_bytes = N * d * 2
        print(f"  [{name}] binary:")
        print(f"    {name}_Q.bin / _K.bin / _V.bin / _O.bin ({q_bytes} bytes each)")

        case_hex_dir = os.path.join(hex_root, name)
        os.makedirs(case_hex_dir, exist_ok=True)
        print(f"  [{name}] hex ({case_hex_dir}):")
        for tag, data in [("Q", Q_q), ("K", K_q), ("V", V_q), ("O_ref", O_q)]:
            path = os.path.join(case_hex_dir, f"{tag}.hex")
            n = _save_hex(path, data)
            print(f"    {tag}.hex ({n} entries)")
            total_files += 1
        total_files += 4

    legacy_dir = hex_root
    rng = np.random.default_rng(42)
    Q = rng.uniform(-1.0, 1.0, (N, d))
    K = rng.uniform(-1.0, 1.0, (N, d))
    V = rng.uniform(-1.0, 1.0, (N, d))
    Q_q = Q8_8.from_float(Q)
    K_q = Q8_8.from_float(K)
    V_q = Q8_8.from_float(V)
    O_ref = flash_attention_float(
        Q8_8.to_float(Q_q), Q8_8.to_float(K_q), Q8_8.to_float(V_q), causal=True
    )
    O_q = Q8_8.from_float(O_ref)
    for tag, data in [("Q", Q_q), ("K", K_q), ("V", V_q), ("O_ref", O_q)]:
        _save_hex(os.path.join(legacy_dir, f"{tag}.hex"), data)

    print(f"\nDone. Cases: {len(vectors)}  hex files total: {len(vectors) * 4 + 4}")


if __name__ == "__main__":
    main()
