"""
Comparator — sdr_medical_crypto_core Verification
===================================================
Compares  hw_output.hex  (produced by Verilog testbench)
     vs.  expected_output.hex  (produced by gen_io_data.py / SW golden model)

Exits with:
    0  — all bytes match (PASS)
    1  — at least one mismatch or file error (FAIL)

Usage
-----
    python compare_results.py
    python compare_results.py [hw_file] [expected_file]
"""

import sys
import os
import numpy as np

# ── Configuration ─────────────────────────────────────────────────────────
BLOCK_SIZE   = 16
DEFAULT_RTL    = "rtl_output.txt"
DEFAULT_GOLDEN = "gpy gen_io_data.pyolden_output.txt"


# ── File I/O ──────────────────────────────────────────────────────────────

def read_hex_file(path: str) -> np.ndarray:
    """
    Parse a Verilog $writememh / $readmemh style hex file.
    Accepts upper or lower case hex, ignores blank lines and // comments.
    Returns a flat uint8 NumPy array.
    """
    values = []
    with open(path, "r") as f:
        for lineno, raw in enumerate(f, 1):
            line = raw.strip()
            if not line or line.startswith("//"):
                continue
            # Strip inline comment
            line = line.split("//")[0].strip()
            if not line:
                continue
            try:
                values.append(int(line, 16) & 0xFF)
            except ValueError:
                print(f"  [WARN] {path}:{lineno}: could not parse '{line}', skipping")
    return np.array(values, dtype=np.uint8)


# ── Comparison logic ──────────────────────────────────────────────────────

def compare(hw_path: str, exp_path: str) -> int:
    """
    Returns 0 if all bytes match, 1 otherwise.
    """
    banner = "=" * 60
    print(banner)
    print("  HW vs SW Comparison — sdr_medical_crypto_core")
    print(banner)

    # ── Load files ────────────────────────────────────────────────────────
    for path in [hw_path, exp_path]:
        if not os.path.isfile(path):
            print(f"\n  ERROR: File not found: {path}")
            print("  Make sure both  gen_io_data.py  and the Verilog TB have run.\n")
            return 1

    hw_bytes  = read_hex_file(hw_path)
    exp_bytes = read_hex_file(exp_path)

    print(f"\n  HW file  : {hw_path}  ({len(hw_bytes)} bytes)")
    print(f"  EXP file : {exp_path}  ({len(exp_bytes)} bytes)")

    # ── Length check ──────────────────────────────────────────────────────
    if len(hw_bytes) != len(exp_bytes):
        print(f"\n  [FAIL] Length mismatch: hw={len(hw_bytes)} vs exp={len(exp_bytes)}")
        return 1

    n_bytes     = len(hw_bytes)
    n_blocks    = n_bytes // BLOCK_SIZE
    print(f"  Comparing {n_bytes} bytes  ({n_blocks} blocks × {BLOCK_SIZE} bytes)\n")

    # ── Byte-by-byte comparison ───────────────────────────────────────────
    mismatches = []
    for i, (hw, exp) in enumerate(zip(hw_bytes, exp_bytes)):
        if hw != exp:
            mismatches.append((i, int(hw), int(exp)))

    # ── Report ────────────────────────────────────────────────────────────
    if not mismatches:
        print("  ┌─────────────────────────────────────────────────┐")
        print("  │  RESULT: ALL BYTES MATCH  ✓  — HW == SW golden  │")
        print("  └─────────────────────────────────────────────────┘")
        print(f"\n  {n_bytes} / {n_bytes} bytes correct (100.00%)")
        print()
        return 0
    else:
        n_bad = len(mismatches)
        print(f"  ┌─────────────────────────────────────────────────┐")
        print(f"  │  RESULT: {n_bad:4d} BYTE(S) MISMATCH  ✗              │")
        print(f"  └─────────────────────────────────────────────────┘")
        print(f"\n  {n_bytes - n_bad} / {n_bytes} bytes correct "
              f"({100.0*(n_bytes-n_bad)/n_bytes:.2f}%)")
        print()
        print(f"  {'ByteIdx':>8}  {'BlkNo':>5}  {'Offset':>6}  {'HW':>6}  {'EXP':>6}  Status")
        print("  " + "-" * 52)
        for idx, hw, exp in mismatches[:32]:  # cap at 32 lines
            blk = idx // BLOCK_SIZE
            off = idx %  BLOCK_SIZE
            print(f"  {idx:8d}  {blk:5d}  {off:6d}  0x{hw:02X}    0x{exp:02X}  ✗")
        if len(mismatches) > 32:
            print(f"  ... ({len(mismatches)-32} more mismatches not shown)")
        print()

        # ── Block-level summary ───────────────────────────────────────────
        bad_blocks = sorted({idx // BLOCK_SIZE for idx, _, _ in mismatches})
        print(f"  Blocks with errors: {bad_blocks}")
        print()
        return 1


# ── Block-by-block hex dump (always shown for traceability) ──────────────

def hex_dump(hw_path: str, exp_path: str) -> None:
    """Print side-by-side block hex dump."""
    try:
        hw_bytes  = read_hex_file(hw_path)
        exp_bytes = read_hex_file(exp_path)
    except Exception:
        return

    n = min(len(hw_bytes), len(exp_bytes))
    n_blocks = n // BLOCK_SIZE
    if n_blocks == 0:
        return

    print("  Block-by-block hex dump:")
    print(f"  {'Blk':>4}  {'Type':>3}  {'Bytes':}")
    print("  " + "-" * 58)
    for b in range(n_blocks):
        s = b * BLOCK_SIZE
        e = s + BLOCK_SIZE
        hw_row  = hw_bytes[s:e]
        exp_row = exp_bytes[s:e]
        hw_str  = " ".join(f"{v:02X}" for v in hw_row)
        exp_str = " ".join(f"{v:02X}" for v in exp_row)
        match   = "✓" if np.array_equal(hw_row, exp_row) else "✗"
        print(f"  {b:4d}   HW  {hw_str}  {match}")
        if not np.array_equal(hw_row, exp_row):
            print(f"  {b:4d}  EXP  {exp_str}")
    print()


# ── Entry point ───────────────────────────────────────────────────────────

if __name__ == "__main__":
    hw_path  = sys.argv[1] if len(sys.argv) > 1 else DEFAULT_HW
    exp_path = sys.argv[2] if len(sys.argv) > 2 else DEFAULT_EXP

    # Change to script directory so relative paths work
    os.chdir(os.path.dirname(os.path.abspath(__file__)))

    exit_code = compare(hw_path, exp_path)
    hex_dump(hw_path, exp_path)
    sys.exit(exit_code)
