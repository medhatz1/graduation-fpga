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

## غير معروف

- إيه هو الـIB module، ومين مسؤول عنه
- حالة جزء التشفير وإعادة بناء الصورة
- زمايلك وصلوا لحد فين في SDR على Linux
- إيه بالظبط اللي فشل مع RF EDU kits
- إيه اللي اتعمل بعد 27 أكتوبر
