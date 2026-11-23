"""
IO Data Generator — sdr_medical_crypto_core Verification
=========================================================
Generates:
    input.hex           — plaintext bytes  (one 2-digit hex byte per line)
    expected_output.hex — ciphertext bytes (one 2-digit hex byte per line)

Both files are directly consumable by Verilog $readmemh / $writememh.

Usage
-----
    python gen_io_data.py
"""

import sys, os
import numpy as np

# ── Import SW reference (must be in same directory) ───────────────────────
sys.path.insert(0, os.path.dirname(__file__))
from sw_reference_block import HenonBCM_State, encrypt_block_sw

# ══════════════════════════════════════════════════════════════════════════
#  CONFIGURATION — must match testbench parameters
# ══════════════════════════════════════════════════════════════════════════
SEED_X     = 16787       # Confirmed seed X  (= 16384 ^ hash_contribution)
SEED_Y     = 6453        # Confirmed seed Y  (=  6553 ^ hash_contribution)
LFSR_SEED  = 0xACE1
NUM_BLOCKS = 4           # Number of 16-byte blocks  (TB parameter NUM_BLOCKS)
BLOCK_SIZE = 16

OUTPUT_DIR = os.path.dirname(os.path.abspath(__file__))


# ══════════════════════════════════════════════════════════════════════════
#  PLAINTEXT TEST VECTORS
# ══════════════════════════════════════════════════════════════════════════

def build_test_vectors() -> list[np.ndarray]:
    """
    Returns a list of NUM_BLOCKS plaintext blocks:
      Block 0 : sequential 0x00-0x0F  (easy to verify by eye)
      Block 1 : all-zeros             (exposes raw key stream)
      Block 2 : all-0xFF              (inverted key stream)
      Block 3 : pseudo-random bytes   (general stress)
    """
    rng = np.random.default_rng(0xDEADBEEF)
    blocks = [
        np.arange(BLOCK_SIZE, dtype=np.uint8),                        # sequential
        np.zeros(BLOCK_SIZE, dtype=np.uint8),                         # all-zeros
        np.full(BLOCK_SIZE, 0xFF, dtype=np.uint8),                    # all-ones
        rng.integers(0, 256, BLOCK_SIZE, dtype=np.uint8),             # random
    ]
    # If NUM_BLOCKS > 4, append more random blocks
    for _ in range(NUM_BLOCKS - 4):
        blocks.append(rng.integers(0, 256, BLOCK_SIZE, dtype=np.uint8))
    return blocks[:NUM_BLOCKS]


# ══════════════════════════════════════════════════════════════════════════
#  ENCRYPT ALL BLOCKS
# ══════════════════════════════════════════════════════════════════════════

def encrypt_all(blocks: list[np.ndarray]) -> list[np.ndarray]:
    """Run all blocks through the SW reference model in order (stateful)."""
    gen = HenonBCM_State(SEED_X, SEED_Y, LFSR_SEED)
    return [encrypt_block_sw(blk, gen) for blk in blocks]


# ══════════════════════════════════════════════════════════════════════════
#  HEX FILE I/O
# ══════════════════════════════════════════════════════════════════════════

def write_hex(path: str, blocks: list[np.ndarray]) -> None:
    """Write one byte per line in uppercase 2-digit hex (Verilog $readmemh format)."""
    with open(path, "w") as f:
        for blk in blocks:
            for byte in blk:
                f.write(f"{int(byte):02X}\n")

def read_hex(path: str) -> np.ndarray:
    """Read a $readmemh-style file back into a flat uint8 array."""
    values = []
    with open(path) as f:
        for line in f:
            s = line.strip()
            if s and not s.startswith("//"):
                values.append(int(s, 16))
    return np.array(values, dtype=np.uint8)


# ══════════════════════════════════════════════════════════════════════════
#  MAIN
# ══════════════════════════════════════════════════════════════════════════

def main():
    print("=" * 60)
    print("  IO Data Generator — sdr_medical_crypto_core")
    print("=" * 60)
    print(f"  Seeds  : X={SEED_X}, Y={SEED_Y}, LFSR=0x{LFSR_SEED:04X}")
    print(f"  Blocks : {NUM_BLOCKS}  ({NUM_BLOCKS * BLOCK_SIZE} bytes total)")
    print()

    # Build and encrypt
    pt_blocks = build_test_vectors()
    ct_blocks = encrypt_all(pt_blocks)

    # Paths
    in_path  = os.path.join(OUTPUT_DIR, "input.hex")
    out_path = os.path.join(OUTPUT_DIR, "expected_output.hex")

    # Write files
    write_hex(in_path,  pt_blocks)
    write_hex(out_path, ct_blocks)

    print(f"  Written: {in_path}")
    print(f"  Written: {out_path}")
    print()

    # Pretty-print test vectors for verification
    header = f"  {'Block':>5}  {'Plaintext (hex)':38}  {'Ciphertext (hex)'}"
    print(header)
    print("  " + "-" * (len(header) - 2))
    for i, (pt, ct) in enumerate(zip(pt_blocks, ct_blocks)):
        pt_str = " ".join(f"{b:02X}" for b in pt)
        ct_str = " ".join(f"{b:02X}" for b in ct)
        print(f"  Block {i}  {pt_str}  →  {ct_str}")

    # Self-verify: re-read files and compare
    print()
    pt_read = read_hex(in_path)
    ct_read = read_hex(out_path)
    pt_flat = np.concatenate(pt_blocks)
    ct_flat = np.concatenate(ct_blocks)
    ok_in  = np.array_equal(pt_read, pt_flat)
    ok_out = np.array_equal(ct_read, ct_flat)
    print(f"  File self-check  input.hex          : {'PASS ✓' if ok_in  else 'FAIL ✗'}")
    print(f"  File self-check  expected_output.hex: {'PASS ✓' if ok_out else 'FAIL ✗'}")
    print()
    print("  Run the Verilog TB then compare with:")
    print("    python compare_results.py")


if __name__ == "__main__":
    main()
