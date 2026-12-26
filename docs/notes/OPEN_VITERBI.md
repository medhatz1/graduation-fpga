# Open-source Viterbi decoder in `openofdm_rx` — status report (2026-12-26)

Short version for the team: **the open-source (Creonic) Viterbi decoder already decodes packets in simulation.**
`dot11_tb` with `OPEN_VITERBI` gives `fcs_ok = 1` and exactly the same bytes as the AMD `viterbi_v7_0` core.
Nothing in the RTL had to be changed. The AMD evaluation-licence core can be replaced if the team wants, at a cost of
about 1 300 extra LUTs and 4 fewer block RAMs.

## What was wrong

The October failure (L-SIG decoded wrong, `fcs_ok` never high) could **not** be reproduced with the current code
(`openofdm_rx` branch `openofdm-rx-medhat-work`, commit `934d964`). That commit already carries Youssef's "un-swapped"
wiring (byte 0 = `conv_in0` = first coded bit A/g0, byte 1 = `conv_in1` = B/g1). The standalone test below shows the
*swapped* wiring (the version kept in `ofdm_decoder.v.before_youssef_swap`) gives about 50 % bit errors, so the most
likely explanation is that the October result came from the swapped version and the un-swapped one was never re-run.
That is an inference, not a measurement: there is no log of the October run.

The four suspected causes from the brief, checked one by one:

| # | Suspected cause | Result |
|---|---|---|
| 1 | Core drops `s_axis_input_tready`, openwifi ignores it, bits lost | **Not confirmed.** Standalone: tready never low at 1 symbol/clock (0 lost beats over 1 800 beats). Receiver sim: probe in `dot11_tb` counted 0 cycles with `tvalid=1, tready=0` for the whole packet. No FIFO needed. |
| 2 | Soft-bit format | Partly real, but not the cause. See "Known limitation". |
| 3 | Erase-bit order vs data bytes | **Correct as wired.** Rate 3/4 and 5/6 with erasures decode with 0 errors (erase bit *i* belongs to byte *i*, same as the AMD core). |
| 4 | Output latency (~213 clocks) | Harmless. Standalone first-in to first-out = 216 clocks. In the receiver the open core delivers `fcs_ok` 5 IQ samples (25 clocks) after the AMD core because openwifi's flush pushes the bits out. |

A fact from the brief that turned out wrong: the AMD core is configured **Offset_Binary**, not sign-magnitude
(`ip_repo/viterbi/viterbi_v7_0.xci`: `Data_Format = Offset_Binary`, `Soft_Width = 3`, codes `1011011`/`1111001`,
`Puncturing = External`, `Traceback_Length = 84`). openwifi's hard-decision path confirms it: bit 1 → `7`, bit 0 → `0`,
flush value `3` (`deinterleave.v`, `ofdm_decoder.v`).

## Evidence

**1. Standalone testbench** (`ip/openofdm_rx/verilog/open_viterbi/tb/tb_dec_viterbi.v`, run with `tb/run_tb.sh`, xsim 2025.1).
K=7 802.11 encoder (g0 = 133, g1 = 171 octal) → ideal 3-bit offset-binary values → `dec_viterbi` → compare with the
source bits. 606 bits (600 random + 6 tail zeros), then a constant `(3,3)` flush like openwifi.

| Case | Decoded bits in error |
|---|---|
| rate 1/2, tready respected | 0 / 606 |
| rate 1/2, tready ignored (openwifi behaviour) | 0 / 606, 0 beats offered while tready low |
| rate 3/4 with erasures, respected / ignored | 0 / 0 |
| rate 5/6 with erasures, respected / ignored | 0 / 0 |
| rate 1/2 and 5/6 with weak values (3 / 4 instead of 0 / 7) | 0 / 0 |
| bytes swapped (`before_youssef_swap` wiring), rate 1/2 and 5/6 | 295 and 297 / 606 |

**2. Receiver testbench** `dot11_tb` (default capture `ht_mcs7_gi1_aggr0_len14_pre100_post200_openwifi.txt`, 14-byte MPDU),
same build for both cores, only the `OPEN_VITERBI` define and the enabled sources differ:

| | AMD `viterbi_v7_0` | open `dec_viterbi` |
|---|---|---|
| L-SIG (`signal_bits`) | 131467 at IQ sample 656 | 131467 at 661 |
| HT-SIG | 3591 / 127110 at 826 | 3591 / 127110 at 832 |
| `fcs_ok` | 1 at 1072 | 1 at 1077 |
| bytes out (23) | `8b 01 02 07 0e 00 86 f0 01 00 01 02 03 04 05 06 07 08 09 46 d7 6c 45` | identical |

The 23 bytes are: 3 L-SIG bytes, 6 HT-SIG bytes, 10 payload bytes `00..09`, 4 FCS bytes.

**3. 100-byte MCS7 capture** (`iq_11n_mcs7_gi0_100B_openwifi_Fc.txt`, the project's own test packet): `fcs_ok = 1`,
109 bytes identical to the AMD core; details in the "100-byte packet" section at the end.

## What changed in the repo (uncommitted, submodule `ip/openofdm_rx`)

- `verilog/open_viterbi/tb/tb_dec_viterbi.v`, `tb/run_tb.sh`: new standalone testbench and runner.
- `verilog/dot11_tb.v`: an `ifdef OPEN_VITERBI` probe that prints every cycle where the receiver offers a symbol
  while the open core is not ready (none occur). Harmless, can be dropped.
- No change to `ofdm_decoder.v`, the VHDL, the AMD path, the scripts or the stage5 bitstream.

## Resource delta (synthesis out-of-context, Vivado 2025.1, ZC702 part xc7z020clg484-1, decoder alone)

| | LUT total | LUT as logic | LUT as memory | FF | RAMB36 | DSP |
|---|---|---|---|---|---|---|
| AMD `viterbi_v7_0` (IP re-targeted to xc7z020 on a scratch copy) | 2116 | 2098 | 18 | 1722 | 4 | 0 |
| open `dec_viterbi` | 3387 | 2875 | 512 | 1416 | 0 | 0 |
| **delta (open − AMD)** | **+1271 (+2.4 % of the ZC702's 53 200)** | +777 | +494 | −306 | **−4** | 0 |

The open core keeps its traceback memory in distributed RAM (`DISTRIBUTED_RAM := true` in `pkg_param.vhd`), hence
0 BRAM and 512 LUTRAM. With the full ZC702 design at ~73 % LUT / ~79 % BRAM, +2.4 % LUT should fit and the 4 freed
BRAMs help. This is the decoder alone; the full-design numbers were not re-run.

## Known limitation (not fixed, no measured effect)

`dec_viterbi.vhd` (gen_llr block) converts the 3-bit input as if it were sign-magnitude. With openwifi's offset-binary
values this gives LLR `0, +2, +4, +6` for values `0..3` and `-2, -4, -6, -8` for `4..7`. The sign is right for every
value, so hard decisions decode, but inside the "0" half the confidence is inverted: value `0` (strongest 0) counts
almost nothing and value `3` (weakest 0) counts most. In a noisy channel this throws away part of the soft-decision
gain. Both simulations here use clean captures, so the effect was not measured. A one-line candidate fix is to map the
value to `6 − 2·v` (bits `{v[2], ~v[1], ~v[0], 0}`), which is symmetric after the `+1` the branch unit adds; it was not
applied because nothing in the test showed it failing.

## Things to know before building

- `use_open_viterbi.tcl`, `use_xilinx_viterbi.tcl`, `test_open_viterbi.tcl`, `run_rx_demo.tcl` hard-code
  `C:/Users/20103/Desktop/openwifi-hw`. That junction no longer exists on this PC; the checkout is
  `C:\Users\20103\Documents\GRADUATION\openwifi-hw`. The scripts need the junction recreated or the path changed.
- Opening `openofdm_rx.xpr` in Vivado 2025.1 rewrites generated files under `ip_repo/{atan_lut,deinter_lut,rot_lut}`
  (timestamps, CRCs) and the xpr. They were reverted with `git checkout` after this work.
- `launch_simulation` could not spawn its compile step from the automation shell used here; the sims were run with
  `export_simulation` plus the xsim command-line tools. From the Vivado GUI the normal flow should be unaffected.
- The AMD IP in the project is customized for xc7z045 (ZC706 project part); synthesizing it for xc7z020 needed
  `upgrade_ip` on a copy. The Viterbi IP reported a `Hardware_Evaluation` licence on this machine.

## 100-byte packet

Same build, capture `iq_11n_mcs7_gi0_100B_openwifi_Fc.txt` (MCS7, short GI, 100-byte MPDU, the project's own test packet):

| | AMD `viterbi_v7_0` | open `dec_viterbi` |
|---|---|---|
| L-SIG | 3595 at IQ sample 656 | 3595 at 661 |
| HT-SIG | 25607 / 43012 at 826 | 25607 / 43012 at 832 |
| `fcs_ok` | 1 at 1302 | 1 at 1307 |
| bytes out | 109 | 109, **identical byte for byte** |
| receiver symbols offered while core not ready | n/a | 0 |

The payload decodes to the readable text starting "Joy, bright spark of divinity, Daughter of Elysium", so the
whole 5/6-rate punctured stream (erasures included) is handled correctly over a full packet.
