#!/usr/bin/env python3
"""
Export Python-side hardware_model._EXP_LUT to a hex file matching the RTL ROM
format (513 entries, one 5-hex-digit unsigned value per line, value in [0, 65536]),
and optionally diff against the on-disk RTL hex files.

Usage:
    python check_exp_lut.py           # write fa_exp_lut.hex.py and diff against RTL/sim
    python check_exp_lut.py --write   # also overwrite hardware/{rtl,sim}/fa_exp_lut.hex
"""
import argparse
import os
import sys

from flash_attention.hardware_model import _EXP_LUT, _EXP_LUT_SIZE, ACC_SCALE

REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
RTL_HEX = os.path.join(REPO_ROOT, "hardware", "rtl", "fa_exp_lut.hex")
SIM_HEX = os.path.join(REPO_ROOT, "hardware", "sim", "fa_exp_lut.hex")
SW_REF_HEX = os.path.join(os.path.dirname(__file__), "fa_exp_lut.hex.py")


def render_hex_lines():
    if len(_EXP_LUT) != _EXP_LUT_SIZE + 1:
        raise RuntimeError(
            f"_EXP_LUT length {len(_EXP_LUT)} != EXP_LUT_SIZE+1 {_EXP_LUT_SIZE + 1}"
        )
    lines = []
    for i, v in enumerate(_EXP_LUT):
        iv = int(v)
        if iv < 0 or iv > ACC_SCALE:
            raise RuntimeError(
                f"LUT[{i}] = {iv} out of [0, {ACC_SCALE}] — RTL ROM cannot hold it"
            )
        lines.append(f"{iv:05X}")
    return lines


def read_hex_file(path):
    with open(path) as f:
        return [line.strip().upper() for line in f if line.strip()]


def compare(ref_lines, path):
    if not os.path.isfile(path):
        return False, f"missing: {path}"
    on_disk = read_hex_file(path)
    if len(on_disk) != len(ref_lines):
        return False, f"{path}: line count {len(on_disk)} != {len(ref_lines)}"
    mismatches = [
        (i, on_disk[i], ref_lines[i])
        for i in range(len(ref_lines))
        if on_disk[i] != ref_lines[i]
    ]
    if mismatches:
        head = mismatches[:5]
        detail = ", ".join(f"L{i}:{a}->{b}" for i, a, b in head)
        return False, f"{path}: {len(mismatches)} mismatches ({detail}...)"
    return True, f"{path}: OK ({len(ref_lines)} entries)"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--write", action="store_true",
                    help="also overwrite hardware/{rtl,sim}/fa_exp_lut.hex")
    args = ap.parse_args()

    lines = render_hex_lines()

    with open(SW_REF_HEX, "w") as f:
        f.write("\n".join(lines) + "\n")
    print(f"Wrote Python reference LUT to: {SW_REF_HEX} ({len(lines)} entries)")

    ok = True
    for path in (RTL_HEX, SIM_HEX):
        good, msg = compare(lines, path)
        print(("  PASS  " if good else "  FAIL  ") + msg)
        if not good:
            ok = False

    if args.write:
        for path in (RTL_HEX, SIM_HEX):
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w") as f:
                f.write("\n".join(lines) + "\n")
            print(f"  WROTE {path}")
        ok = True

    if not ok:
        print("\nLUT mismatch detected. Re-run with --write to sync, or update RTL.")
        sys.exit(1)
    print("\nLUT consistency OK.")


if __name__ == "__main__":
    main()
