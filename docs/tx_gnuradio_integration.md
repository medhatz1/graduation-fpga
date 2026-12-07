# OpenWiFi TX hardware → GNU Radio → USRP on the ZC702 itself

Read-only analysis, 2026-12-05. It builds on `docs/tx_sidech_bringup.md` (TX path, side_ch registers, sample format) and `docs/fpga_board_readiness.md` (stage4 blockers). Read those first. Nothing in HDL, `.bd`, `.tcl` or the SD card was changed.

> **Correction (2026-12-07):** the receiver in our system is openwifi's FPGA receiver (openofdm_rx), not gr-ieee802-11. GNU Radio + USRP only carry IQ samples. The rows below that assume gr-ieee802-11 decodes our frames (legacy-only, its FCS check, step 3 of the plan) no longer apply. The standard is 802.11n MCS7.

What Medhat confirmed: the friends' system is **gr-ieee802-11** (WiFi), and the radio is a **USRP B200/B210**. Their `.grc` file was **not** read, so every value that comes from their flowgraph is **UNVERIFIED** until the file is in the repo.

Repo paths are relative to `openwifi-hw` unless they start with `docs/`.

## 1. TX data flow (short)

```
PS DDR ──axi_dma_0 MM2S, AXIS 64b──▶ tx_intf (BRAM 64b) ──bram_din 64b──▶ openofdm_tx
   ──result_i/q 16b+16b, burst──▶ xlconcat {Q,I} 32b ──▶ side_ch DPRAM (≤4095 samples)
   ──m00_axis 64b, one TLAST per snapshot──▶ axi_dma_0 S2MM ──▶ PS DDR ──▶ Linux ──▶ GNU Radio ──▶ USRP
```
- Everything in the PL runs on one 100 MHz clock (`openwifi_ip_ultra_scale.tcl:332`). Details and file:line are in `tx_sidech_bringup.md` sections 1-2.
- **Missing from the earlier doc:** the TX only keeps running if `dac_clk` (40 MHz) is toggling. Otherwise `tx_hold` stops openofdm_tx (`tx_intf/src/dac_intf.v:136-140`, `tx_iq_intf.v:85`). So **blocker 1 in `fpga_board_readiness.md` must be fixed even though we don't use a DAC.**

## 2. Specs to match

| Spec | OpenWiFi TX value (source) | GNU Radio / USRP value (source) | Match? | What to change, and where |
|---|---|---|---|---|
| PHY standard | 802.11a/g legacy **and** 802.11n HT. Our test vectors are HT MCS7 (`tb_stage3.v:5`) | gr-ieee802-11 = 802.11 **a/g/p** only, no HT ([repo README](https://github.com/bastibl/gr-ieee802-11)) | **No** for HT, yes for legacy | Send **legacy (non-HT)** frames only. The PHY header in the TX DMA buffer selects this. Make new test vectors with a legacy rate (e.g. 6 or 12 Mbps). **UNVERIFIED** which header field / driver setting selects it. |
| Sample rate | 20 Msps (`board_def.v:11`, `clock_speed.v:1`, 5 clocks/sample `side_ch_control.v:363`) | `samp_rate` variable in their flowgraph (**UNVERIFIED**). gr-ieee802-11 supports up to 20 MHz ([Bloessl 2013](https://nsm.inf.tu-dresden.de/bib/bloessl2013gnuradio/bloessl2013gnuradio.pdf)) | Depends | OFDM samples do not "know" their rate. If you play our 20 MHz samples at 10 Msps, you get a valid 10 MHz-wide 802.11 signal. The receiver must use the same `samp_rate`. **No HDL change is needed.** See the feasibility section for why 20 Msps is not possible on the board. |
| Bandwidth | 20 MHz (802.11 20 MHz channel, follows from 20 Msps) | = `samp_rate` of the USRP Sink + WiFi PHY Hier `bandwidth` (**UNVERIFIED**) | Depends | Use the same value on both sides (TX USRP Sink and the friends' RX). |
| Centre frequency | Not set by openofdm_tx (baseband only). xpu `band/channel` regs only matter for the AD9361 (`tb_stage3.v:142` = 2412 MHz) | USRP Sink `center_freq` (`freq` variable in their `.grc`, **UNVERIFIED**) | n/a | Set it only in the USRP Sink. It must match the friends' RX. Pick a channel that is legal for you to use. |
| I/Q bit-width and Q format | signed int16 I, int16 Q. Post-modulation BPSK = ±0x4000 = ±0.5 in Q1.15 (`modulation.v:22-24`). Post-IFFT scale **UNVERIFIED** | USRP Sink input type: `fc32` (complex float) or `sc16` (complex int16) (UHD; [UHD config page](https://uhd.readthedocs.io/en/latest/page_configuration.html)) | Yes with conversion | Feed the USRP Sink with **Complex int16 (sc16)** directly, to save ARM CPU. If you use float, scale by `1/32768`. |
| I/Q order and packing | Each sample is one 64-bit word = `{iq1[31:0]=0?, Q[15:0], I[15:0]}`, little-endian in DDR → int16 stream `I, Q, 0, 0` (`side_ch_control.v:310`, `ultra_scale.tcl:314,316`; iq1 = 0 is **UNVERIFIED**) | sc16 expects interleaved `I, Q` int16 | No | Drop the 2 zero int16 values: GNU Radio **Keep M in N** (item size short, M=2, N=4). Later, in HDL: pack 2 samples per word, which also halves the DMA data. |
| Header in the DMA buffer | First 64-bit word = TSF time (`side_ch_control.v:642`) | not expected | No | Skip the first 8 bytes of each snapshot (in the reader or the source block). |
| Amplitude / back-off | Peak level after the IFFT: **UNVERIFIED**. `bb_gain` in tx_intf is **after** our tap point (`tx_iq_intf.v:95`, tap at `ultra_scale.tcl:314-316`), so it does not help us | fc32: \|x\| ≤ 1.0 before clipping. sc16: full scale ±32767 (UHD) | Check | Measure the peak of one captured snapshot in Python. Scale so the peak is ≈ 0.5 (−6 dB back-off; OFDM has a high PAPR). Then set the USRP Sink `gain` for the output power. |
| Stream vs. bursts | **Snapshots**: ≤ 4095 samples (≈ 205 µs at 20 Msps) per capture, one per trigger (`side_ch.v:32-33`, `side_ch_control.v:638`). One short packet fits; a 1500 B packet does not | USRP Sink: a continuous stream, or bursts with `tx_sob`/`tx_eob` tags or a length tag (`Length tag name` param, **UNVERIFIED** in their `.grc`). A gap in a continuous stream = underflow ("U") | No as is | Treat each snapshot as **one burst**: tag it with its length (Tagged Stream) so UHD sends SOB/EOB. Or, for the first demo, **save one packet to a file and replay it** with File Source `repeat = yes` plus zero padding between packets. |
| Packet content / MAC | Bytes come from the TX DMA buffer (`build_stage4.tcl:54`). The FCS (CRC-32) is added in the PHY (`dot11_tx.v:132`) | gr-ieee802-11 RX checks the FCS and decodes the MAC frame | Yes if the frame is valid | Use a valid 802.11 data frame. The stage3 frame passed our own RX with FCS OK (`tb_stage3.v:148` trigger on FCS OK). |

## 3. Feasibility on the board

**RF device connection:**
- The ZC702 has only a **USB 2.0** port (SMSC USB3320 ULPI PHY, [UG850](https://docs.amd.com/v/u/en-US/ug850-zc702-eval-bd)). The B200 is a USB 3.0 device. It works on USB 2.0, but slower.
- The B200 spec of 61.44 MS/s is for **USB 3.0** ([Ettus KB](https://kb.ettus.com/About_USRP_Bandwidths_and_Sampling_Rates), [B200 spec sheet](https://mm.digikey.com/Volume0/opasdata/d220001/medias/docus/7161/b200_b210_spec_sheet-3236990.pdf)).
- USB 2.0 high speed is 480 Mbit/s raw, and real throughput is lower. **The exact B200 USB 2.0 limit is UNVERIFIED.** Measure it with UHD `benchmark_rate` on the board.

**The numbers:**
- 20 Msps × 4 B (sc16) = **80 MB/s**, which does **not** fit USB 2.0.
- 10 Msps sc16 = 40 MB/s is borderline.
- **5 Msps sc16 = 20 MB/s** is likely to fit.
- `sc8` halves the data, at the cost of noise ([UHD config page](https://uhd.readthedocs.io/en/latest/page_configuration.html)).

**ARM load:**
- The ZC702 has a dual Cortex-A9 (XC7Z020-1, [UG850](https://docs.amd.com/v/u/en-US/ug850-zc702-eval-bd)). Its clock speed is **UNVERIFIED**.
- If GNU Radio only moves int16 samples (Keep M in N → USRP Sink sc16, no float math, no WiFi encoder on the ARM), the load stays low. **UNVERIFIED until measured** with `top` while it runs.
- Running the friends' whole WiFi **TX** chain on the ARM as well would be heavy, and it isn't needed: our FPGA replaces it.

**How the DMA samples reach GNU Radio (best first):**
1. **File bridge (first demo):** a small Linux tool reads one side_ch snapshot from the DMA buffer and writes a `.bin` file. GNU Radio File Source (short) → Skip Head 4 → Keep 2 in 4 → USRP Sink sc16. It is simple, and it doesn't need real time.
2. **openwifi side_ch software:** the openwifi software repo (not in this repo) has a `side_ch` kernel driver plus the `side_ch_ctl` user tool, which sends the snapshots over **UDP**. GNU Radio UDP Source on `127.0.0.1` reads them. **UNVERIFIED:** this needs the openwifi Linux image/kernel, and a device tree that matches the stage4 addresses (`build_stage4.tcl:90`).
3. **Custom GNU Radio source block** (reads `/dev/...` and adds burst tags). Best in the end, but most work.

**Who starts a TX packet:**
- Something must DMA a packet into `tx_intf` and set the registers (`tb_stage3.v:110-157`). The openwifi `sdr.ko` driver normally does this, together with the AD9361 driver.
- **Without the AD9361 it is not expected to load (UNVERIFIED).** The friends' "Linux + driver" on the SD card is unknown. So we need either a small user-space tool (`/dev/mem` + a DMA buffer, e.g. `udmabuf`), or a bare-metal test first.

**Verdict: works with changes.** Not "as is". The changes:
1. Stage4 blockers 1-2 (40 MHz clock from the PS, radio pins tied off) and a bitstream with timing met (`fpga_board_readiness.md`).
2. Send **legacy 802.11a/g** frames, not HT.
3. Run at **≤ 5-10 Msps** over USB 2.0, with the same `samp_rate` and bandwidth in the friends' RX.
4. Convert the format: skip the 8-byte header, drop the 2 zero int16, use sc16. Add burst tags, or replay from a file.
5. Write a Linux tool to start TX and read the side_ch DMA. The existing openwifi driver probably won't work without the AD9361.

A **10/20 MHz real-time stream from the FPGA** over USB 2.0 is **not feasible** with the current side_ch snapshot design and the ZC702's USB 2.0.

## 4. Next steps (each with a check)

| # | Step | Check |
|---|---|---|
| 1 | Put the friends' `.grc` in `docs/gnuradio/` | `samp_rate`, `freq`, bandwidth, USRP Sink type and tags are read and the UNVERIFIED cells in table 2 are filled |
| 2 | Make a legacy-rate test vector (e.g. 6 Mbps, ~100 B) and run it through openofdm_tx + side_ch in simulation (`iq_source_select=1`) | Snapshot ≤ 4095 samples. The samples equal openofdm_tx `result_i/q` in the same order, with no repeats |
| 3 | Laptop only: play that simulated `.bin` with File Source → Keep 2 in 4 → USRP Sink sc16 at 10 Msps; the friends' RX (gr-ieee802-11, 10 MHz) on another USRP or the same one | The friends' RX prints the frame with FCS OK. **This proves our samples are compatible before any board work.** |
| 4 | Stage4 fixes + bitstream (`fpga_board_readiness.md`) | `report_timing_summary` WNS ≥ 0, `.bit` + `.xsa` exist |
| 5 | Boot the SD-card Linux with the new bitstream; check the IPs answer | Read a known register (e.g. the `openofdm_tx` / `side_ch` version regs) with `devmem` at the stage4 addresses |
| 6 | User-space tool: set the registers (copy `tb_stage3.v:110-157`, TX source), DMA one packet into tx_intf, read the side_ch snapshot into a `.bin` | The `.bin` matches the step-2 simulation file sample for sample |
| 7 | On the board: install UHD and run `benchmark_rate --tx_rate 10e6` (then 5e6) with the B200 on USB 2.0 | No underflows at the chosen rate |
| 8 | On the board: GNU Radio replays the `.bin` (as in step 3) to the B200 | The friends' RX (laptop) decodes it. **The laptop is no longer in the TX path.** |
| 9 | Later: live snapshots via UDP/custom block with burst tags, then the RX direction (`side_ch/s00_axis` ← `axi_dma_1`, `build_stage4.tcl:56`) | Several packets in a row with no underflow |
