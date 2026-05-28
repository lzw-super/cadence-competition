#!/usr/bin/env python3
"""
Generate binary test vectors for RTL simulation.
Exports Q/K/V inputs and expected O outputs in Q8.8 binary format.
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


def main():
    N = 256
    d = 64
    out_dir = os.path.join(os.path.dirname(__file__), "test_vectors")
    os.makedirs(out_dir, exist_ok=True)

    vectors = generate_test_vectors(N=N, d=d)

    print(f"Generating test vectors in: {out_dir}")
    print(f"  N={N}, d={d}, format=Q8.8 (int16, row-major)")
    print()

    for name, (Q, K, V) in vectors.items():
        prefix = os.path.join(out_dir, name)
        save_test_vector_binary(prefix, Q, K, V)

        Q_q = Q8_8.to_float(Q8_8.from_float(Q))
        K_q = Q8_8.to_float(Q8_8.from_float(K))
        V_q = Q8_8.to_float(Q8_8.from_float(V))
        O_ref = flash_attention_float(Q_q, K_q, V_q, causal=True)
        save_output_binary(prefix, O_ref)

        q_bytes = N * d * 2
        print(f"  {name}:")
        print(f"    {name}_Q.bin  ({q_bytes} bytes)")
        print(f"    {name}_K.bin  ({q_bytes} bytes)")
        print(f"    {name}_V.bin  ({q_bytes} bytes)")
        print(f"    {name}_O.bin  ({q_bytes} bytes)")

    hex_dir = os.path.join(out_dir, "hex")
    os.makedirs(hex_dir, exist_ok=True)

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

    for name, data in [("Q", Q_q), ("K", K_q), ("V", V_q), ("O_ref", O_q)]:
        path = os.path.join(hex_dir, f"{name}.hex")
        with open(path, "w") as f:
            flat = data.flatten()
            for val in flat:
                f.write(f"{int(val) & 0xFFFF:04X}\n")
        print(f"  hex/{name}.hex ({len(flat)} entries)")

    print(f"\nDone. Total files: {len(vectors) * 4 + 4}")


if __name__ == "__main__":
    main()
