# مشروع التخرج – الحالة

آخر تحديث: 2026-12-24 · الحالة: In Progress · الأولوية: P0

## فين الكود `[مؤكد 2026-11-23]`

- كود التخرج بتاعك (RTL، tb، python، مشاريع Vivado، العروض): ريبو git على الجهاز في `C:\Users\20103\Documents\GRADUATION\graduation-fpga`. اتنقل من `Desktop\Graduation`، ومترفع على `github.com/medhatz1/graduation-fpga` (Private)
- ريبو openwifi: `C:\Users\20103\Documents\GRADUATION\openwifi-hw` (التفاصيل في `OPENWIFI_REPOSITORY/README.md`)
- مشاريع Vivado اللي اتنقلت أول مرة تفتحها هتحتاج `reset_run` قبل ما تعمل synth، لأن ملفات `.runs` القديمة فيها مسارات قديمة

## اللي خلص `[مؤكد، من عرض أكتوبر]`

- الست IP cores (openofdm_tx, tx_intf, rx_intf, openofdm_rx, xpu, side_ch) اتعملهم simulation كل واحد لوحده
- الأربع مراحل نجحوا: TX→RX، الـdriver registers، الـfull loop بالـloopback، والسيستم كامل مع الـARM
- التصميم كله اتعمله synthesis على ZC702: LUT 73%، BRAM 79%، DSP 61%، FF 50%
- 7 أخطاء اتلقت واتصلحت

## المشكلة المفتوحة

openwifi محتاج كارت AD9361 FMCOMMS2 ومش متاح. USRP B200 بيدي PHY link بس، من غير ACK ولا CSMA في الوقت الحقيقي

## الخطة المقترحة

1. الخيار A: loopback على البوردة (من غير راديو)
2. الخيار B على D: USRP B200 بملفات IQ على كابل فيه attenuators

## أسئلة مفتوحة لازم تتحل قبل ظبط جزء الـRF `[سُجّل 2026-12-05]`

- **الـLBT threshold والـRSSI والـgain:** في المحاكاة وسكريبت الـPYNQ، xpu reg8 (LBT_TH) = 1023 (أقصى قيمة) بدل 174 (−62 dBm) اللي بيستخدمها الـdriver. السبب إن مفيش AD9361، فالـRSSI بيتحسب من غير gain حقيقي (`gpio_status_rf` و`rssi_half_db` متربطين بـ0 في stage5)، وطلع 211 في المحاكاة، فالقناة كانت هتبان مشغولة على طول
  - مفيش إجابة واضحة لسه: الـRSSI هيقرا كام على البوردة، والـthreshold الصح يبقى كام لما الـUSRP يشتغل
  - الـRSSI بيتقري من xpu reg57 = `0x400040E4`: bits [10:0] = `rssi_half_db` (signed، بنص dB)، bit 14 = القناة مشغولة. (المصدر: `xpu.v:370` و`xpu_s_axi.v:1003`). على البوردة: `mrd 0x400040E4` من xsdb، أو `MMIO(0x40004000,0x1000).read(0xE4)` من PYNQ
  - ملك قالت إن فريق سوفتوير الواي فاي (GNU Radio) زوّدوا الـgain. لازم نعرف القيمة بالظبط (TX/RX gain في الـUSRP)، لأنها هتأثر على مستوى الإشارة اللي داخلة للـreceiver وعلى الـRSSI/LBT
  - مرتبط بيها: الـTX baseband gain في tx_intf reg13 = 250 (نفس قيمة الـdriver)، ومتظبطتش على الـUSRP
- **802.11n `[اتقرر 2026-12-07]`:** هنبعت 802.11n (HT، MCS7، tx_intf reg17 bit15 = 1) زي سكريبت الـPYNQ
  - **الريسيفر هو openofdm_rx بتاع openwifi على الـFPGA، مش GNU Radio.** GNU Radio + USRP بينقلوا IQ بس (TX: side_ch → USRP Sink، RX: USRP Source → FPGA)، فمش محتاجين gr-ieee802-11 ولا أي decoder في GNU Radio
  - مسار الـRX input `[اتعمل 2026-12-07]`: بلوك جديد `rx_iq_dma_in` (openwifi-hw `ip/rx_iq_dma_in/src/rx_iq_dma_in.v`): axi_dma_1 MM2S ← FIFO (1024×64، 2 RAMB36) ← rx_intf `adc_data`/`adc_valid` على FCLK_CLK1 (40 MHz)، كل sample بيتمسك دورتين لأن adc_intf بياخد واحدة من كل اتنين (20 Msps). لما الـFIFO يفضى بيطلع أصفار (سكوت)
    - الـside_ch مينفعش يتستخدم بداله: الـinput بتاعه (`side_ch_s_axis`) متعلّق عليه comment في openwifi الأصلي (`side_ch.v:438-460`)، ومعندوش خرج لـrx_intf
    - محاكاة (`tb_stage5_txsidech.v +RXIN`): عينات باكت 1052 بايت دخلت من البلوك، loopback مقفول → الريسيفر فك الباكت، FCS سليم، الـbytes متطابقة 100% مع تجربة الـloopback، الـRX DMA مختلف في كلمة الـTSF بس
    - إعدادات RX mode: rx_intf reg3 = 0 (loopback مقفول)، reg11 = 0 (bb_gain من غير shift). مستوى الـsamples الجاية من الـUSRP لسه محتاج يتظبط
    - الـbitstream اتبنى بالبلوك، والـtiming عدّى بعد ما غيّرنا الـimplementation strategy لـ`Performance_ExplorePostRoutePhysOpt` (الـdefault كان WNS = −0.096 ns في equalizer بتاع openofdm_rx)
    - سكريبتات البورده منفصلة `[2026-12-08]`: `pynq_tx.py` (TX بس: ملف ← باكتات ← `tx_iq.bin`) و`pynq_rx.py` (RX بس: `tx_iq.bin` أو ملف من GNU Radio ← الريسيفر ← الباكتات والملف بعد إعادة البناء). المشترك بينهم في `pynq_common.py`، والـloopback مقفول في الاتنين
    - أول تشغيل على البورده (2026-12-08، بالسكريبت القديم مع الـloopback): صورة PNG بحجم 67,476 بايت اتبعتت في 66 باكت، الـFCS سليم في الـ66، والصورة رجعت كاملة. الـTX samples بتوصل لحد ±28,000
    - FPGA TX → GNU Radio → USRP، الـoption A `[2026-12-09]`: `ow_tx_headless.py` جديد، مبني على `ow_tx` بتاع أحمد. بيقرا `tx_iq.bin` و`packets.csv` وبيبعت burst متوقّت لكل باكت، من غير شاشة، على GNU Radio 3.8 أو 3.10، و`tx_scale` 0.7 (لو الـpeak عدّى 1.0 مش بيبعت). `pynq_tx.py` بقى فيه `--mcs`، والباكت بقى 1395 بايت بدل 1024 لأن الـside_ch بياخد 4000 sample بس. اتختبر على الـPC بالـ66 باكت بتوع البورده وطلعوا متطابقين. لسه ما اتجربش على GNU Radio ولا الـUSRP. الـdesign في `docs/superpowers/specs/2026-12-09-fpga-tx-to-usrp-design.md`
  - الـlive streaming من الـUSRP: 20 Msps int16 = 80 MB/s، قريب من حد الـGigabit Ethernet، والـthroughput الحقيقي للـZC702 غير معروف (هنقيسه بـiperf3). الاقتراح: GNU Radio يبعت الـbursts بس (البلوك بيملا الفراغات أصفار). الـUSRP طلع N210 (Gigabit Ethernet، حسب Ettus بيوصل لـ25 Msps sc16 / 50 Msps sc8). القياس طلع 6.25 Msps sc8 من غير underflow (12.5 MB/s)، فالحد غالبًا من الـhost أو إعدادات الشبكة مش من الـN210. الخطوة الجاية: `ethtool` (لازم 1000Mb/s)، نكبّر wmem/rmem، ونشغّل `benchmark_rate` على 20 Msps. لسه مش معروف القياس اتعمل على أنهي host
  - الـbuffer الحالي (4096) بيشيل باكت MCS7 لحد ~1450 بايت. باكت 1052 بايت = 3097 sample، اتجربت في المحاكاة وعدّت
- **الـdriver (بعد اختبار البورده من غيره):** هنجيبه من `open-sdr/openwifi`، ومحتاج نوصّل الـinterrupts (rx_pkt_intr، tx_itrpt، والـDMA) في Vivado، ونكتب device tree، ونشغّل مسار الـfake-RF عشان مفيش AD9361. التفاصيل في `docs/openwifi_driver_analysis.md`
- **مصير الباكت لما الـFCS يبقى غلط:** الـreceiver بيطلّع الباكت كلها مع `fcs_ok=0`، وبعد كده rx_intf/الـDMA/الـdriver بيعملوا إيه، ده متختبرش

## اللي اتعمل على البوردتين `[2026-12-13 → 2026-12-24]`

- **TX على الهوا شغال `[2026-12-13]`:** FPGA TX → `ow_tx_headless.py` → USRP N210 على ZC702 (PYNQ + jammy chroot فيه GNU Radio 3.10 / UHD 4.1). بعد ما بقينا نبعت int16 مباشرة لـUHD (مفيش float على الـARM) والـpadding بقى 20+20: نظيف عند باكت كل **1.2 ms ≈ 9.3 Mb/s** (الـARM بيغذّي ≈3.3 Msps متوسط)، وبيبدأ U/L عند 1.0 ms. الحد من الـARM مش من الـN210. على 5 Msps بيطلع L حتى مع `--lead 1.0`، السبب لسه غير معروف
- **RX على البورده:** GNU Radio `usrp_source` بيعمل overflow و`link dead` على 10 و20 Msps، لكن `rx_samples_to_file` بتاع UHD (C++) نظيف على 10 Msps (`benchmark_rate`: 20 Msps بيضيّع 47% من العينات حتى sc8، 10 Msps صفر ضياع). استقبال 20 Msps مستحيل على البورده (الضياع في الـEthernet driver). **القرار: الـUSRP الاتنين على 10 Msps**؛ عينات الـFPGA زي ما هي (20 MHz format) بس بتتلعب بنص السرعة، و`pynq_rx.py --fc` = 2 × الـcarrier بالـMHz (حسبة، متأكدتش على البورده). `/dev/shm` جوه jammy = RAM (437 MB)
- **`pynq_rx.py`:** `--fc` + reset للـDMA قبل كل segment (S2MM اللي فيه descriptors فاضية مبيقفش → "does not halt"). أول فك على الهوا: 0 frames؛ اتحل بعد كده جوه نظام الـARQ
- **نظام ARQ على بوردتين `[2026-12-24، كتبه الزميل]`:** `arq.py` / `arq_fast.py` / `radio.py` / `rx_trigger.py` في `/opt/jammy/root/tests`. الـRX فك **54/54 باكت على MCS6** وحفظ الصورة (`received.png`)، لكن الرد (reply) مبيوصلش للـTX:
  - الـRX بياخد ≈31 s (تسجيل 27 s + فك 2–4 s + turnaround 1 s) والـTX مستني `--reply-timeout 30` → الرد بيقع على الـdeadline كل مرة
  - الـbursts قصيرة (0.13 s داتا، 0.12 s رد) ومسار استقبال GNU Radio فيه فجوات (D كل 1–2 s) → الجولات 3–5 ما اتكشفتش خالص. الـ`Gate` في `rx_trigger.py` سليم (بيقف ≤0.6 s بعد الـburst)؛ الـ27 s من GNU Radio نفسه
  - **الحل (اتختبر على الـPC بس، لسه على البورده):** `radio.py` بيستقبل بـUHD مباشرة (`import uhd`، `recv()` في buffer 262k int16، 38 نداء/ثانية) بدل GNU Radio؛ `arq_fast.py`: `MIN_PACKETS = 1000` (≈1.2 s)، `--reply-timeout 45`، `--freq 2437e6` (2400e6 كان نصه برا الـband وعمل false trigger)، والـRX بيكرر الرد كل reply-timeout لو مسمعش حاجة. لما البورده تأكد مفيش D: `MIN_PACKETS` ترجع 100 و`--reply-timeout 15` (round trip ≈ 5 s). محتاج `python3-uhd` جوه jammy (مش متأكدين إنه موجود)
- **دمج التشفير `[اتقرر 2026-12-24]`:** خيار C: **bitstream اتنين بيتبدلوا من Python** (crypto.bit للتشفير قبل الإرسال وبعد الاستقبال، `sys_stage5.bit` للواي فاي)، من غير شغل Vivado. سكريبت `crypto_file.py` بيتجهّز في session منفصلة. محتاجين من أحمد: `.bit`/`.hwh` مبنيين لـZC702 (clg484 مش PYNQ-Z2 clg400)، الـregister map، الـdriver بتاعه، وهل الـcore بيفك ولا بيشفّر بس
- **ملاحظة ريبو:** فولدر `openwifi-hw` المحلي لقيناه فاضي (من حوالي 2026-12-17)؛ اتعمل clone تاني من GitHub يوم 2026-12-24 واتضافت سكريبتات البورده. لسه مش في الريبو: `arq.py` و`pynq_tx.py` بتاع البورده (اللي فيه `--mcs`)

## غير معروف

- إيه هو الـIB module، ومين مسؤول عنه
- حالة جزء التشفير وإعادة بناء الصورة
- زمايلك وصلوا لحد فين في SDR على Linux
- إيه بالظبط اللي فشل مع RF EDU kits
- إيه اللي اتعمل بعد 27 أكتوبر
