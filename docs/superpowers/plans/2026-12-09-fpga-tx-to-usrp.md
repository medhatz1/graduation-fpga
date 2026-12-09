# FPGA TX → USRP (option A) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Send the stage5 FPGA transmitter's IQ through GNU Radio on the ZC702 to a USRP N210, as fast as the board allows.

**Architecture:** `pynq_tx.py` (board, PYNQ) writes `tx_iq.bin` + `packets.csv`; new `ow_tx_headless.py` (board, GNU Radio) loads them, scales, and sends one timed burst per packet. Its numpy part runs anywhere; GNU Radio is imported only for the USRP.

**Tech Stack:** Python 3.6+, numpy, GNU Radio 3.8/3.10 + UHD (board only).

**Spec:** `docs/superpowers/specs/2026-12-09-fpga-tx-to-usrp-design.md`

All code in `openwifi-hw/ip/system_test/stage5/`. Tests: `python test_pynq.py` → `all checks passed`.

## Global Constraints
- 20 Msps, HT short GI, MCS 0–7; `tx_scale` default 0.7; refuse peak > 1.0.
- side_ch capture `IQ_LEN` = 4000 samples; packets must fit with a 100-sample margin.
- No commit until Medhat says "Yes, push".

## Review Focus
- `tx_iq.bin` and `packets.csv` from different runs → clear error, not silent garbage (test: mismatch raises).
- A packet longer than the capture → `pynq_tx.py` stops (test: `max_chunk` + 1 byte needs one more symbol).
- Interval shorter than a burst → bursts never overlap (test: schedule spacing = burst length).
- Scale too high → no send (test: raises).
- Old 1024-byte layout still decodes in `pynq_rx.py` (existing tests keep passing with chunk=1024).

---

### Task 1: `--mcs` and largest chunk in `pynq_tx.py`
**Produces:** `NDBPS_SGI` (MCS0–7: 26,52,78,104,156,208,234,260), `ht_samples(psdu_len, mcs) -> int` (720 + 72·ceil((8·(psdu+4)+22)/ndbps)), `max_chunk(mcs, iq_len=c.IQ_LEN, margin=100) -> int`, `CHUNK = max_chunk(7)` (= 1395), `send(..., mcs=7)` writes `(mcs << 16)` and raises if the capture is full, `main()` takes `--mcs`.
- [ ] Tests: `ht_samples(1052, 7) == 3096` (board: 3095 + trimmed zero); for every MCS `ht_samples(max_chunk(m)+28, m) <= 3900 < ht_samples(max_chunk(m)+29, m)`; `max_chunk(7) == 1395`; old packet tests use `chunk=1024`.
- [ ] Implement, run tests → pass.

### Task 2: `ow_tx_headless.py`
**Produces:** `load_packets(iq_path) -> list[int16 (n,2)]` (reads `packets.csv` beside it, `pynq_tx.GAP` zeros after each, raises `ValueError` on size mismatch); `make_bursts(packets, scale, pad_front, pad_tail) -> list[complex64]` (raises `ValueError` if peak > 1.0); `schedule(bursts, interval_s, fs, repeat) -> (order, starts)`; `timeline(bursts, order, starts, fs) -> complex64`; `run_usrp(...)` (GNU Radio, lazy import, `packet_len` + `tx_time` tags in one source block); CLI with `--out`.
- [ ] Tests: load round-trip + mismatch raises; scale 0.7 on peak 28189 ≈ 0.602 and scale 2.0 raises; schedule spacing = max(interval, burst length); timeline puts burst k at round(starts[k]·fs).
- [ ] Implement, run tests → pass; run `--out` on the real board `tx_iq.bin` (66 packets).
