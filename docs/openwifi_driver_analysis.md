# openwifi Linux driver and mac80211: what our stage 5 system needs

Date: 2026-12-05. Sources:

- openwifi driver, `github.com/open-sdr/openwifi` (master): `driver/sdr.c` (read in full) and the `zc702_fmcs2` device tree.
- Linux `net/mac80211/rx.c` (master).

The fetched pages had no line numbers, so functions are named rather than numbered. The block drivers (`xpu.c`, `tx_intf.c`, `rx_intf.c`, `openofdm_*.c`, `side_ch.c`), `sdr.h` and `hw_def.h` were not read.

Our hardware: `openwifi-hw` branch `medhat-work`, stage 5 (`ip/system_test/stage5`).

## 1. Where things live

| Part | Where | Do we write it? |
|---|---|---|
| openwifi driver (`sdr.c` + one module per FPGA block) | separate repo `open-sdr/openwifi`, folder `driver/` | No, it exists. It needs changes for no-AD9361 (section 5) |
| mac80211 (Linux Wi-Fi stack) | inside the Linux kernel already on the board | No. Nothing to copy out of it |
| `pynq_tx.py`, `pynq_rx.py`, `pynq_common.py`, `decode_rx_dma.py` | `openwifi-hw/ip/system_test/stage5` | Ours. Test tools that drive the FPGA directly, in place of the driver |

## 2. RX path: from the FPGA to mac80211 (`sdr.c`)

1. The FPGA writes each received frame into a **cyclic DMA ring** on channel `rx_dma_s2mm`.
   - `openwifi_init_rx_ring` and `rx_dma_setup` set it up with `device_prep_dma_cyclic`. Both are called from `openwifi_start`.
2. rx_intf raises **`rx_pkt_intr`**, and **`openwifi_rx_interrupt`** runs.
3. The handler walks the ring while the u16 at buffer +10 is non-zero. It reads:
   - tsft (+0, +4)
   - `rssi_half_db` (+8)
   - `len` (+12)
   - `rate_idx` (+14). Bits: 0x10 HT, 0x20 short GI, 0x40/0x80 A-MPDU.
   - the frame from +16.
4. `fcs_ok` = bit 7 of the frame's last byte, at `16+len-1`. rx_intf puts `{fcs_ok, packet number}` there (`byte_to_word_fcs_sn_insert.v:35`).
   - Our simulation: 0x81 for a good frame, 0x01 for a bad one.
5. `content_ok` requires `len >= 14` and `rate_idx` in 8..23. If it's false, the frame is skipped.
6. The handler copies the frame into an skb and fills `rx_status`:
   - signal (dBm, from `rssi_half_db`), freq, band, `mactime`
   - legacy or HT encoding, short GI, A-MPDU flags
   - **`RX_FLAG_FAILED_FCS_CRC` if `!fcs_ok`**
7. **`ieee80211_rx_irqsafe(dev, skb)`** hands the frame to mac80211. This is the only hand-off.
8. The handler clears the +10 flag and advances the ring.

The RX path makes no AD9361 calls.

## 3. mac80211: where a bad-FCS frame is dropped (`net/mac80211/rx.c`)

```
ieee80211_rx_irqsafe   -> queue + tasklet (tasklet handler in main.c, not read)
ieee80211_rx_napi      -> ieee80211_rx_list
ieee80211_rx_list      -> ieee80211_rx_monitor(...)       <- FCS decision here
                       -> __ieee80211_rx_handle_packet    (only frames that survive)
```

- **`should_drop_frame()`** returns true when the frame has `RX_FLAG_FAILED_FCS_CRC` (also PLCP-CRC failed, only-monitor, no-PSDU).
- In **`ieee80211_rx_monitor()`**, such a frame:
  - with no monitor interfaces: freed with `dev_kfree_skb` and never reaches station/AP code.
  - with monitor interfaces on that channel: they get a copy, marked `IEEE80211_RADIOTAP_F_BADFCS`, and it is then not passed further.
- mac80211 never asks for a retransmission because of a bad frame.

**For us:**
- With the openwifi driver, the drop is automatic and nothing needs porting.
- Without the driver (PYNQ path), the equivalent is one check in our script: discard the frame if bit 7 of byte `16+len-1` is 0.

## 4. TX path and retransmission (`sdr.c`)

1. mac80211 calls **`openwifi_tx`**. It:
   - takes the retry limit from `info->control.rates[0].count`
   - takes need-ACK from `IEEE80211_TX_CTL_NO_ACK`
   - takes the rate from mac80211, which registers can override
   - fills the sequence number
   - pads the frame. For A-MPDU it also adds the delimiter and CRC.
2. It checks FPGA room (`TX_INTF_REG_S_AXIS_FIFO_NO_ROOM`, `QUEUE_FIFO_DATA_COUNT`).
3. It writes three tx_intf registers:
   - `TX_CONFIG` (queue, BD index, retry limit, need-ACK, DMA words)
   - `PHY_HDR_CONFIG` (rate, HT, SGI, aggregation, length)
   - `CTS_TOSELF_CONFIG`
4. DMA: `device_prep_slave_sg` on `tx_dma_mm2s`, one entry.
5. **The FPGA does the rest**:
   - the xpu waits for the ACK and retransmits in hardware up to the retry limit.
   - on the receiving side, the xpu sends an ACK only when the FCS is good (`openwifi-hw/ip/xpu/src/tx_control.v:336`).
6. tx_intf raises **`tx_itrpt`**, and **`openwifi_tx_interrupt`** runs. It:
   - reads `TX_INTF_REG_PKT_INFO1..4`: retries used (`nof_retx`), packet count, block-ACK bitmap
   - sets `IEEE80211_TX_STAT_ACK` if ACKed
   - reports through **`ieee80211_tx_status_irqsafe`**.

## 5. What `sdr.c` needs from the hardware vs stage 5

| Driver needs | Upstream (zc702_fmcs2) | Our stage 5 | Gap |
|---|---|---|---|
| FPGA blocks with DT compatibles `sdr,xpu`, `sdr,tx_intf`, `sdr,rx_intf`, `sdr,openofdm_tx`, `sdr,openofdm_rx`, `sdr,side_ch` | 0x83c00000–0x83c50000 | 0x40000000–0x40005000 (different order) | Device tree with our addresses. Driver reads them from DT |
| TX DMA `tx_dma_mm2s` (+ side_ch `tx_dma_s2mm`) | `tx_dma` @0x80400000 | `axi_dma_0` @0x40400000: MM2S → tx_intf, S2MM ← side_ch | Same wiring. DT only |
| RX DMA `rx_dma_s2mm` (+ side_ch `rx_dma_mm2s`) | `rx_dma` @0x80410000 | `axi_dma_1` @0x40410000: S2MM ← rx_intf, MM2S → side_ch | Same wiring. DT only |
| DMA in SG mode (RX cyclic ring, TX slave_sg) | SG on | SG on | None |
| Interrupts on the `sdr` node: index 1 `rx_pkt_intr` (SPI 30), index 3 `tx_itrpt` (SPI 34). DMA interrupts SPI 31/32/35/36 | wired | **none wired** (`IRQ_F2P` empty) | **HW rebuild**: connect `rx_pkt_intr`, `tx_itrpt` and the four DMA interrupts to `IRQ_F2P` in the same order, so they get the same SPI numbers* |
| AD9361 at probe: finds `ad9361-phy` (SPI bus) and `cf-ad9361-dds-core-lpc` | present | **absent** | **Probe returns -ENODEV.** Driver change needed (below) |
| AD9361 in `openwifi_start/stop`, `set_antenna`, `get_antenna`, rfkill, `openwifi_config` → `ad9361_rf_set_channel` | used | absent | Same driver change |

\* On Zynq-7000, `IRQ_F2P[0..7]` are interrupt IDs 61–68, which are device-tree SPI 29–36. Upstream's order is: 29 unused, 30 `rx_pkt_intr`, 31/32 `rx_dma`, 33 ?, 34 `tx_itrpt`, 35/36 `tx_dma`. SPI 33's source has not been checked yet.

**No-AD9361 path already in `sdr.c`:**
- `openwifi_dev_probe` skips the AD9361 lookups only when `hardware_type == RFSOC4X2`. It then uses `ad9361_phy_fake` and `rfsoc4x2_rf_ops`, whose `set_chan` is empty.
- That type is chosen when the DT root has no `model` and has a node named `lmk`.
- The AD9361 stub functions are compiled only with the RFSoC4x2 build macro (Makefile not checked).
- So the smallest route is probably to build with that macro and select the fake-RF path for our board. This is a few lines in probe, or a DT trick. It has not been tried yet.

## 6. What completes the system: ordered list

1. **HW:** wire `rx_pkt_intr`, `tx_itrpt` and the 4 DMA interrupts to `IRQ_F2P` in upstream order, then rebuild stage 5.
2. **Device tree:**
   - `sdr` node: `dmas`, `dma-names` and interrupts as upstream.
   - six block nodes at our addresses.
   - two `xlnx,axi-dma-1.00.a` nodes at 0x40400000 and 0x40410000.
3. **Driver:** build `open-sdr/openwifi/driver` for our kernel, with the fake-RF (RFSoC-style) path for a board without AD9361.
4. **Test:**
   1. `insmod` the block drivers, then `sdr.ko`.
   2. Check probe in dmesg.
   3. Bring up a monitor interface.
   4. Look for frames through the internal loopback (rx_intf reg3 = 0x100), including frames marked bad FCS.
5. **Not covered by the driver:** sending IQ to GNU Radio/USRP. That is still the side channel (`side_ch_ctl` + `iq_capture.py` in `open-sdr/openwifi/user_space/side_ch_ctl_src`, or our `pynq_tx.py`).

## Open questions

- How hard the fake-RF route is: the RFSoC4x2 macro, the Makefile and the stubs (not read).
- Which kernel and Linux image the board runs (PYNQ or openwifi's image). That decides how to build the driver.
- SPI 33 in the upstream DT: which signal it is.
- `MONITOR_FLAG_FCSFAIL`: not found in `rx.c`. Whether monitors filter bad-FCS frames elsewhere is unverified.
