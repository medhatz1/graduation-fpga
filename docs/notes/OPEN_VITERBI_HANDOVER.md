# openofdm_rx with the open Viterbi decoder: what to do with this zip

Date 2026-12-26. Built from https://github.com/medhatz1/openwifi-hw.git, branch `medhat-work` (commit `67f04ac`),
submodule `ip/openofdm_rx` on branch `openofdm-rx-medhat-work` (commit `edc3cc7`).
Full report: `docs/notes/OPEN_VITERBI.md` in https://github.com/medhatz1/graduation-fpga.git.

## 0. What is in the zip

| folder / file | what it is |
|---|---|
| `ip_repo_local/openofdm_rx/` | the packaged Vivado IP `openwifi.local:user:openofdm_rx:1.0`, with the Creonic `dec_viterbi` VHDL inside and **no** AMD `viterbi_v7_0`. Drop-in replacement for the folder of the same name in the repo. |
| `openofdm_rx_src/` | the IP sources: `verilog/*.v`, `verilog/open_viterbi/` (decoder + standalone testbench), `use_open_viterbi.tcl`, `use_xilinx_viterbi.tcl`, demo scripts |
| `common_pkg.tcl` | the packaging helper from `ip/system_test/` (its `rx_files` now packages the VHDL instead of the xci) |
| `README.txt` | short version of this file |

Not in the zip (too big): the Vivado sim project `openofdm_rx.xpr`, the other xci IPs of the receiver, the stage build
scripts. Everything is in the git repo above; the zip is for a quick drop-in, the repo for the full build.

## 1. What changed and why

- October: the open decoder "did not decode". Cause found: the packaged IP had the two code bytes **swapped** at the
  decoder input (`{conv_in0, conv_in1}` with the erase bits swapped). The current sources wire it like the AMD core.
- `verilog/open_viterbi/dec_viterbi.vhd`: soft-bit input fixed. The decoder read the 3-bit values as sign-magnitude,
  openwifi (and the AMD core config) use offset-binary, so the confidence of values 0..3 was inverted. One-line mapping
  change, proven under AWGN at rates 1/2 and 5/6 to be never worse and usually much better.
- `verilog/common_params.v`: defines `OPEN_VITERBI` by default. `ofdm_decoder.v` picks `dec_viterbi` under that define.
  Define `USE_XILINX_VITERBI` instead to get the AMD IP back (`use_xilinx_viterbi.tcl` does that in the sim project).
- `ip/system_test/common_pkg.tcl`: `rx_files` drops `ip_repo/viterbi/viterbi_v7_0.xci` and adds
  `verilog/open_viterbi/*.vhd`; `package_rtl` puts the six `pkg_*.vhd` in VHDL library `dec_viterbi`.
- `ip/ip_repo_local/openofdm_rx`: re-packaged from those sources (this is the folder in the zip).

## 2. What is already verified (simulation and synthesis only)

| check | result |
|---|---|
| standalone `dec_viterbi` testbench, rates 1/2, 3/4, 5/6, with/without back-pressure | 0 errors; `tready` never drops |
| `dot11_tb`, 14-byte MCS7 capture | `fcs_ok` = 1, 23 bytes identical to the AMD core |
| `dot11_tb`, 100-byte MCS7 capture | `fcs_ok` = 1, 109 bytes identical to the AMD core |
| full ZC702 stage5 synthesis, normal flow | 42 885 LUT (80.6 %), 55 271 FF, 108.5 BRAM (77.5 %), 134 DSP |
| same with the AMD IP (global synthesis, for the delta) | +1 277 LUT, −306 FF, −4 BRAM, 0 DSP for the open decoder |

**Not verified**: implementation (place and route), timing, bitstream, board. That is what you do next.

## 3. Step by step

### 3.1 Get the files

Option A, the repo (recommended, needed for the stage build scripts):

```
git clone https://github.com/medhatz1/openwifi-hw.git
cd openwifi-hw
git checkout medhat-work
git submodule update --init ip/openofdm_rx
```

Check: `git -C ip/openofdm_rx log -1` shows `edc3cc7`, and `ip/ip_repo_local/openofdm_rx/src/` contains
`dec_viterbi.vhd` and no `viterbi_v7_0` folder.

Option B, zip only: replace your `ip/ip_repo_local/openofdm_rx/` with the one from the zip and your
`ip/system_test/common_pkg.tcl` with the one from the zip. Your `ip/openofdm_rx` submodule must still be updated to
`edc3cc7`, otherwise any script that re-packages the IP (stage1, stage4 when `component.xml` is missing) goes back
to the old sources.

### 3.2 Vivado

Vivado 2025.1. The ZC702 part `xc7z020clg484-1` is covered by the free edition; no AMD Viterbi licence is needed any
more. The packaged IP was built with 2025.1, another version may ask to upgrade the inner IPs.

### 3.3 Build the stage5 bitstream (no board needed)

If you have no `ip/system_test/build/` folder yet (fresh clone):

```
cd ip/system_test
vivado -mode batch -source stage4/build_stage4.tcl
vivado -mode batch -source stage5/build_stage5_board.tcl
```

`build_stage4.tcl` creates the ZC702 system project (PS7 + 2 DMA + the 6 openwifi IPs) from `ip_repo_local`, and
packages an IP only if its `component.xml` is missing, so it uses the open `openofdm_rx` from the zip/repo as is.
`build_stage5_board.tcl` copies it to stage5, ties off the radio ports, adds the 40 MHz PS clock and the DMA RX input,
then runs synthesis, implementation (strategy `Performance_ExplorePostRoutePhysOpt`) and `write_bitstream`.

If you already have `build/stage5/stage5.xpr` from an earlier AMD build:

```
cd ip/system_test
vivado -mode batch -source stage5/build_stage5_board.tcl -tclargs reuse
```

`reuse` opens the existing stage5 project and upgrades the IPs that became locked (the re-packaged `openofdm_rx`).

Expect roughly 1 hour on a normal PC; the exact time on your machine is unknown.

### 3.4 What the script produces

In `ip/system_test/stage5/`:

- `sys_stage5.bit`, `sys_stage5.hwh`, `sys_stage5.xsa`: **overwritten**. Keep a copy of the current AMD ones first
  (`copy sys_stage5.bit sys_stage5_amd.bit` etc.) so you can go back.
- `timing_summary.txt`, `utilization.txt`, `drc.txt`, `clock_interaction.txt`.

### 3.5 Check timing before touching the board

Open `timing_summary.txt`, section "Design Timing Summary". All of WNS, WHS and WPWS must be >= 0 and the failing
endpoint counts 0. The last line of the Vivado log also prints `### WNS: ... WHS: ...`.

Warning: the current AMD build closes timing with only **WNS = 0.026 ns** of margin. The open decoder adds about
1 300 LUT in `openofdm_rx`, so a small negative WNS is possible. If that happens:

1. Look at the failing path in `timing_summary.txt`. If it is inside `dec_viterbi` (names like `inst_acs`,
   `inst_traceback`, `inst_branch_distance`), the decoder needs a pipeline stage or a different implementation strategy.
2. If it is elsewhere (equalizer, DMA), it is the same marginal design as before; try another implementation strategy
   (`set_property strategy ... [get_runs impl_1]`) before changing RTL.
3. Do not load a bitstream that fails timing onto the board and expect valid results.

### 3.6 Board test

Same procedure as the AMD build: `board_up.tcl` with xsdb (JTAG) or the PYNQ scripts (`pynq_rx.py`, `pynq_tx.py`,
`pynq_common.py` load `sys_stage5.bit` from the same folder). Nothing in the register map or the DMA interface changed,
so the existing Python scripts and the GNU Radio / USRP side work unchanged.

What to look at: the same packets that decoded with the AMD build must decode with `fcs_ok` = 1. The open decoder
outputs its bytes 5 IQ samples (25 clocks at 100 MHz) later than the AMD core; that is inside the receiver and does
not change the DMA output format.

### 3.7 Order of work with the encryption changes

Build and board-test the open decoder **first**, with no other change, and keep that bitstream (`sys_stage5_open.bit`).
Then add the encryption work on top. If the combined build fails timing or does not decode, you then know which of
the two caused it. Both add logic to a design that is already at ~80 % LUT and 0.026 ns timing margin, so check
`utilization.txt` and `timing_summary.txt` after each step.

## 4. Going back to the AMD decoder

- Sim project: run `use_xilinx_viterbi.tcl` (defines `USE_XILINX_VITERBI`, re-enables the xci, disables the VHDL).
- Packaged IP: in `ip/system_test/common_pkg.tcl` put `viterbi/viterbi_v7_0.xci` back in the `foreach x {...}` list
  of `rx_files` and remove the `glob ... open_viterbi/*.vhd` line, then `package_rtl openofdm_rx openofdm_rx [rx_files]`
  (or `git checkout 2aa220c -- ip/ip_repo_local/openofdm_rx` for the last AMD-packaged IP).
- Bitstream: the AMD `sys_stage5.bit` you copied aside in 3.4.

## 5. Simulating yourself (optional)

In the repo, open `ip/openofdm_rx/openofdm_rx/openofdm_rx.xpr`, run `source use_open_viterbi.tcl` once (adds the
VHDL files and the define), then run `dot11_tb`. `test_open_viterbi.tcl` does the whole thing in batch:
`vivado -mode batch -source test_open_viterbi.tcl`. Expected: `fcs_ok` = 1 and the probe line
`OPEN_VITERBI: tready low ...` never printed. The standalone decoder testbench is `verilog/open_viterbi/tb/run_tb.sh`
(Git Bash, edit the Vivado path at the top).
