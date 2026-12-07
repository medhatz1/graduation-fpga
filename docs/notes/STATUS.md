# مشروع التخرج – الحالة

آخر تحديث: 2026-11-23 · الحالة: In Progress · الأولوية: P0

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
  - الناقص: مسار الـRX input من GNU Radio للـFPGA (عينات من الـDMA تدخل rx_intf بـ20 Msps)، ومحتاج بلوك HDL جديد
  - الـbuffer الحالي (4096) بيشيل باكت MCS7 لحد ~1450 بايت. باكت 1052 بايت = 3097 sample، اتجربت في المحاكاة وعدّت
- **الـdriver (بعد اختبار البورده من غيره):** هنجيبه من `open-sdr/openwifi`، ومحتاج نوصّل الـinterrupts (rx_pkt_intr، tx_itrpt، والـDMA) في Vivado، ونكتب device tree، ونشغّل مسار الـfake-RF عشان مفيش AD9361. التفاصيل في `docs/openwifi_driver_analysis.md`
- **مصير الباكت لما الـFCS يبقى غلط:** الـreceiver بيطلّع الباكت كلها مع `fcs_ok=0`، وبعد كده rx_intf/الـDMA/الـdriver بيعملوا إيه، ده متختبرش

## غير معروف

- إيه هو الـIB module، ومين مسؤول عنه
- حالة جزء التشفير وإعادة بناء الصورة
- زمايلك وصلوا لحد فين في SDR على Linux
- إيه بالظبط اللي فشل مع RF EDU kits
- إيه اللي اتعمل بعد 27 أكتوبر
