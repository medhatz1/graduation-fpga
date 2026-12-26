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

## What changed in the repo (submodule `ip/openofdm_rx`, branch `openofdm-rx-medhat-work`)

- `verilog/open_viterbi/tb/tb_dec_viterbi.v`, `tb/run_tb.sh`: new standalone testbench and runner.
- `verilog/dot11_tb.v`: an `ifdef OPEN_VITERBI` probe that prints every cycle where the receiver offers a symbol
  while the open core is not ready (none occur). Harmless, can be dropped.
- Second pass (committed on `openofdm-rx-medhat-work`): `verilog/open_viterbi/dec_viterbi.vhd` soft-bit mapping fix,
  `tb/noise_matrix.sh` + noise mode in the testbench, script path fix. No change to `ofdm_decoder.v`, the AMD path
  or the stage5 bitstream.

## Resource delta (synthesis out-of-context, Vivado 2025.1, ZC702 part xc7z020clg484-1, decoder alone)

| | LUT total | LUT as logic | LUT as memory | FF | RAMB36 | DSP |
|---|---|---|---|---|---|---|
| AMD `viterbi_v7_0` (IP re-targeted to xc7z020 on a scratch copy) | 2116 | 2098 | 18 | 1722 | 4 | 0 |
| open `dec_viterbi` | 3387 | 2875 | 512 | 1416 | 0 | 0 |
| **delta (open − AMD)** | **+1271 (+2.4 % of the ZC702's 53 200)** | +777 | +494 | −306 | **−4** | 0 |

The open core keeps its traceback memory in distributed RAM (`DISTRIBUTED_RAM := true` in `pkg_param.vhd`), hence
0 BRAM and 512 LUTRAM. With the full ZC702 design at ~73 % LUT / ~79 % BRAM, +2.4 % LUT should fit and the 4 freed
BRAMs help. This is the decoder alone; the full-design numbers follow.

## Full stage5 design, synthesis utilization (third pass, 2026-12-26)

Both numbers below come from the same flow run twice on scratch copies of `ip/system_test/build/stage5/stage5.xpr`
(ZC702, xc7z020clg484-1, Vivado 2025.1): the block design set to global synthesis (`synth_checkpoint_mode None`),
one `synth_design -top sys_stage4_wrapper`, utilization reported right after synthesis. No placement, no bitstream;
`sys_stage5.bit` was not touched. The open build re-packages `openofdm_rx` without `viterbi_v7_0.xci` and with the
Creonic VHDL, and passes `-verilog_define OPEN_VITERBI` to `synth_design`.

| whole design (synthesis) | LUT | LUT % of 53 200 | FF | BRAM tiles | BRAM % of 140 | DSP |
|---|---|---|---|---|---|---|
| AMD `viterbi_v7_0` | 40 764 | 76.6 % | 54 464 | 112.5 (92 RAMB36 + 41 RAMB18) | 80.4 % | 134 |
| open `dec_viterbi` | 42 041 | 79.0 % | 54 158 | 108.5 (88 RAMB36 + 41 RAMB18) | 77.5 % | 134 |
| **delta** | **+1 277** | **+2.4 %** | −306 | **−4** | −2.9 % | 0 |

| `openofdm_rx_0` only | LUT | LUT as memory | FF | RAMB36 / RAMB18 | DSP |
|---|---|---|---|---|---|
| AMD | 20 433 | 43 | 30 441 | 10 / 10 | 109 |
| open | 21 710 | 542 | 30 135 | 6 / 10 | 109 |

The delta matches the decoder-alone numbers above (+1 271 LUT, −306 FF, −4 BRAM) to within a few LUTs, so the swap
changes nothing else in the design. Synthesis LUT counts are higher than the placed count of the existing AMD
bitstream (36 949, 69.5 %) because `opt_design` has not run yet; the placed count for the open build is unknown
(not implemented). At 79 % LUT after synthesis it should still place; timing after the swap is unknown.

Note: `OPEN_VITERBI` was a global define in this pass; the fourth pass below moves it into the sources.

## Fourth pass: the IP is self-contained (2026-12-26, on Medhat's request)

Before this pass `OPEN_VITERBI` had to come from outside (a project define), which the normal hierarchical stage5
flow never passes into the out-of-context `openofdm_rx` run. Two source changes fix that:

- submodule `verilog/common_params.v` (included by every module, `ofdm_decoder.v` and `dot11_tb.v` among them):
  defines `OPEN_VITERBI` unless `USE_XILINX_VITERBI` is defined. `use_xilinx_viterbi.tcl` / `use_open_viterbi.tcl`
  now set or clear `USE_XILINX_VITERBI`, so the AMD path is still one script away in the sim project.
- openwifi-hw `ip/system_test/common_pkg.tcl`: `rx_files` drops `ip_repo/viterbi/viterbi_v7_0.xci` and adds
  `verilog/open_viterbi/*.vhd`; `package_rtl` puts the six `pkg_*.vhd` in library `dec_viterbi`.

Proof, all with no define outside the sources:

| check | result |
|---|---|
| `dot11_tb`, exported xsim flow, open path, no `-d` at compile or elaboration | `dec_viterbi` elaborated, `fcs_ok` 1 at 1077, bytes identical, 0 lost beats |
| same, `-d USE_XILINX_VITERBI` | `viterbi_v7_0` elaborated, `fcs_ok` 1 at 1072, bytes identical |
| `package_rtl openofdm_rx openofdm_rx [rx_files]` on a scratch repo | 9 VHDL + 6 packages shipped, no `viterbi_v7_0.xci` |
| stage5 copy, normal `launch_runs synth_1` (hierarchical, OOC) | `dec_viterbi` synthesized inside `openofdm_rx` OOC run; `openofdm_rx` 21 758 LUT / 11 BRAM / 109 DSP; whole design 42 885 LUT (80.6 %), 55 271 FF, 108.5 BRAM (77.5 %), 134 DSP |

The hierarchical count is ~800 LUT above the global-synthesis count of the previous section because out-of-context
synthesis cannot optimize across IP boundaries; the AMD design in the same hierarchical flow was not re-synthesized,
so that pairwise number is unknown. Still synthesis only: no placement, no timing, no bitstream.

Done afterwards on Medhat's request: the tracked `ip/ip_repo_local/openofdm_rx` (the packaged IP the stage scripts
consume) was regenerated with `package_rtl openofdm_rx openofdm_rx [rx_files]`: 9 VHDL entities + 6 packages in,
`viterbi_v7_0.xci` out of `component.xml` and deleted from `src/`; the packaged `ofdm_decoder.v` and
`common_params.v` now match the submodule branch. Every future stage build therefore uses the open decoder. The
existing `sys_stage5.bit` is unchanged.

Side finding from that diff: the packaged `ofdm_decoder.v` that was in `ip_repo_local` until now still had the
**swapped** byte wiring (`{conv_in0, conv_in1}` with the erase bits swapped), i.e. the version this report's
first section identifies as the likely cause of the October failure. So any stage build made from the old
`ip_repo_local` with `OPEN_VITERBI` would have used the swapped wiring. Whether the October bitstream was such a
build is still not measured.
The sim project `openofdm_rx.xpr` was not touched either: run `use_open_viterbi.tcl` once to add the
VHDL there, or `use_xilinx_viterbi.tcl` to stay on AMD, otherwise elaboration fails with `dec_viterbi` missing.

## Soft-bit mapping fix (applied 2026-12-26, second pass)

`dec_viterbi.vhd` (gen_llr block) used to convert the 3-bit input as if it were sign-magnitude. With openwifi's
offset-binary values this gave LLR `0, +2, +4, +6` for values `0..3` and `-2, -4, -6, -8` for `4..7`: the sign was
right for every value (so clean captures decoded), but inside the "0" half the confidence was inverted, value `0`
(strongest 0) counting almost nothing. The fix maps value *v* to `6 - 2v` (bits `{v[2], ~v[1], ~v[0], 0}`), which the
branch unit's `+1` turns into the symmetric `+7 .. -7`; an erasure still gives 0.

Proof with the standalone testbench, 4006 bits, Gaussian noise on the ±1 symbols quantised to 7 levels like
`demodulate.v`, σ relative to the symbol amplitude (`tb/noise_matrix.sh`):

| rate | σ = 0.5 | 0.7 | 0.9 | 1.1 | 1.3 |
|---|---|---|---|---|---|
| 1/2, old mapping | 20 | 781 | 1795 | 1953 | 1987 |
| 1/2, **new mapping** | **0** | **2** | **333** | **1268** | **1814** |
| 5/6, old mapping | 989 | 1799 | 1957 | 1955 | 2000 |
| 5/6, **new mapping** | **69** | **1530** | **1904** | 1960 | **1980** |

(bit errors out of 4006; at σ ≥ 1.1 rate 5/6 is at chance level for both, 1955 vs 1960 is noise.) The new mapping is
never worse where either decodes at all, and recovers 1–2 orders of magnitude at the operating points that matter.
Clean regression after the fix: rates 1/2, 3/4, 5/6, weak values, tready ignored — all 0 errors.
`dot11_tb` after the fix: see "Second pass: receiver re-check" below.

## Second pass: receiver re-check after the mapping fix

`dot11_tb` rebuilt with the fixed `dec_viterbi.vhd`, same flow as above:

| capture | `fcs_ok` | bytes vs AMD core | symbols offered while core not ready |
|---|---|---|---|
| `ht_mcs7_gi1_aggr0_len14` | 1 at IQ sample 1077 | 23 bytes, identical | 0 |
| `iq_11n_mcs7_gi0_100B` | 1 at 1307 | 109 bytes, identical | 0 |

## Things to know before building

- `use_open_viterbi.tcl`, `test_open_viterbi.tcl`, `run_rx_demo.tcl` used to hard-code
  `C:/Users/20103/Desktop/openwifi-hw`, a junction that no longer exists. Fixed (second pass): they now resolve from
  the script's own location with `[file dirname [file normalize [info script]]]`. Verified by running
  `test_open_viterbi.tcl` in batch: the project opens, the VHDL is enabled and `OPEN_VITERBI` is set; only
  `launch_simulation` then fails with the environment's "Spawn failed" (see next point), as it does without the change.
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
