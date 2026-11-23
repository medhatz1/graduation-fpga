"""
SW Reference Model — sdr_medical_crypto_core  (SDR_to_BCM_module)
=================================================================
Replicates the Verilog RTL behaviour cycle-accurately for one 16-byte block.

RTL behaviour re-stated
-----------------------
For bytes 0-14  (rx_cnt 0-14):
    rx_pt [rx_cnt] ← data_in
    rx_key[rx_cnt] ← current_key          (chaos-gen output that cycle)
    rx_shift_amt   ← current_shift_amt    (latched on rx_cnt == 0 only)

For byte 15 (rx_cnt == 15) — block-transformation trigger:
    for i in 0..15:
        orig_idx  = (i - rx_shift_amt) & 0xF   # 4-bit natural wrap
        pt_val    = data_in[15]  if orig_idx == 15 else rx_pt[orig_idx]
        key_val   = current_key  if i       == 15 else rx_key[i]
        tx_ct[i]  = pt_val ^ key_val

Simplification proof
--------------------
    pt_val[i]  = plaintext[(i - shift) & 0xF]   == np.roll(pt, shift)[i]
    key_val[i] = key generated at step i          == keys[i]
    cipher[i]  = np.roll(pt, shift)[i] ^ keys[i]
"""

import numpy as np

# ── Hardware Constants (must match RTL parameters) ─────────────────────────
A_Q16      = 91750     # 1.4  × 65536
B_Q16      = 19660     # 0.3  × 65536
ONE_Q16    = 65536     # 1.0  × 65536
LFSR_POLYS = [0xB400, 0x8016, 0x8021, 0x820A]


def _i32(v) -> np.int32:
    """Force value to 32-bit signed integer (mimics Verilog signed 32-bit wrap)."""
    return np.int32(v)


class HenonBCM_State:
    """
    Stateful Henon BCM generator that mirrors the henon_polymorphic_bcm RTL module.

    Timing model
    ------------
    - Combinatorial outputs (key_byte, shift_amt) are derived from the
      CURRENT stored state (x, y, lfsr).  The RTL module computes x_next
      combinatorially; outputs are taken from x_next.
    - State advances on each call to step() — equivalent to posedge clk
      with en=1 in the RTL.
    """

    def __init__(self, seed_x: int, seed_y: int, lfsr_seed: int):
        self.x    = _i32(seed_x)
        self.y    = _i32(seed_y)
        self.lfsr = np.uint16(lfsr_seed)

    # ------------------------------------------------------------------
    def step(self) -> tuple[np.uint8, np.uint8]:
        """
        One generator step.
        Returns (key_byte, shift_amt) derived from x_next.
        Advances internal state (x, y, lfsr).
        """
        # ── LFSR feedback (poly selected by bits[13:12] of |y_current|) ──
        abs_y     = int(abs(int(self.y)))           # Python int — no overflow
        poly_idx  = (abs_y & 0x3000) >> 12
        poly      = LFSR_POLYS[poly_idx]
        lsb       = int(self.lfsr) & 1
        lfsr_next = np.uint16(int(self.lfsr) >> 1)
        if lsb:
            lfsr_next ^= np.uint16(poly)

        # ── Henon map step ─────────────────────────────────────────────
        b_lfsr  = _i32(int(lfsr_next) & 0x07)
        x_sq    = _i32((int(self.x) * int(self.x)) >> 16)
        ax2     = _i32((A_Q16 * int(x_sq))         >> 16)
        x_next  = _i32(ONE_Q16 - int(ax2) + int(self.y) + int(b_lfsr))
        y_next  = _i32((B_Q16  * int(self.x))       >> 16)

        # ── Derive outputs from x_next ─────────────────────────────────
        key_byte  = np.uint8((int(x_next) & 0xFF) ^ ((int(x_next) >> 16) & 0xFF))
        shift_amt = np.uint8(int(abs(int(x_next))) & 0x0F)

        # ── Advance state ──────────────────────────────────────────────
        self.x    = x_next
        self.y    = y_next
        self.lfsr = lfsr_next

        return key_byte, shift_amt

    def clone(self) -> "HenonBCM_State":
        """Return a copy of the current state (for forking enc/dec test)."""
        s = HenonBCM_State(0, 0, 0)
        s.x, s.y, s.lfsr = self.x, self.y, self.lfsr
        return s


# ── Block-level encrypt ────────────────────────────────────────────────────

def encrypt_block_sw(plaintext_16: np.ndarray, gen: HenonBCM_State) -> np.ndarray:
    """
    Encrypt exactly one 16-byte block through sdr_medical_crypto_core.

    Parameters
    ----------
    plaintext_16 : uint8 array of length 16
    gen          : HenonBCM_State (advances in-place; matches RTL generator)

    Returns
    -------
    ciphertext   : uint8 array of length 16
    """
    assert len(plaintext_16) == 16, "Block must be exactly 16 bytes"

    # Generate 16 (key_byte, shift_amt) pairs — one per RX byte
    keys   = np.zeros(16, dtype=np.uint8)
    shifts = np.zeros(16, dtype=np.uint8)
    for i in range(16):
        keys[i], shifts[i] = gen.step()

    # rx_shift_amt is latched from the FIRST byte's generator output (rx_cnt == 0)
    rx_shift_amt = int(shifts[0]) & 0xF

    # Block transformation  (see proof in module docstring)
    ciphertext = np.zeros(16, dtype=np.uint8)
    for i in range(16):
        orig_idx       = (i - rx_shift_amt) & 0xF   # 4-bit natural wrap
        pt_val         = int(plaintext_16[orig_idx])
        key_val        = int(keys[i])
        ciphertext[i]  = np.uint8(pt_val ^ key_val)

    return ciphertext


# ── Block-level decrypt (SW only — no RTL counterpart) ────────────────────

def decrypt_block_sw(ciphertext_16: np.ndarray, gen: HenonBCM_State) -> np.ndarray:
    """
    Decrypt one 16-byte block.  Regenerates the same keys/shifts and reverses
    the permutation, giving back the original plaintext.
    """
    assert len(ciphertext_16) == 16

    keys   = np.zeros(16, dtype=np.uint8)
    shifts = np.zeros(16, dtype=np.uint8)
    for i in range(16):
        keys[i], shifts[i] = gen.step()

    rx_shift_amt = int(shifts[0]) & 0xF

    # Reverse XOR (diffusion)
    de_diffused = np.array([int(ciphertext_16[i]) ^ int(keys[i])
                            for i in range(16)], dtype=np.uint8)

    # Reverse permutation: tx_ct[i] = pt[(i-shift)&F]
    # ⟹ plaintext[(i-shift)&F] = de_diffused[i]
    plaintext = np.zeros(16, dtype=np.uint8)
    for i in range(16):
        dst           = (i - rx_shift_amt) & 0xF
        plaintext[dst] = de_diffused[i]

    return plaintext


# ── Self-test ──────────────────────────────────────────────────────────────

if __name__ == "__main__":
    SEED_X    = 16787
    SEED_Y    = 6453
    LFSR_SEED = 0xACE1

    print("=== SW Reference Block — Self Test ===")
    print(f"Seeds: X={SEED_X}, Y={SEED_Y}, LFSR=0x{LFSR_SEED:04X}\n")

    # ── Test 1: sequential plaintext ──────────────────────────────────
    pt1     = np.arange(16, dtype=np.uint8)
    gen_enc = HenonBCM_State(SEED_X, SEED_Y, LFSR_SEED)
    ct1     = encrypt_block_sw(pt1, gen_enc)
    gen_dec = HenonBCM_State(SEED_X, SEED_Y, LFSR_SEED)
    rt1     = decrypt_block_sw(ct1, gen_dec)

    print(f"Block 0 — Plaintext : {[f'{b:02X}' for b in pt1]}")
    print(f"Block 0 — Ciphertext: {[f'{b:02X}' for b in ct1]}")
    print(f"Block 0 — Recovered : {[f'{b:02X}' for b in rt1]}")
    print(f"Block 0 Round-trip  : {'PASS ✓' if np.array_equal(pt1, rt1) else 'FAIL ✗'}\n")

    # ── Test 2: all-zeros plaintext ───────────────────────────────────
    pt2     = np.zeros(16, dtype=np.uint8)
    gen_enc2 = HenonBCM_State(SEED_X, SEED_Y, LFSR_SEED)
    ct2     = encrypt_block_sw(pt2, gen_enc2)
    gen_dec2 = HenonBCM_State(SEED_X, SEED_Y, LFSR_SEED)
    rt2     = decrypt_block_sw(ct2, gen_dec2)
    # For all-zeros, ciphertext == key stream
    print(f"Block 0 All-zeros CT (= key stream): {[f'{b:02X}' for b in ct2]}")
    print(f"Block 0 All-zeros Round-trip        : {'PASS ✓' if np.array_equal(pt2, rt2) else 'FAIL ✗'}\n")

    # ── Test 3: multi-block — gen state carries over ───────────────────
    rng  = np.random.default_rng(42)
    gen3 = HenonBCM_State(SEED_X, SEED_Y, LFSR_SEED)
    gen4 = HenonBCM_State(SEED_X, SEED_Y, LFSR_SEED)
    all_pass = True
    for blk in range(4):
        pt   = rng.integers(0, 256, 16, dtype=np.uint8)
        ct   = encrypt_block_sw(pt, gen3)
        rt   = decrypt_block_sw(ct, gen4)
        ok   = np.array_equal(pt, rt)
        all_pass &= ok
        print(f"Block {blk} multi-block round-trip: {'PASS ✓' if ok else 'FAIL ✗'}")
    print(f"\nOverall: {'ALL PASS ✓' if all_pass else 'FAILURES DETECTED ✗'}")
