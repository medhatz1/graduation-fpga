# FPGA TX → GNU Radio → USRP (option A, speed first)

## Intent
Prove the real chain on the ZC702: file → openofdm_tx on the PL (stage5 bitstream) → IQ → GNU Radio on the PS → USRP N210 → air, as fast as the board allows. Ahmed's GNU Radio work (`USRP/openwifi_work/gnuradio/ow_tx*`) proved the idea in simulation; this runs it on real hardware.

## Approaches (picked: A)
- **A. Two steps with a file** (picked): `pynq_tx.py` → `tx_iq.bin` + `packets.csv` → `ow_tx_headless.py` → USRP. Least code, each half testable alone.
- B. One live program (GNU Radio drives the FPGA through PYNQ). Later, on top of A.
- C. UART to a laptop. Dropped: about 1 s per packet.

## Decisions
- `ow_tx_headless.py` (new, `openwifi-hw/ip/system_test/stage5/`): reads `tx_iq.bin` + `packets.csv`; one timed burst per packet (`packet_len` + `tx_time` tags, Ahmed's burst-timer idea) in one block; no Qt; GNU Radio 3.8 and 3.10; Python 3.6+.
- Level: `tx_scale` 0.7 (board peak ≈28,000 → ≈0.6). Refuses to send if any sample would pass 1.0.
- Speed: 20 Msps and MCS7 are the maximum. The real limit is the PS (forum reports: Zynq-7020 ARM streams only a few Msps), so bursts are prepared in memory, padding is small (100 + 100 zeros, was 100 + 1000), and the interval is an option (start 2 ms, lower it until `U`/`L` appear). Prints the scheduled data rate.
- Bigger packets: side_ch captures `IQ_LEN` = 4000 samples (FIFO 4096 words, `SIDE_CH_LESS_BRAM`). `pynq_tx.py` gets `--mcs 0..7` and picks the largest chunk that fits 44 OFDM symbols (MCS7: 1395 B instead of 1024 B, +36% per packet), and stops if a capture looks cut.
- `--out file.cfile`: writes the exact timeline (bursts + gaps, complex64) with no USRP and no GNU Radio, so it can be checked anywhere.
- Defaults: USRP 192.168.10.101, 5220 MHz, gain 0.7, sc16, lead 0.2 s, repeat 1.

## Not included
RX side (Fc register 2412 → must be the real carrier, RX overflow), option B, 5 MHz, any FPGA/bitstream change, changes to Ahmed's repo.

## Left to test on the board
GNU Radio/UHD installed on PYNQ; smallest interval without `U`/`L`; sc8 accepted by the N210 for TX; bigger chunk captured whole by side_ch.
