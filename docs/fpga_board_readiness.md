# Stage 4 on the ZC702: board readiness check

Read-only check, 2026-12-05. Target: `ip/system_test/stage4` (Zynq PS + 2 AXI DMA + 6 openwifi IPs) on a ZC702 with no AD9361 card.
Paths are relative to `Documents\GRADUATION\openwifi-hw` (branch `medhat-work`). Nothing was changed.

## Verdict

**Not ready for the board yet.** Synthesis passed, but the design has never gone through implementation, timing or bitstream. Four problems will stop it on the board. The first two are certain.

## Blockers (fix before the board)

### 1. With no 40 MHz clock, TX stops after a few hundred samples
- In stage4, `adc_clk` is an input port at 40 MHz (`build_stage4.tcl:77`), and the same net drives `tx_intf/dac_clk` (`openwifi_ip_ultra_scale.tcl:282`).
- On the ZC702 with no FMCOMMS2, **nothing drives this clock**.
- `tx_intf` only reads the next sample when `dac_phase` toggles on `dac_clk` (`tx_intf/src/dac_intf.v:136-140` → `read_bb_fifo` → `wifi_iq_ready`, `tx_intf.v:314,533`).
- With no clock, the I/Q FIFO never empties. `tx_hold` goes to 1 once the FIFO holds more than `tx_hold_threshold` (`tx_iq_intf.v:85`), and openofdm_tx stops. **side_ch only gets the first samples of the packet.**
- **Fix (task 4 in MASTER_TASKS):** generate 40 MHz inside the FPGA. The simplest way is to turn on `FCLK_CLK1 = 40 MHz` in PS7 and connect it to `adc_clk` in place of the external port. Another way is a Clocking Wizard from FCLK_CLK0. `rst_adc` is already on `adc_clk` (`build_stage4.tcl:83-88`), so it moves with it.

### 2. 140 external pins with no XDC, so no bitstream
- The radio ports were made external (`build_stage4.tcl:79-80`): `adc_data_0[63:0]`, `dac_data_0[63:0]`, `adc_valid_0`, `dac_ready_0`, `dac_valid_0`, `gpio_status_rf_0[7:0]` and `adc_clk`. That gives `Bonded IOB 140 / 200` (`stage4/utilization.txt`).
- No XDC exists for them (`synth_stage4.tcl:1` says "no pin constraints yet"). Vivado stops `write_bitstream` on unconstrained pins (DRC NSTD-1 / UCIO-1).
- **Fix:** with no radio, these ports should not be external at all:
  - `dac_data` / `dac_valid`: leave them unconnected.
  - `dac_ready` → constant 1.
  - `adc_data` → constant 0, and `adc_valid` → constant 0.
  - `gpio_status_rf` → constant 0.

  The RX path can use the internal loopback (`rx_intf slv_reg3[8]`, `rx_intf.v:262-266`), which is how stage3 worked (`tb_stage3.v:113`). Then the PL needs no pins.

### 3. No implementation or timing report has ever been made
- `synth_stage4.tcl` stops after synthesis (`:6-11`). The repo has no `*_routed.dcp`, no `timing_summary` and no `.bit` for stage4. The only routed report is for the Viterbi project in `third_party`.
- **Fix:** run `impl_1` up to `write_bitstream`, then `report_timing_summary`. You need WNS ≥ 0 at 100 MHz.
- **Risk:** LUT 73%, BRAM 79%, DSP 61% on a -1 part. Timing may not close.

### 4. No software exists on the ARM side
- There is no Vitis app, no Linux image, no device tree and no driver in either repo. The only "driver" is the testbench (`tb_stage3.v:110-150`), which does the register writes.
- Upstream openwifi Linux (the `sdr.ko` driver + `ad9361` driver) expects the AD9361 on SPI. **It is not expected to work without the card (UNVERIFIED).**
- **Fix (simplest):**
  1. Export the `.xsa`.
  2. Write a **bare-metal** Vitis app that copies the register writes from `tb_stage3.v:110-157`, with `iq_source_select = 1` for TX as in `docs/tx_sidech_bringup.md`.
  3. Start `axi_dma_0` S2MM, then send the samples over UART or Ethernet to a file that GNU Radio reads.
- Take the addresses from `assign_bd_address` in the design (`build_stage4.tcl:90`), not from upstream openwifi.

## Risks (check them, they may not block)

| # | Risk | Evidence | What to do |
|---|---|---|---|
| 5 | **Viterbi license.** `openofdm_rx` uses the AMD `viterbi_v7_0` IP (`ip_repo_local/openofdm_rx/.../viterbi_v7_0.xci`). With an evaluation license, the bitstream either is not generated or stops working after a while. `lic_diag.txt` and `hostid_info.txt` in the repo root show you ran into this before. | xci in the packaged IP | For a **TX-only** demo, remove `openofdm_rx_0` from stage4. That also frees BRAM and DSP. Or use the open-source decoder in `third_party/viterbi_decoder`. Meeting question 6 is still open. |
| 6 | xpu waits for CSMA / channel idle before sending. With no radio, RSSI is meaningless. | `tb_stage3.v:135-136,143` (LBT_TH max, FORCE_IDLE) | Use the same registers in the bare-metal app. |
| 7 | `build_stage4.tcl:7-8` repackages an IP only if `component.xml` is missing. Today `ip_repo_local` matches the sources (the side_ch fix is in). Any future change to the RTL will not reach the design. | checked by file hash: 0 differences | After any RTL change, delete `ip_repo_local/<ip>` or repackage it. |
| 8 | All scripts use `C:/Users/20103/Desktop/openwifi-hw`. It works through the junction, but not on another PC (for example the university PC). | `common_pkg.tcl:2` | On the university PC, change `IP` in `common_pkg.tcl`, or create the same junction. |
| 9 | Stage4 has **no ILA**, so on the board you will have no view inside the PL. | — | Add an ILA on `openofdm_tx result_iq_valid`, `side_ch m00_axis` and `tx_hold`. It costs BRAM, so use a small depth. |
| 10 | Uncommitted change in the `ip/openofdm_rx` submodule. | `git status`: ` M ip/openofdm_rx` | Commit it, or check what it is, before you build. |

## What is ready

- The full design synthesizes on `xc7z020clg484-1` (`stage4/utilization.txt`).
- The 6 IPs are wired like upstream openwifi (`build_stage4.tcl:28-39`), and `side_ch → axi_dma_0 S2MM` is connected (`:55`).
- The resets for the radio domain are done (`fix_resets.tcl`).
- Stages 1-3 passed in simulation (`docs/notes/STATUS.md`), and the side_ch fix is included in the packaged IP.

## Suggested order for the week

1. **Sunday:** blockers 1 + 2 (FCLK1 40 MHz, internal tie-offs) + remove `openofdm_rx` for TX only. Validate the block design → synthesis → implementation → timing → bitstream.
2. **Sunday or Monday:** simulate side_ch with `iq_source_select = 1` (TX), to prove the fix before the board.
3. **Monday:** export `.xsa`, write the bare-metal app (registers + one TX + read the side_ch DMA), program the board, and save the samples to a file.
4. **Monday evening:** open the file in GNU Radio (see `docs/tx_sidech_bringup.md` section 5) and take a screenshot for Tuesday.
