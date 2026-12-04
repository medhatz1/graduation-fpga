# TX bring-up: openofdm_tx → side_ch → axi_dma → GNU Radio

Read-only analysis for the Dec 8 progress review, written 2026-12-05. No HDL, `.bd` or `.tcl` file was changed.
All paths are relative to `Documents\GRADUATION\openwifi-hw` (branch `medhat-work`, commit `50c690b`).
Anything not proven by a file and line is marked **UNVERIFIED**.

## 0. Important correction before you start

- **The TX samples never go over SPI.** In openwifi the samples leave `tx_intf` on a 64-bit parallel bus `dac_data` (`ip/tx_intf/src/tx_intf.v:49`). The comment at `ip/tx_intf/src/dac_intf.v:28` says it goes to `util_ad9361_dac_upack`.
- **The SPI in xpu only controls the AD9361.** It passes the PS SPI0 through (`ip/xpu/src/spi.v:14-20`) and adds fast TX-on commands. It can be turned off with `xpu slv_reg13[0]` (`ip/xpu/src/xpu.v:765`).
- **What "bypass the RF path" really means:** take the samples from before `tx_intf/dac_intf`, and leave `dac_data` and SPI unused. Nothing has to be cut in the SPI path.
- **Most of the work already exists:**
  - The upstream block design already wires `openofdm_tx` → `side_ch` and `side_ch/m00_axis` → `axi_dma_0/S_AXIS_S2MM` (`ip/openwifi_ip_ultra_scale.tcl:278`, `:315`, `:365`).
  - Your own `ip/system_test/stage4/build_stage4.tcl:55` does the same on ZC702.
  - `ip/build_tx_sidech_bd.tcl` builds a TX + side_ch block design on its own.
  - Your fix in `ip/side_ch/src/side_ch_control.v:649-670` makes side_ch work with the bursty TX output.

## 1. TX pipeline (in order)

1. **PS DDR → `axi_dma_0` MM2S → `tx_intf/s00_axis`:** the packet bytes plus the PHY header (`build_stage4.tcl:54`).
2. **`tx_intf` (tx_intf_s_axis + tx_bit_intf):** the AXI-Stream data is written into a 64-bit TX BRAM. Its size is `MEMORY_SIZE 8*8192` bits (`tx_bit_intf.v:1102`, `:1112`).
3. **`tx_intf` → `openofdm_tx`:** `openofdm_tx` reads the BRAM over `bram_addr` / `bram_din`. `phy_tx_start` comes from `tx_intf`.
4. **`openofdm_tx/dot11_tx`:** runs scrambler → convolutional encoder → puncture/interleave → modulation → pilots/DC → IFFT-64 → CP and packet FIFOs, then outputs the preamble from ROMs and the I/Q (`dot11_tx.v:142-191`, `:385-480`, `:680-705`, `:826-828`).
5. **`openofdm_tx` → `tx_intf/tx_iq_intf`:** gain (`bb_gain`), then a 512×32 I/Q FIFO (`tx_iq_intf.v:163-179`). `tx_hold` gives backpressure to `openofdm_tx` (`tx_iq_intf.v:85`).
6. **`tx_intf/dac_intf`:** crosses from 100 MHz to the 40 MHz `dac_clk` and outputs `dac_data` 64-bit to the AD9361 (`dac_intf.v:60-87`).
7. **NEW tap:** the same `openofdm_tx` I/Q also goes to `side_ch` (`openofdm_tx_iq0`). side_ch writes it to a DPRAM and sends a snapshot on `m00_axis` → `axi_dma_0` S2MM → PS DDR → user space → GNU Radio.

## 2. Block and interface table

| Block | Function | Input interface & bit-width | Output interface & bit-width | Clock | Control / AXI-Lite notes | Source file:line |
|---|---|---|---|---|---|---|
| axi_dma_0 (MM2S) | PS DDR → stream | AXI4 MM 64-bit from HP0 | AXI-Stream 64-bit, packet (TLAST) | FCLK_CLK0 100 MHz | SG mode, burst 256 | `build_stage4.tcl:48-54,63-64` |
| tx_intf s00_axis | packet ingest | AXIS `s00_axis_tdata[63:0]`, `tvalid`, `tready`, `tlast` | 64-bit TX BRAM | `s00_axis_aclk` (100 MHz, same net) | tx_intf regs over `s00_axi` 32-bit, 7-bit addr | `tx_intf.v:28,143-149`; `tx_bit_intf.v:1102-1112` |
| tx_intf → openofdm_tx | BRAM read | `bram_addr[9:0]` (from openofdm_tx) | `data_to_acc[63:0]` → `bram_din[63:0]` | 100 MHz | `phy_tx_start` from tx_intf | `tx_intf.v:62,64,68`; `openofdm_tx.v:19,23-24`; `ultra_scale.tcl:313,344,352` |
| openofdm_tx / dot11_tx | 802.11 a/g/n PHY TX | 64-bit BRAM words | `result_i[15:0]`, `result_q[15:0]`, `result_iq_valid`. Handshake: `result_iq_ready = ~result_iq_hold`. Burst output, with gaps while the IFFT runs | `clk` 100 MHz | `slv_reg0[0]` reset, `slv_reg1/2[6:0]` scrambler seeds | `openofdm_tx.v:16-29,93-108`; `dot11_tx.v:826-828` |
| tx_iq_intf | gain + I/Q FIFO | `rf_i/rf_q[15:0]`, `rf_iq_valid` | `wifi_iq_pack[31:0]`; `tx_hold` | 100 MHz | `tx_hold_threshold = slv_reg12[9:0]`, `bb_gain = slv_reg13[9:0]` | `tx_iq_intf.v:23-53,85,95,120`; `tx_intf.v:541-542` |
| dac_intf | CDC 100 → 40 MHz | `data_from_acc[31:0]` | `dac_data[63:0]`, `dac_valid=1` | `acc_clk` 100 MHz → `dac_clk` 40 MHz | `ant_flag = slv_reg16[1]` | `dac_intf.v:25-42,60-87`; `tx_intf.v:293-315` |
| xlconcat_0 | pack I/Q | `In0 = result_i[15:0]`, `In1 = result_q[15:0]` | `dout[31:0]` → `side_ch/openofdm_tx_iq0` | 100 MHz | none | `ultra_scale.tcl:314,316,365`; `build_tx_sidech_bd.tcl:47-62` |
| side_ch (side_ch_control) | IQ capture to DPRAM + snapshot | `openofdm_tx_iq0[31:0]`, `openofdm_tx_iq_valid` | 64-bit words to the m_axis FIFO | `m00_axis_aclk` 100 MHz (same net as openofdm_tx `clk`) | see section 3 | `side_ch.v:46-48,305-385`; `side_ch_control.v:302-310,566-672` |
| side_ch m00_axis | stream to DMA | FIFO 64-bit | AXIS `m00_axis_tdata[63:0]`, `tvalid`, `tready`, `tlast`. Packet: TLAST after `slv_reg2` words | 100 MHz | `slv_reg1[4]` endless mode, `slv_reg2` words per DMA | `side_ch.v:105-109,413-435`; `side_ch_m_axis.v:63-67` |
| axi_dma_0 (S2MM) | stream → PS DDR | AXIS 64-bit | AXI4 MM 64-bit to HP0 | 100 MHz | Linux driver | `ultra_scale.tcl:278`; `build_stage4.tcl:55` |

## 3. Wiring side_ch for TX (step by step)

**Clock and CDC:**
- `openofdm_tx/clk`, `side_ch/m00_axis_aclk`, `side_ch/s00_axi_aclk` and `tx_intf/s00_axi_aclk` are all on one net, `s_axi_lite_aclk_1` (`ultra_scale.tcl:332`). In stage4 that net is FCLK_CLK0 at 100 MHz (`build_stage4.tcl:72`).
- **So no CDC FIFO is needed between openofdm_tx and side_ch.** The only CDC on the TX path is in `dac_intf` (100 → 40 MHz), and it is no longer used for this path.
- If you ever move side_ch to another clock, use `xpm_fifo_async`. side_ch has no CDC of its own: its inputs go straight into logic on `clk` (`side_ch_control.v:302-304`).

**Hardware wiring:** it is already done in `build_stage4.tcl` (it copies the openwifi nets) and in `build_tx_sidech_bd.tcl:60-65`. You do not need to add any wire.

**Registers (side_ch `s00_axi`, 32-bit word index):**

| Reg | Value for TX | Meaning | Source |
|---|---|---|---|
| `slv_reg3` | `0x11` | bit0 = IQ capture on, bit4 = `iq_capture_cfg[0]=1` → word = `{iq1, iq0}` | `side_ch.v:367-368`; `side_ch_control.v:310` |
| `slv_reg5[2:1]` | `1` → write `0x2` | `iq_source_select = 1` = openofdm_tx (`2` = tx_intf after gain) | `side_ch.v:371`; `side_ch_control.v:302-304` |
| `slv_reg8[4:0]` | `22` (`phy_tx_started`), or `30`/`18` | trigger. With 22, also set `slv_reg4[4]=1` so the ACK check does not block it | `side_ch_control.v:610,606,618`; `side_ch.v:369,372` |
| `slv_reg11` | e.g. `100` | pre-trigger samples | `side_ch.v:376` |
| `slv_reg12` | ≤ 4095 | samples per capture | `side_ch.v:377`; `side_ch.v:32-33` |
| `slv_reg1[1:0]` | `1` | m_axis starts when reg2 is written (same as the stage3 testbench) | `side_ch.v:385`; `tb_stage3.v:150` |
| `slv_reg2` | `iq_len_target + 2` (**UNVERIFIED**: header + samples) | words per DMA transfer, then TLAST | `side_ch.v:420` |

- These are the same values that worked in `ip/system_test/stage3/tb_stage3.v:147-150`, except the source. Stage3 used `iq_source_select = 0` (receiver samples).
- **UNVERIFIED:** I found no simulation that captures `iq_source_select = 1` (TX) and saves the result. The comment in your fix (`side_ch_control.v:649-653`) says you tested it with the TX source, but I found no output file for it.

**On the TX side:** keep `tx_intf` in the design so it gives `phy_tx_start`, the BRAM and `tx_hold`.
- In `build_tx_sidech_bd.tcl`, `result_iq_hold` is an external port (`:68`). If you tie it to 0, openofdm_tx runs at full speed with no 20 Msps pacing. The samples stay correct, but their spacing no longer means real time. That does not matter for GNU Radio, because it reads them as 20 Msps anyway.

**Timing to watch:**
- 100 MHz on ZC702 (-1) is the upstream value (`clock_speed.v:1`).
- Synthesis already closed with BRAM at 79% (`docs/notes/STATUS.md`). Making the side_ch buffer bigger costs BRAM.

## 4. Bandwidth check

| Item | Value | Source |
|---|---|---|
| Sample rate | 20 Msps (5 clocks per sample at 100 MHz) | `board_def.v:11`; `clock_speed.v:1`; `side_ch_control.v:363` |
| Bits per sample | 32 (16 I + 16 Q). In side_ch each sample takes one 64-bit word | `side_ch_control.v:310` |
| Needed rate during capture | 20 M × 8 B = **160 MB/s** | calculated |
| axi_dma S2MM / HP0 peak | 64 bit × 100 MHz = **800 MB/s** | `build_stage4.tcl:50-52,64` |
| side_ch buffer | 4096 words (`SIDE_CH_LESS_BRAM`), so ≤ 4095 samples ≈ 205 µs per capture | `fpga_scale.v:1`; `side_ch.v:32-33` |
| Capture rule | starts only if the FIFO has room for `iq_len_target+1` words | `side_ch_control.v:638` |
| PS → PC | Ethernet 1 GbE ≈ 110 MB/s (**UNVERIFIED** for ZC702 + side_ch user-space tool) | — |

- **Result:** the DMA is fast enough. The real limit is the **snapshot size**, not the DMA.
- A short packet fits, like the 100-byte HT MCS7 one: stage3 captured 1700 samples.
- A long packet does not fit. For example, 1500 bytes at 6 Mbps is about 2 ms, which is about 40,000 samples.
- **If it doesn't fit, in this order:**
  1. In the demo, send short packets at a high MCS. This is enough for Tuesday.
  2. Remove `SIDE_CH_LESS_BRAM` to get 8192 words (`side_ch.v:35`). It costs more BRAM, and BRAM is already at 79%.
  3. Use `m_axis_endless_mode` (`slv_reg1[4]`) to stream continuously (**UNVERIFIED** with IQ capture).
  4. Use one 64-bit word for 2 samples instead of one sample + zeros (needs an HDL change).

## 5. GNU Radio boundary format

**Each capture = 1 header word + samples, all 64-bit:**
- Word 0 is the TSF time (64-bit) at the trigger (`side_ch_control.v:642`).
- The other words hold `{iq1[31:0], iq0[31:0]}` (`side_ch_control.v:310`, with `slv_reg3 = 0x11`).
- `iq0`:
  - `xlconcat In0 = result_i` → `iq0[15:0] = I`, and `In1 = result_q` → `iq0[31:16] = Q` (`ultra_scale.tcl:314,316`; `dot11_tx.v:826-827`). This relies on the Xilinx xlconcat rule (In0 = LSB).
- `iq1`:
  - `side_ch_0/openofdm_tx_iq1` is not connected in `ultra_scale.tcl`, so it is probably 0 (**UNVERIFIED**).
- **In DDR (little-endian) each sample is 8 bytes:** `I_lo I_hi Q_lo Q_hi 00 00 00 00`.

**Number format:**
- Signed 16-bit.
- After modulation, BPSK is ±`0x4000` = ±0.5 in Q1.15 (`modulation.v:22-24`).
- The exact scale after the IFFT is **UNVERIFIED**. For now, divide by 32768.

**GNU Radio flow** (for a file or a UDP payload, with the TSF header removed first):
```
File Source / UDP Source (type: short)
 → Keep M in N (M=2, N=4)            # keep I,Q; drop the 2 empty int16
 → IShort To Complex (vlen 1, scale 1/32768)   # same idea as "Interleaved Short to Complex"
 → Throttle 20e6 → QT GUI Time/Frequency Sink
```

- **UNVERIFIED:** the openwifi user-space tool (`side_ch_ctl`, in the openwifi software repo, not in this one) sends the DMA buffer over UDP. Its port and the header it adds were not checked.

## 6. Open questions and UNVERIFIED items (for Tuesday)

1. Has side_ch with `iq_source_select = 1` (TX) been simulated and saved? Stage3 only used RX samples.
2. Is `openofdm_tx_iq1` really 0 in the full design? It decides whether we can pack 2 samples in each word.
3. Is the output after the IFFT really Q1.15, or does it need another scale?
4. Is `slv_reg2` = `iq_len_target + 2` correct for one TLAST per capture?
5. Will we use the openwifi `side_ch_ctl` tool + UDP, or write our own reader on the ARM? Which Linux image runs on the ZC702?
6. Is a snapshot (≤ 4095 samples, ≈ 205 µs) enough for the demo, or does the supervisor want continuous streaming? Continuous streaming needs endless mode or an HDL change.
7. For "TX out + RX in" later: the RX path to GNU Radio would come in through `side_ch/s00_axis` ← `axi_dma_1` MM2S (`build_stage4.tcl:56`). It has not been studied yet.
