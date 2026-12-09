# دليل مذاكرة مشروع التخرج (جزء الـWi-Fi على الـFPGA)

آخر تحديث: 2026-12-08 · المصادر: `docs/notes/*`، `docs/*.md`، git log للريبوين، و`openwifi-hw` branch `medhat-work` (`ip/system_test/stage1..5`، `ip/rx_iq_dma_in`)

علامات: **[مؤكد]** = موجود في كود أو ملف أو log · **[تخمين]** = مش متحقق منه · **غير معروف** = مش موجود في أي مصدر

---

## (a) الفكرة والهدف بكلام بسيط

**المشروع الكبير (الـproposal):** "Hybrid AI-Chaotic Image Encryption on FPGA for IoT". صورة طبية بتتضغط بـAI Autoencoder (75%)، وبعدين تتشفر بـchaotic map، وتتبعت على قناة فيها noise، وفي الناحية التانية تتفك وتتعاد بناءها

السلسلة (من `PROJECT_RULES.md`):

```
صورة → IB module → استخراج features → تقسيم لبلوكات → تشفير → إرسال Wi-Fi → استقبال → إعادة بناء الصورة
```

**الجزء بتاعك:** حلقة "إرسال Wi-Fi / استقبال". يعني تاخد bytes (ملف أو صورة)، وتحوّلها لإشارة Wi-Fi حقيقية (802.11n)، وتستقبلها وترجّع نفس الـbytes. ده بيحصل على **FPGA** باستخدام بلوكات مشروع **openwifi** المفتوح المصدر

**المشكلة الأساسية:** openwifi مصمم يشتغل مع كارت راديو **AD9361** (FMCOMMS2) متركب على البوردة. **الكارت ده مش متاح**. اللي متاح:
- بوردة **ZC702** (شريحة Zynq XC7Z020: معالج ARM + FPGA)
- **USRP N210** + GNU Radio على كمبيوتر

**الحل اللي اتعمل:** الـFPGA يفضل هو الـWi-Fi PHY (التعديل والفك)، والـUSRP بيبقى "سلك" بس بينقل IQ samples خام:
- **TX:** الـFPGA يعمل الإشارة → نحفظها في ملف IQ → GNU Radio يبعته للـUSRP → هوا
- **RX:** هوا → USRP → GNU Radio يحفظ ملف IQ → نديه للـFPGA → الـFPGA يفك الباكت

قرارات [مؤكد، STATUS 2026-12-07]: الـstandard هو **802.11n (HT) MCS7**، 20 MHz، 20 Msps. الـreceiver هو **openofdm_rx على الـFPGA**، مش gr-ieee802-11. والـTX والـRX بيشتغلوا كل واحد لوحده، مش مع بعض

---

## (b) معمارية السيستم

### البلوكات (6 IPs من openwifi + 2 DMA + بلوك جديد)

| البلوك | بيعمل إيه |
|---|---|
| `openofdm_tx` | الـPHY transmitter: bytes → scrambler → encoder → interleave → modulation → IFFT → I/Q samples |
| `tx_intf` | بياخد الباكت من الـDMA، يديه لـopenofdm_tx، وبعدين gain + FIFO + يطلّع الـsamples بمعدل 20 Msps على ناحية الـDAC (40 MHz) |
| `rx_intf` | بياخد الـsamples من ناحية الـADC، يديها لـopenofdm_rx، وبعدين يحط الـbytes المفكوكة في DMA للـARM. فيه **loopback** داخلي من tx_intf (reg3 bit 8) |
| `openofdm_rx` | الـPHY receiver: كشف الـpreamble → sync → FFT → equalizer → demod → Viterbi → bytes + فحص الـFCS |
| `xpu` | الـMAC السريع: CSMA/LBT (هل القناة فاضية؟)، ACK، retransmission، RSSI |
| `side_ch` | "قناة جانبية": بيمسك snapshot من الـIQ (لحد 4095 sample) ويبعته للـARM بالـDMA |
| `axi_dma_0` | MM2S: DDR → tx_intf (الباكت). S2MM: side_ch → DDR (الـTX samples) |
| `axi_dma_1` | MM2S: DDR → **rx_iq_dma_in** (الـRX samples). S2MM: rx_intf → DDR (الباكتات المفكوكة) |
| **`rx_iq_dma_in`** (بتاعنا) | FIFO بيحوّل الـsamples من الـDMA (100 MHz) لـport الـADC بتاع rx_intf (40 MHz)، وبيطلع أصفار لما يفضى |

### مسار الـTX

```
  ARM (PYNQ, pynq_tx.py)                      FPGA (PL)
  ─────────────────────        ┌──────────────────────────────────────────────────────┐
  ملف → باكتات (1024 B)        │                                                      │
  DDR ──axi_dma_0 MM2S───────▶ │ tx_intf ──▶ openofdm_tx ──I/Q──▶ tx_intf (gain,FIFO)  │
                               │                                    │ 20 Msps          │
                               │                                    ▼ (source 2)       │
  DDR ◀──axi_dma_0 S2MM─────── │                                 side_ch (snapshot)   │
  tx_iq.bin (int16 I,Q)        └──────────────────────────────────────────────────────┘
      │
      ▼  (كمبيوتر)  GNU Radio File Source → USRP Sink → هوا
```

### مسار الـRX

```
  هوا → USRP Source → GNU Radio File Sink → ملف int16 I,Q (20 Msps)
      │
      ▼  ARM (pynq_rx.py)            FPGA (PL)
  DDR ──axi_dma_1 MM2S──▶ rx_iq_dma_in ──adc_data──▶ rx_intf ──▶ openofdm_rx
                          (FIFO, 100→40 MHz)                         │ bytes + fcs_ok
  DDR ◀──axi_dma_1 S2MM──────────────────────────── rx_intf ◀────────┘
  decode_rx_dma → باكتات → إعادة بناء الملف (rx_file.png)
```

والـ**loopback** (للاختبار بس): `tx_intf → rx_intf` جوه الـFPGA على طول، من غير USRP (rx_intf reg3 = 0x100). في السكريبتات الجديدة هو **مقفول** (reg3 = 0)

### الـAddress map [مؤكد، `pynq_common.py`]

| البلوك | العنوان |
|---|---|
| openofdm_tx | 0x40000000 |
| tx_intf | 0x40001000 |
| rx_intf | 0x40002000 |
| openofdm_rx | 0x40003000 |
| xpu | 0x40004000 (مثلاً RSSI في reg57 = 0x400040E4) |
| side_ch | 0x40005000 |
| axi_dma_0 | 0x40400000 |
| axi_dma_1 | 0x40410000 |

ملاحظة: openwifi الأصلي على zc702_fmcs2 بيستخدم 0x83c00000… فلو جه الـdriver لازم device tree بعناويننا

### الـClocks [مؤكد، `timing_summary.txt` و`build_stage5_board.tcl`]

| Clock | التردد | مين بيستخدمه |
|---|---|---|
| FCLK_CLK0 (`clk_fpga_0`) | 100 MHz | كل الـbaseband والـAXI والـDMA. 20 Msps = sample كل 5 clocks |
| FCLK_CLK1 (`clk_fpga_1`) | 40 MHz | ناحية الـADC/DAC (كان المفروض يجي من الـAD9361). rx_intf بياخد sample من كل اتنين → 20 Msps |

الـclocks دي طالعة من الـARM (PS)، فلازم `ps7_init` أو PYNQ `Overlay` يشغّلها. الـbitstream لوحده مش كفاية [مؤكد، `board_up.tcl`]

### شكل الـsample

- في الـFPGA والـDMA: **كلمة 64-bit لكل sample**: `[15:0] = I`، `[31:16] = Q`، `[63:32] = antenna 1 = 0`
- في الملفات (`tx_iq.bin` وملف GNU Radio): **int16 I, int16 Q** ورا بعض (interleaved)، 20 Msps، يعني 4 bytes لكل sample
- side_ch بيحط أول كلمة **TSF header** (وقت)، والسكريبت بيشيلها
- الـsamples signed 16-bit. على البوردة الـTX peak كان |I| 24868 و|Q| 28189 (تقريبًا ±28k من 32767)

---

## (c) اللي اتبنى مرحلة مرحلة

| المرحلة | فيها إيه | النتيجة |
|---|---|---|
| **قبل المراحل** | simulation لكل IP من الست لوحده [STATUS، من عرض أكتوبر] | نجح. "7 أخطاء اتلقت واتصلحت": تفاصيلهم **غير معروفة** في الريبو |
| **Stage 1** | `openofdm_tx → rate_adapter → openofdm_rx` في simulation. `rate_adapter.v` بيعمل pacing لـ20 Msps | باكت 100 byte MCS7 اتفك بـ`fcs_ok=1`. بعدين اتضاف `tb_rx_only.v` (receiver لوحده من ملف IQ) واختبار bad-FCS |
| **Stage 2** | + `tx_intf` + `rx_intf` بالـloopback. الـtestbench بيلعب دور الـdriver والـxpu | الباكت عدّى السلسلة كلها |
| **Stage 3** | الست IPs كلهم (+ xpu + side_ch) بالـloopback. الـtestbench بيعمل register init زي الـdriver | الـRX DMA وside_ch IQ اتطلعوا |
| **Stage 4** | Zynq PS + 2 AXI DMA + الست IPs على ZC702، **synthesis بس** | LUT 73%، BRAM 79%. بس مش جاهز للبوردة (4 blockers، شوف d) |
| **Stage 5** | stage 4 جاهز للبوردة: FCLK_CLK1 40 MHz، ports الراديو بقت constants، XDC للـCDC، توصيل الـDMA بالـDDR، بلوك `rx_iq_dma_in`، bitstream + xsa + hwh | **أول bitstream شغال على البوردة**. WNS +0.026 ns |
| **Stage 5 sim** (`tb_stage5_txsidech.v`) | `+SRC=1/2` (TX → side_ch)، `+VEC` (أي باكت)، `+BADFCS`، `+RXIN` (RX من ملف عبر rx_iq_dma_in) | source 2: 1009/1009 samples مطابقة. باكت 1052 byte: 3097/3097. RXIN: نفس الـbytes بالظبط زي الـloopback، FCS سليم |
| **سكريبتات البوردة (PYNQ)** | `pynq_common.py` (address map، SG DMA، register init)، `pynq_tx.py`، `pynq_rx.py`، `decode_rx_dma.py`، `test_pynq.py` (فحص على الـPC) | اتشغّل السكريبت **القديم** بالـloopback ونجح (e). الجديدين **لسه متجربوش** |

### إزاي الـPYNQ scripts بتشتغل (ملخص)

- `open_board`: يحمّل `sys_stage5.bit` (Overlay بيشغّل الـclocks من الـhwh)، يعمل reset للـDMA، ويكتب الـregisters بنفس ترتيب الـdriver (`init_hw`)
- `pynq_tx.py`: الملف يتقطع chunks كل واحد **1024 byte** + MAC header 24 + seq 2 + total 2. لكل باكت: يكتب PHY header في tx_intf reg17 (MCS7، HT، short GI، الطول)، يبعت بالـDMA، يستنى side_ch يتملي، يقرا الـsnapshot، يشيل الـheader والأصفار، ويكتب في `tx_iq.bin` مع 400 sample صفر بين الباكتات
- `pynq_rx.py`: يقرا ملف IQ، يقسمه segments (كل واحد ≤ 2^18 sample، والقطع عند sample صفر عشان مايقسمش باكت)، يبعته بـaxi_dma_1 MM2S، ويجمع الفريمات من S2MM (256 slot × 4096 byte)، يفكها بـ`decode`، ويعيد بناء الملف من الفريمات اللي FCS بتاعها سليم بس
- `decode_rx_dma.py`: بيقرا الـRX buffer بنفس طريقة الـdriver (`sdr.c`): +0 TSF، +8 rssi، +12 len، +14 rate_idx، +16 الفريم. `fcs_ok` = bit 7 في آخر byte (0x81 سليم، 0x01 غلط)

---

## (d) المشاكل → السبب → الحل

| # | المشكلة | السبب | الحل | المصدر |
|---|---|---|---|---|
| 1 | الـTX يقف بعد كام مية sample | مفيش AD9361 فمفيش clock 40 MHz على `dac_clk`، والـFIFO مايفضاش فـ`tx_hold` يوقف openofdm_tx | FCLK_CLK1 = 40 MHz من الـPS | `fpga_board_readiness.md`، `build_stage5_board.tcl` |
| 2 | مفيش bitstream | 140 port للراديو طالعين pins من غير XDC (DRC NSTD-1/UCIO-1) | الـports بقت constants جوه الـdesign → Bonded IOB = 0 | نفس الملفات، `utilization.txt` |
| 3 | 5 من 6 DMA masters مالهمش طريق للـDDR | الـautomation في stage 4 عمل interconnect لكل master وواحد بس وصل لـS_AXI_HP0 | الست كلهم على `axi_mem_intercon` (NUM_SI 6) + `assign_bd_address` | commit `daee551` |
| 4 | side_ch بيتخطى sample ويكرر اللي بعده | الـTX output متقطع (bursty) والـlogic القديم بيقدّم العنوان على `iq_strobe` بس | يقرا كل ما `iq_raddr != iq_waddr` ويستخدم الـoutput بعدها بـcycle | `side_ch_control.v:649-670` |
| 5 | مانقدرش ندخّل RX samples عن طريق side_ch | الـinput بتاعه (`side_ch_s_axis`) متعلّق عليه comment في openwifi الأصلي، ومعندوش خرج لـrx_intf | بلوك جديد `rx_iq_dma_in` على port الـADC | STATUS، `rx_iq_dma_in.v` |
| 6 | Timing فشل: WNS −0.096 ns (equalizer في openofdm_rx) بعد إضافة البلوك | الـdesign مليان (LUT ~70%، slices 95.7%)، والـplacement اتغير | strategy `Performance_ExplorePostRoutePhysOpt` → WNS +0.026 ns | `build_stage5_board.tcl`، commit `07828ce` |
| 7 | IP "locked" | IPs اتعملها repackage في stage قديمة | `upgrade_ip` في وضع `reuse` | `build_stage5_board.tcl` |
| 8 | OOC runs زي `auto_pc` بتفشل ("couldn't read file ..._auto_pc_1.tcl") | runs فاضلة من launch قديم ومتكملتش | `reset_run` لأي run مش 100% أو out of date | `build_stage5_board.tcl` |
| 9 | الـmodule reference مش لاقي البلوك | `rx_iq_dma_in.v` مش متضاف للمشروع | `add_files` قبل `create_bd_cell -type module` | `build_stage5_board.tcl` |
| 10 | المشروع يقول "out of date" | Vivado GUI كان مفتوح أثناء الـbatch build | اقفل الـGUI قبل الـbatch | من تقرير الجلسة السابقة، مش متسجل في الريبو |
| 11 | `decode_rx_dma.py` وقع على ملف البوردة | `.bin` ملف binary مش نص UTF-8 | لو الـsuffix `.bin` يتقرا bytes ويتقسم فريمات (`split_frames`) | `decode_rx_dma.py` |
| 12 | القناة تبان مشغولة على طول | مفيش radio فالـRSSI مش حقيقي (211 في المحاكاة) والـLBT يمنع الإرسال | xpu reg8 (LBT_TH) = 1023 بدل 174 | STATUS، `pynq_common.py` |
| 13 | الـbitstream اتحمّل والـPL مابيردش | الـPL clocks جاية من الـPS | `ps7_init` (xsdb) أو PYNQ Overlay | `board_up.tcl` |
| 14 | الـDMA مابيقبلش أكتر من ~16 KB في descriptor | length field 14 bit | Scatter-gather: descriptors بطول 16376 في ring | `pynq_common.py` (`SgDma`) |
| 15 | باكت كبير مش بيدخل في side_ch | الـbuffer 4096 كلمة (≤ 4095 sample ≈ 205 µs) | chunk 1024 byte (~3100 sample). الحد ~1450 byte لـMCS7 | `pynq_tx.py`، STATUS |
| 16 | تحليل قديم افترض USB 2.0 وB200 وgr-ieee802-11 | معلومات أولية غلط | اتصحح: الـUSRP هو N210 (Gigabit Ethernet)، والـreceiver هو openofdm_rx | تصحيح في `tx_gnuradio_integration.md` |

---

## (e) الحالة الحالية ونتايج الاختبار

### Build (stage 5، 2026-12-07) [مؤكد]

| المقياس | القيمة |
|---|---|
| WNS (setup) | **+0.026 ns** (عدّى بالعافية) |
| WHS (hold) | +0.015 ns |
| Slice LUTs | 36,978 / 53,200 = 69.5% |
| Flip-flops | 44.5% |
| Block RAM | 112.5 / 140 = 80.4% |
| DSP | 134 / 220 = 60.9% |
| Slices | 95.7% (ده سبب صعوبة الـtiming غالبًا [تخمين]) |
| Pins (Bonded IOB) | 0 |

### Simulation [مؤكد]
- باكت 100 byte و1052 byte MCS7: الـreceiver فكهم، FCS سليم
- Bad-FCS: الباكت بيوصل الـRX DMA برضه، بس flag byte = 0x01 بدل 0x81
- RXIN (من غير loopback، عبر `rx_iq_dma_in`): الـbytes مطابقة 100% للـloopback، الفرق الوحيد كلمة الـTSF

### البوردة (2026-12-08)
- **بالسكريبت القديم وloopback شغال:** صورة PNG بحجم 67,476 byte → 66 باكت → **FCS سليم 66/66** → الصورة رجعت كاملة. TX peak ≈ ±28k
- `pynq_tx.py` و`pynq_rx.py` (الـloopback مقفول): **متجربوش على البوردة**، ومش متعملهم commit (في openwifi-hw كمان فيه تعديلات تانية مش committed)
- الـUSRP: N210 اتقاس 6.25 Msps sc8 من غير underflow بس. المطلوب 20 Msps sc16 = 80 MB/s

### Link زميلك أحمد (معلومة من الجلسة الأم، مش في الريبو)
GNU Radio gr-ieee802-11، 802.11a/g BPSK 1/2، 10 Msps، 5180 MHz، 2×N210، SNR 13–17.8 dB، فقد ~22%. الـFPGA بتاعهم بيعمل تشفير (HenonBCM) مش Wi-Fi

---

## (f) أسئلة مفتوحة والخطوات الجاية

### أسئلة مفتوحة
1. **N210 هيوصل 20 Msps؟** الخطوة: `ethtool` (1000Mb/s)، تكبير wmem/rmem، `benchmark_rate` على 20e6. وعلى أنهي host اتقاس الـ6.25: **غير معروف**
2. **الـSNR كفاية لـMCS7؟** MCS7 = 64-QAM 5/6، ومحتاج SNR أعلى بكتير من BPSK 1/2 [تخمين: غالبًا 25 dB أو أكتر، مش متقاس]. زميلك عنده 13–17.8 dB بـBPSK
3. **الـUSRP gain والـLBT threshold:** فريق GNU Radio زوّد الـgain، والقيمة **غير معروفة**. الـRSSI على البوردة هيقرا كام: **غير معروف**
4. **مستوى الـsamples الداخلة للـRX:** rx_intf reg11 = 0 (من غير shift). ملف USRP ممكن يحتاج scaling لمستوى قريب من ±28k [تخمين]
5. **الفريق هيستخدم أنهي PHY:** software (gr-ieee802-11) ولا الـFPGA بتاعنا؟ لم يتقرر
6. **التشفير والـWi-Fi على نفس الـZC702؟** غير معروف (والـBRAM 80% والـslices 96%، فالمساحة ضيقة)
7. **Viterbi license:** openofdm_rx بيستخدم AMD `viterbi_v7_0`. الرخصة evaluation ولا لأ وده مقبول ولا لأ: سؤال اجتماع 6 لسه مفتوح
8. **الباكت ذات الـFCS الغلط** بعد الـreceiver: مع الـdriver mac80211 بيرميها. في السكريبت بنرميها. اللي بيحصل في rx_intf/DMA على البوردة متختبرش
9. عن المشروع الكبير: الـIB module، حالة التشفير، اللي اتعمل بعد 27 أكتوبر: **غير معروف**

### الخطوات الجاية (بالترتيب المقترح)
1. جرّب `pynq_tx.py` ثم `pynq_rx.py` على البوردة بـ`tx_iq.bin` (loopback مقفول) → لازم الصورة ترجع زي ما هي
2. اعمل commit للسكريبتات
3. `benchmark_rate` للـN210 على 20 Msps
4. أول تجربة هوا: `tx_iq.bin` → GNU Radio → N210 → N210 → ملف → `pynq_rx.py`. ابدأ بكابل وattenuators [STATUS خيار B]
5. ظبط الـamplitude والـgain، وقيس الـSNR، ولو MCS7 مانفعش جرّب MCS أقل [تخمين: محتاج vectors/PHY header تانية]
6. بعدين: الـdriver (توصيل interrupts لـIRQ_F2P، device tree، مسار fake-RF في `sdr.c`). التفاصيل في `docs/openwifi_driver_analysis.md`

---

## (g) Glossary

| المصطلح | المعنى |
|---|---|
| **IQ** | كل sample من الإشارة عبارة عن رقمين: I (in-phase) وQ (quadrature). مع بعض بيوصفوا الـamplitude والـphase |
| **OFDM** | الإشارة بتتقسم على subcarriers كتير (64 في Wi-Fi 20 MHz) كل واحد بيشيل جزء من البيانات. بتتعمل بـIFFT في الـTX وFFT في الـRX |
| **PHY / MAC** | PHY = الطبقة اللي بتحوّل bits لإشارة (openofdm_tx/rx). MAC = مين يبعت إمتى، ACK، retries (xpu + الـdriver + mac80211) |
| **802.11n / HT** | Wi-Fi 4. HT = High Throughput. بيدعم MCS 0–7 لـstream واحد |
| **MCS** | Modulation and Coding Scheme. MCS7 = 64-QAM بـcode rate 5/6، أسرع rate لـstream واحد (65 Mbps، 72.2 مع short GI). محتاج SNR عالي |
| **Short GI** | Guard interval أقصر (400 ns بدل 800) → سرعة أعلى شوية |
| **PSDU / MPDU** | الباكت اللي بيدخل الـPHY. MPDU = MAC header + data + FCS |
| **FCS** | Frame Check Sequence: CRC-32 في آخر الفريم. لو اتطابق يبقى الفريم سليم (`fcs_ok=1`) |
| **DMA** | Direct Memory Access: نقل بيانات بين الـDDR والـFPGA من غير ما المعالج ينقل كل byte. **MM2S** = memory → stream، **S2MM** = stream → memory |
| **Scatter-Gather (SG)** | الـDMA بيقرا قايمة descriptors (عنوان + طول) بدل transfer واحد |
| **AXI / AXI-Lite / AXI-Stream** | بروتوكولات Xilinx. AXI-Lite للـregisters، AXI-Stream لتيار بيانات (tdata/tvalid/tready/tlast) |
| **PS / PL** | PS = الـARM في الـZynq. PL = الـFPGA fabric |
| **FCLK_CLK0/1** | clocks طالعة من الـPS للـPL (عندنا 100 و40 MHz) |
| **Msps** | Mega samples per second. 20 Msps = 20 مليون sample في الثانية |
| **sc16 / sc8** | صيغة الـsamples في UHD: complex int16 (4 bytes/sample) أو int8 (2 bytes، noise أكتر). 20 Msps sc16 = 80 MB/s |
| **side_ch** | Side channel بتاع openwifi: بيصوّر IQ أو معلومات من جوه الـFPGA ويبعتها للـARM. إحنا بنستخدمه نطلّع الـTX samples |
| **Loopback** | الـTX يدخل على الـRX جوه الـFPGA على طول (rx_intf reg3 bit 8) من غير راديو. للاختبار |
| **CDC** | Clock Domain Crossing: نقل إشارة بين clock والتاني. عندنا 100 ↔ 40 MHz (async FIFO، `set_max_delay` في الـXDC) |
| **Async FIFO** | FIFO الكتابة فيه على clock والقراية على clock تاني (`xpm_fifo_async`) |
| **WNS / WHS** | Worst Negative Slack (setup) / Worst Hold Slack. موجب = الـtiming عدّى. سالب = فيه path أبطأ من الـclock |
| **Strategy (Vivado)** | مجموعة إعدادات للـimplementation. `Performance_ExplorePostRoutePhysOpt` بتجرب أكتر وتعمل physical optimization بعد الـrouting |
| **Bitstream / XSA / HWH** | `.bit` = اللي بيتحمّل على الـFPGA. `.xsa` = وصف الـhardware لـVitis. `.hwh` = وصف الـblock design اللي PYNQ محتاجه |
| **PYNQ** | Python على Linux على الـZynq: `Overlay` للـbitstream، `MMIO` للـregisters، `allocate` لـbuffers الـDMA |
| **LBT / CSMA** | Listen Before Talk: الـxpu مابيبعتش لو الـRSSI أعلى من threshold (القناة مشغولة) |
| **RSSI** | قوة الإشارة المستقبلة. في xpu بوحدة نص dB |
| **TSF** | Timing Synchronization Function: عدّاد وقت 64-bit بتاع Wi-Fi |
| **AD9361** | شريحة الراديو (RF transceiver) اللي openwifi مصمم عليها. مش موجودة عندنا |
| **USRP N210** | راديو SDR من Ettus، بيتوصل بالكمبيوتر بـGigabit Ethernet |
| **Device tree** | ملف بيقول لـLinux فيه hardware إيه وفين (عناوين، interrupts). محتاجينه للـdriver |

---

## (h) اختبر نفسك (15 سؤال)

1. **ليه الـUSRP عندنا "سلك" بس ومش بيفك الإشارة؟**
   لأن الـreceiver هو openofdm_rx على الـFPGA. GNU Radio + USRP بينقلوا IQ samples خام في الاتجاهين

2. **إيه الكارت اللي openwifi محتاجه ومش عندنا، وإيه أول أثر لغيابه؟**
   AD9361 (FMCOMMS2). أول أثر: مفيش clock 40 MHz على `dac_clk`، فـ`tx_hold` كان هيوقف الـTX

3. **الـ40 MHz جاي منين في stage 5؟**
   من الـPS: FCLK_CLK1 = 40 MHz

4. **20 Msps على clock 100 MHz معناها كام clock لكل sample؟ وعلى 40 MHz؟**
   5 clocks. وعلى 40 MHz كل sample بيتمسك 2 cycle (rx_intf بياخد واحدة من كل اتنين)

5. **شكل الـsample في كلمة الـDMA؟**
   64-bit: [15:0] I، [31:16] Q، [63:32] = 0 (antenna 1)

6. **`rx_iq_dma_in` بيعمل إيه لما الـFIFO يفضى، وليه؟**
   بيطلع أصفار، عشان الـreceiver يشوف تيار ثابت 20 Msps زي ADC حقيقي (سكوت بين الباكتات)

7. **ليه ماستخدمناش side_ch لإدخال الـRX samples؟**
   الـinput بتاعه متعلّق عليه comment في openwifi الأصلي ومعندوش خرج لـrx_intf

8. **الـtiming فشل بكام، وإزاي اتصلح؟**
   WNS −0.096 ns في equalizer بتاع openofdm_rx. اتصلح بـstrategy `Performance_ExplorePostRoutePhysOpt` → +0.026 ns

9. **ليه LBT threshold = 1023 مش 174؟**
   مفيش راديو، فالـRSSI مش حقيقي (طلع 211 في المحاكاة) والقناة كانت هتبان مشغولة على طول. 1023 = أقصى قيمة فمايمنعش الإرسال

10. **إزاي تعرف إن الفريم سليم من الـRX DMA buffer؟**
    bit 7 في الـbyte اللي عند `16 + len − 1`: 0x81 سليم، 0x01 غلط

11. **ليه الملف بيتقطع 1024 byte لكل باكت؟**
    side_ch بيمسك ≤ 4095 sample. 1024 byte ≈ 3100 sample بـMCS7 فبيدخل. الحد ~1450 byte

12. **إيه نتيجة أول اختبار على البوردة، وإيه اللي ماتجربش؟**
    PNG 67,476 byte في 66 باكت، FCS 66/66، والصورة رجعت كاملة، بس بالـloopback والسكريبت القديم. `pynq_tx.py`/`pynq_rx.py` بالـloopback مقفول لسه متجربوش

13. **ليه 20 Msps مشكلة للـN210؟**
    sc16 = 4 bytes × 20M = 80 MB/s، قريب من حد Gigabit Ethernet (~110–125 MB/s). المقاس لحد دلوقتي 6.25 Msps sc8 بس

14. **إيه اللي الـopenwifi driver محتاجه ومش موجود؟**
    interrupts متوصلة على IRQ_F2P، device tree بعناويننا (0x4000xxxx)، ومسار fake-RF لأن الـprobe بيدور على AD9361 ويرجع -ENODEV

15. **ليه BPSK 1/2 بتاع أحمد بيشتغل على SNR 13–17 dB وMCS7 ممكن مايشتغلش؟**
    64-QAM 5/6 النقط فيها قريبة من بعض فمحتاج SNR أعلى بكتير. الرقم المطلوب بالظبط مش متقاس عندنا [تخمين: 25 dB أو أكتر]

---

## (i) Why 5 MHz, and why it still does not give real-time ACK / CSMA (English)

Added 2026-12-09. Labels: **[measured]** = from a test, **[standard]** = from the IEEE 802.11 standard, **[not measured]** = an estimate.

### i.1 The team's requirement

In Medhat's words (2026-12-09):
- The ARM (PS) must give IQ samples to the USRP as a **continuous stream**, at the same speed the USRP plays them.
- Today the PS can't keep up, so the USRP **underflows**: it runs out of samples and leaves gaps in the signal.
- That's not acceptable, because **ACK, CSMA/CCA and back-to-back streaming** must work in real time.
- A teammate proposed going from **20 MHz to 5 MHz**.

### i.2 What a sample rate is

- The **sample rate** is how many IQ samples per second the USRP plays (TX) or records (RX).
- Each sample is I (int16) + Q (int16) = **4 bytes** (sc16).

| Channel width | Sample rate | Data the PS must send per second |
|---|---|---|
| 20 MHz | 20 Msps | 20,000,000 × 4 B = **80 MB/s** |
| 5 MHz | 5 Msps | 5,000,000 × 4 B = **20 MB/s** |

- The N210 test reached only **6.25 Msps in sc8, with no underflow** [measured, STATUS]. sc8 = 2 bytes/sample, so that's 12.5 MB/s.
- How many MB/s the ZC702 PS can push over Ethernet: **not measured** (plan: iperf3).

Picture: a **water pipe** from the PS to the USRP. The USRP drinks a fixed amount every second. If the pipe brings less, the USRP's glass runs dry. That's an underflow: a gap of silence in the middle of the signal.

### i.3 Two different problems: throughput and latency

| | **Throughput** | **Latency** |
|---|---|---|
| Question | How **much** data per second can the pipe carry? | How **fast** can we **react** to something? |
| Unit | MB per second | microseconds (µs) |
| Picture | how **wide** a highway is | how **long** the trip takes for one car |
| Needed for | continuous streaming, back-to-back frames | ACK, CSMA/CCA |
| Does 5 MHz help? | ✅ yes, 4× less data | ❌ only 4× more time, and that's far from enough (i.5) |

A wider highway lets more cars pass per hour, but each car still needs the same time to drive from Cairo to Alexandria. Going to 5 MHz makes the **traffic** 4× smaller. It doesn't make the **road** shorter.

### i.4 Why the FPGA doesn't change at 5 MHz

- openofdm_tx and openofdm_rx work on a **list of samples**. They don't know the clock on the wall.
- A 5 MHz-wide 802.11 signal sampled at 5 Msps has **exactly the same sample values** as the 20 MHz signal at 20 Msps. It's just played **4× slower** in the air.
- So only the **USRP rate** changes, and it must change on **both** TX and RX. The FPGA design, `tx_iq.bin` and `pynq_rx.py` stay the same.

```
same numbers:  s0 s1 s2 s3 ...
20 Msps air:   |s0|s1|s2|s3|        each sample lasts 50 ns   → 20 MHz wide
 5 Msps air:   |s0  |s1  |s2  |s3  | each sample lasts 200 ns → 5 MHz wide
```

Side effects:

| Effect | Value |
|---|---|
| Data rate ÷ 4 | MCS7 short GI: 72.2 Mb/s → about **18 Mb/s** [standard ÷ 4] |
| Noise | about **6 dB less** noise power, because it's 4× narrower (10·log10 4) [theory, not measured] |
| Frequency error tolerance | 4× smaller: subcarrier spacing goes from 312.5 kHz to 78 kHz, so a USRP frequency offset hurts 4× more [theory, not measured] |
| Standard Wi-Fi? | **No.** A normal Wi-Fi device can't receive it. Only our FPGA receiver can (via the USRP file). |

### i.5 ACK and CCA: the timing rules

**ACK (acknowledgement):** after a frame ends, the receiver must **start** sending a short "I got it" frame after exactly one **SIFS** (Short Interframe Space):

| Channel width | SIFS [standard] | Slot time [standard] |
|---|---|---|
| 20 MHz | **16 µs** (10 µs in the 2.4 GHz band, as in `xpu.v:334`) | 9 µs |
| 5 MHz | **64 µs** | 21 µs |

**CCA (Clear Channel Assessment, part of CSMA):** the radio must decide "busy or free?" **within one slot**, which is tens of µs. The backoff then counts slots.

**Our path** to react to a frame (for example to send an ACK):

```
air → USRP → Ethernet → PC (GNU Radio) → Ethernet → PS (Linux, Python) → DMA → FPGA decodes
    → FPGA makes ACK → DMA → PS → Ethernet → PC → Ethernet → USRP → air
```

- Every arrow adds delay: network packets, buffers, Linux, Python, files.
- Estimate: **milliseconds** (1 ms = 1,000 µs) [not measured].

| | Time allowed | Our path (estimate) | Too slow by |
|---|---|---|---|
| 20 MHz | 16 µs | ~1–10 ms | ~100× or more |
| 5 MHz | 64 µs | ~1–10 ms | still ~25× or more |

**5 MHz gives 4× more time. We need about 100× more.** So 5 MHz doesn't fix ACK or CCA.

Picture: a goalkeeper must react within 0.2 s, but the video of the ball reaches him by post. Slowing the game down 4× doesn't help when the post takes days.

### i.6 Why the original openwifi is real-time

```
original openwifi:   antenna ⇄ AD9361 ⇄ (wires, ns) ⇄ FPGA: openofdm_rx/tx + xpu
                                                      ACK, CCA, backoff all in hardware (xpu)
```
- The **AD9361** radio is wired **directly** to the FPGA pins, so samples arrive within nanoseconds.
- **xpu** does ACK, CCA and backoff in hardware, with no Linux and no network in the loop.
- `xpu/src/tx_control.v:336`: it sends an ACK only when the FCS is good.
- So the reaction loop stays inside the FPGA, in microseconds.

### i.7 Options

| Option | What | ACK / CSMA real time? | Cost / unknowns |
|---|---|---|---|
| **A** | AD9361 card (FMCOMMS2/3/4) on the ZC702 **FMC** connector, which is openwifi's official ZC702 setup | ✅ yes | needs the card. **Whether the lab has one: unknown.** Stage 5 tied off the radio ports, so the build must go back to the upstream radio wiring. |
| **B** | keep USRP + GNU Radio, **no ACK, no real CSMA**, just stream broadcast frames | ❌ no | **works today** (loopback board test passed). 5 MHz may help the streaming (throughput). |
| **C** | do ACK/CSMA in GNU Radio on the PC | ❌ no | same latency problem: the PC and Ethernet are still in the loop |

### i.8 Check yourself

1. **Going from 20 to 5 MHz: how much data per second does the PS have to send?**
   80 MB/s → 20 MB/s (5 M × 4 bytes).
2. **Throughput or latency: which one does 5 MHz fix?**
   Throughput only. The reaction time (latency) of the USRP path stays in milliseconds.
3. **Do you need to change the FPGA to go to 5 MHz?**
   No. The samples are the same. Only the USRP rate changes, on both TX and RX.
4. **How long can the receiver wait before starting an ACK at 20 MHz? At 5 MHz?**
   16 µs and 64 µs (SIFS).
5. **Why is the original openwifi fast enough for ACK?**
   The AD9361 is wired directly to the FPGA, and xpu does ACK/CCA in hardware. No PC, Ethernet or Linux in the loop.
6. **What is the only option that gives real-time ACK and CSMA?**
   Option A: an AD9361 card on the ZC702.
7. **One downside of 5 MHz besides speed?**
   Any one of: 4× less tolerance for frequency error, or not standard Wi-Fi anymore.

---

## (j) What we did on Dec 8–9 (English, beginner level)

Labels: **[measured]** = we ran it and saw the number. **[not measured]** = an estimate or a plan. **unknown** = nobody knows yet.

### j.0 Words you need first

| Word | Meaning |
|---|---|
| **PS** | Processing System: the ARM CPU on the Zynq chip. It runs Linux/PYNQ and Python. |
| **PL** | Programmable Logic: the FPGA part. Our Wi-Fi blocks live here. |
| **PYNQ** | A Linux image for Zynq boards that lets Python load a bitstream and read/write FPGA registers. |
| **DMA** | Direct Memory Access: a hardware "truck" that moves data between DDR memory and the FPGA without the CPU copying each byte. |
| **IQ sample** | One point of the radio signal: two numbers, I and Q. Ours are int16 (16-bit signed integers, −32768…32767), so 4 bytes per sample. |
| **Msps** | Mega samples per second. 20 Msps = 20 million IQ samples each second. |
| **FCS** | Frame Check Sequence: the 4-byte CRC (checksum) at the end of every Wi-Fi frame. "FCS good" = the frame arrived with no bit errors. |
| **USRP** | A radio box from Ettus. It only turns IQ numbers into a real radio wave (TX) and back (RX). It knows nothing about Wi-Fi. |
| **UHD** | The driver library that talks to the USRP. |
| **GNU Radio** | Software where you connect blocks (file source → USRP sink, etc.) to process IQ samples. |
| **SNR** | Signal-to-Noise Ratio in dB: how much stronger the signal is than the noise. Higher = cleaner. |
| **BPSK / QAM** | How bits are put on each subcarrier. BPSK = 1 bit, 16-QAM = 4 bits, 64-QAM = 6 bits. More bits = faster but needs more SNR. |
| **MCS7** | 802.11n "Modulation and Coding Scheme 7" = 64-QAM, code rate 5/6. The fastest single-stream mode. |
| **Underflow / overflow** | TX underflow: the USRP wanted samples and the PC/board had none (gap of silence). RX overflow: the USRP produced samples faster than the PC/board could take them (samples lost). |

### j.1 Dec 8: the board test passed [measured]

What we did: loaded the stage-5 bitstream on the ZC702 and ran the **old loopback script** (TX and RX in one script, the FPGA TX output fed straight back into the FPGA RX inside the board).

```
PNG image (67,476 bytes)
   │ cut into 66 packets
   ▼
FPGA TX (openofdm_tx) ──► IQ samples ──► loopback (inside FPGA) ──► FPGA RX (openofdm_rx)
   │                         │                                         │
   │                    saved as tx_iq.bin                       saved as rx_dma.bin
   ▼                                                                   ▼
                                                    66/66 FCS good → image rebuilt, identical
```

Where the packet numbers come from:
- Each packet carries **1024 bytes** of the image + **24 bytes** MAC header + **4 bytes** FCS = **1052 bytes**.
- 67,476 ÷ 1024 = 65.9 → **66 packets**: 65 full packets (1052 bytes) + 1 last packet with 916 image bytes (916 + 28 = **944 bytes**).

The two output files (they are **binary**, not text):

| File | What is inside | Numbers |
|---|---|---|
| `tx_iq.bin` | the IQ samples the FPGA TX produced: int16 I, int16 Q, I, Q, … at 20 Msps | 230,455 samples (= 921,820 bytes ≈ 11.5 ms of air time). Peak \|I\| = 24,868, peak \|Q\| = 28,189 |
| `rx_dma.bin` | the frames openofdm_rx decoded: each one = 16-byte header (time stamp, RSSI, length, rate) + the frame bytes | 66 frames, all FCS good |

**The "utf-8 problem":** someone opened these `.bin` files in a text editor / with Python text mode. Text mode expects letters (UTF-8); random binary bytes are not valid letters, so it shows an error. **Nothing was broken.** Binary files must be read as bytes (`open(f, 'rb')`, NumPy `fromfile`).

🎵 Analogy: `tx_iq.bin` is a sound recording. Opening it in Notepad is like trying to "read" an MP3 as a letter.

### j.2 The scripts were split into TX and RX [written, not yet run on the board, not committed]

Why: in the real system **TX and RX are never in the same board at the same time**. One board sends, another (later) receives, with the USRP air link in between. So the loopback script was split:

| Script | Does | Output |
|---|---|---|
| `pynq_common.py` | shared part: address map, register init, DMA helper, open the board | — |
| `pynq_tx.py` | image → packets → **FPGA TX only** → IQ samples; puts **400 zero samples (20 µs of silence) between packets** | `tx_iq.bin` + `packets.csv` (where each packet starts and ends in the file) |
| `pynq_rx.py` | reads an IQ file → DMA → **rx_iq_dma_in** → **openofdm_rx**, loopback **off** | `rx_dma.bin` + the rebuilt image |

All are in `openwifi-hw/ip/system_test/stage5/`.

### j.3 Compared with Ahmed's all-software link

| | Ahmed's link | Ours |
|---|---|---|
| Who makes the Wi-Fi signal (PHY) | software on the PC (gr-ieee802-11, GNU Radio) | the **FPGA** (openwifi) |
| Standard / mode | 802.11a/g, BPSK rate 1/2 (slowest, most robust) | 802.11n **MCS7** (64-QAM 5/6, fastest) |
| Sample rate | 10 Msps | 20 Msps |
| Carrier | 5180 MHz | set in the USRP only |
| Result | SNR 13–17.8 dB, ~22.7 % packet loss [measured by them] | loopback 66/66 [measured], **air: not tested yet** |
| Their FPGA does | encryption (HenonBCM) | the Wi-Fi PHY |

Same image file on both sides.

**Main risk:** MCS7 needs a much cleaner signal than BPSK. Their own simulation says even 16-QAM 3/4 needs **≥ 21 dB**. 64-QAM 5/6 needs more than that (exact number for our setup: **unknown**). Their air link only reached 13–17.8 dB. So over the air, MCS7 may lose many packets unless the SNR improves or we use a slower MCS. **[not measured]**

🗣️ Analogy: BPSK is shouting one word slowly; 64-QAM is whispering a fast sentence. In a noisy room, the shout gets through.

### j.4 The 5 MHz discussion

Fully explained in **section (i)** above. One line: 5 MHz lowers the data rate the ARM must feed (throughput: 80 → 20 MB/s), but **does not** make ACK/CSMA real-time (latency: the PC/ARM path is milliseconds, SIFS is 16 or 64 µs). Real-time needs a radio wired to the FPGA (AD9361 card; lab has one: unknown).

### j.5 Repos made public

- `github.com/medhatz1/graduation-fpga`: notes, docs, older RTL.
- `github.com/medhatz1/openwifi-hw/tree/medhat-work`: our fork of openwifi-hw. **Our work is on branch `medhat-work`.** The original ("origin"/upstream) is `open-sdr/openwifi-hw`.

### j.6 Friend's repo: wifi-graduation-project

`github.com/ahmeddghazyy/wifi-graduation-project`

**Folder `USRP/openwifi_work/gnuradio`** (GNU Radio scripts made for openwifi IQ):

| Script | Does |
|---|---|
| `ow_tx` | reads openwifi IQ files → sends them with the USRP. Settings: 20 Msps, 5220 MHz, tx_scale 2.0, gain 0.7, USRP address 192.168.10.101 |
| `ow_rx` | USRP → finds and cuts each packet → writes text files with header `0 0 0 0 0 0 0 5220 1`, scaled to RMS 3500, ready for openofdm_rx **simulation** |

Status: tested **only in simulation** (132/132 packets, MD5 match = files identical). **Not on air yet.**

**The burst-timer trick (important):** `ow_tx` does not stream one endless signal. It sends **one short burst per packet**, with two GNU Radio "tags" on the first sample:
- `packet_len` = how many samples are in this burst
- `tx_time` = the exact time the USRP should start sending it

The USRP waits until `tx_time`, sends the burst, then goes quiet. Between bursts it **expects nothing**, so it **cannot underflow**.

**Folder `FPGA/wifi_examples/zc702`:** GNU Radio installed **on the ZC702's ARM itself** (PYNQ), USRP plugged into the **board's own Ethernet** (board port 192.168.10.1). So no PC is needed in the middle.

He also has a separate small FPGA TX overlay (`fpga_tx/ow_tx_core.v`, no DMA). Not the same as ours.

### j.7 Mismatches between our files and his scripts

**1. Level (loudness) → clipping**

The USRP wants each value between −1.0 and +1.0. GNU Radio converts: value = sample ÷ 32768 × tx_scale.

| | peak sample | × tx_scale | result |
|---|---|---|---|
| what his script assumes | ~10,300 | × 2.0 | ≈ 0.63 ✅ |
| our FPGA output | ~28,000 (28,189) | × 2.0 | **≈ 1.72 ❌** |
| our FPGA output | ~28,000 | × **0.7** | ≈ 0.60 ✅ |

Anything above 1.0 is **clipped** (cut flat), which distorts the OFDM signal and adds errors. Our samples are ~2.7× bigger than his (because tx_intf bb_gain 250 gives ×1.95, see section b), so tx_scale must be **~0.7**, not 2.0.

🔊 Analogy: turning up a speaker past its limit: it doesn't get louder, it gets distorted.

**2. File format**

| Ours | His |
|---|---|
| one binary `tx_iq.bin` (all packets) + `packets.csv` (where each starts) | one **text** file per packet |

So his `ow_tx` cannot read our file directly.

**3. No screen on the board**

The ZC702 runs headless (no monitor). GNU Radio scripts made with GUI blocks (**Qt** = the window/plot library) crash or hang without a screen. We need a **headless** version (no GUI blocks).

**4. GNU Radio version**

PYNQ's GNU Radio may be **3.8**, his scripts are written for **3.10**. Some names changed between them. Installed version on our board: **unknown** (check command in j.10).

**5. Later, for RX:**
- `pynq_common.py` writes **xpu reg4 = 2412 MHz**. openofdm_rx reads that as `Fc_in_MHz` (carrier frequency) and uses it for **SFO correction** (Sampling Frequency Offset: the small speed difference between the TX and RX sample clocks; the receiver computes it from the measured carrier offset and the carrier frequency). Over the air, it must equal the **real** carrier (**5220**), otherwise the correction is wrong (about 2.2× off). How many packets that would cost: **not measured**.
- RX at 20 Msps **continuous** may **overflow**: our N210 test only reached 6.25 Msps sc8 without loss [measured].

### j.8 The burst idea: 20 Msps may work without 5 MHz [not tested]

Underflow happens when the USRP needs 20 Msps **all the time**. With bursts, the USRP needs 20 Msps only **during** a packet:

```
time →    |█|...........|█|...........|█|..........
          155 µs burst   2 ms gap (USRP idle, no underflow)
```

- One packet ≈ 3,097 samples ÷ 20 Msps ≈ **155 µs** of air time.
- One packet every **2 ms** → average ≈ 3,097 ÷ 0.002 s ≈ **1.5 Msps** (~6 MB/s) [calculated, not measured].
- The ARM prepares the next burst during the 2 ms gap. It only needs the **average** rate, not 20 Msps.
- Whole image: 66 packets × 2 ms ≈ **0.13 s**.

🥤 Analogy: **fill the glass slowly, drink it fast.** The tap (ARM) is slow, but you only drink when the glass is full.

So 20 Msps might work **without** going to 5 MHz. Not tested yet.

### j.9 How to connect FPGA → GNU Radio → USRP, all on the board

| Option | How | Good | Bad |
|---|---|---|---|
| **A: two steps with a file** ✅ chosen first | `pynq_tx.py` → `tx_iq.bin` → headless GNU Radio script → USRP | least code; each half can be tested alone | not live: make the file first, then send it |
| **B: one live program** | GNU Radio drives the FPGA through PYNQ, packet by packet | automatic, live | more code; whether PYNQ and GNU Radio work in one Python process: **unknown** |
| **C: UART** (like friend's `board_run.py`) ❌ dropped | PC sends each packet over the serial cable | — | ~1 s per packet (UART is very slow) |

**Proposed design for A** (waiting for Medhat's approval, **nothing written yet**): a new script `ow_tx_headless.py` in `openwifi-hw/ip/system_test/stage5/`:
1. reads `tx_iq.bin` + `packets.csv`
2. scales with **tx_scale 0.7**, and **refuses to send if any value > 1.0** (protects against clipping)
3. sends **one timed burst per packet** (friend's burst-timer idea)
4. defaults: 192.168.10.101, 5220 MHz, 20 Msps, gain 0.7, 2 ms between packets
5. `--out tx.cfile`: writes to a file instead of the USRP, to test without a radio
6. works on GNU Radio 3.8 and 3.10, Python 3.6+

### j.10 Next steps

1. Medhat approves design A.
2. Write `ow_tx_headless.py`.
3. Check the board: `python3 -c "from gnuradio import gr, uhd; print(gr.version())"` and the PYNQ version.
4. Test on the board with `--out` (no radio), then on air.
5. Later, RX side: set Fc = 5220 in xpu reg4, check overflow at 20 Msps.
6. Then option B (live).
7. Decide the PHY mode: MCS7 vs a slower MCS, based on the measured SNR.
8. Commit the pending work (scripts, notes).

### j.11 Check yourself

1. **The PNG is 67,476 bytes. Why 66 packets and why is the last one 944 bytes?**
   1024 image bytes per packet → 65 full + 916 left over. 916 + 24 (MAC header) + 4 (FCS) = 944.
2. **What is inside `tx_iq.bin` and what is inside `rx_dma.bin`?**
   `tx_iq.bin` = IQ samples (int16 I, Q) from the FPGA TX. `rx_dma.bin` = decoded frames from openofdm_rx, each with a 16-byte header.
3. **What was the "utf-8 problem"?**
   Opening a binary file as text. Nothing was wrong with the data.
4. **Why were the scripts split into TX and RX?**
   In the real link, TX and RX run separately with the air in between, never in one loopback.
5. **Name the biggest risk of our MCS7 over Ahmed's measured air link.**
   MCS7 (64-QAM 5/6) needs much more SNR than the 13–17.8 dB they measured (even 16-QAM 3/4 needs ≥ 21 dB in their sim).
6. **Why must tx_scale be ~0.7 for our file and not 2.0?**
   Our peak is ~28,000; 28,000/32,768 × 2.0 ≈ 1.72 > 1.0 → clipping. × 0.7 ≈ 0.6.
7. **How does the burst timer avoid underflow?**
   Each packet is a short burst with `tx_time` and `packet_len` tags; between bursts the USRP expects nothing, so it never runs empty. The ARM only needs the average rate.
8. **With one 155 µs packet every 2 ms, what average sample rate must the ARM deliver?**
   About 1.5 Msps (not measured), instead of 20 Msps continuous.
9. **Why does xpu reg4 matter for RX over the air?**
   openofdm_rx uses it as the carrier frequency for SFO correction. It must be the real carrier (5220), not 2412.
10. **Why was option C (UART) dropped?**
    About 1 second per packet: far too slow.
11. **What does `--out tx.cfile` let you do?**
    Test the whole TX script on the board without a USRP, and check the output file.
