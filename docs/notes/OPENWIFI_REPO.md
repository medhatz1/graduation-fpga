# ريبو openwifi

الريبو الأصلي مش متخزن هنا عشان حجمه كبير، وGit متجاهل الفولدر ده ماعدا الملف ده

- مكان الريبو على الجهاز: `C:\Users\20103\Documents\GRADUATION\openwifi-hw` `[مؤكد 2026-11-23]`
- `Desktop\openwifi-hw` بقى junction بيشاور على المكان الجديد، لأن 36 ملف (tcl، tb، xpr) مكتوب فيهم المسار القديم. متمسحش الـjunction ده
- الـbranch الشغال: `medhat-work`، وهو مبني على `d047d79` (2025-09-23) من الريبو الأصلي `[مؤكد]`
- الـremote: `https://github.com/open-sdr/openwifi-hw.git` (الريبو الأصلي، مش fork بتاعك) `[مؤكد]`
- Backup (2026-11-23): ريبو Private `github.com/medhatz1/openwifi-hw` (remote اسمه `medhat`) `[مؤكد]`
  - branch `medhat-work`: كل شغلك فوق النسخة الأصلية (243 ملف)
  - branch `openofdm-rx-medhat-work`: شغلك جوه الـsubmodule `ip/openofdm_rx` (ofdm_decoder، تبديل Viterbi، سكريبتات الديمو)
  - مش مترفع عمدًا: `Xilinx.lic` و`hostid_info.txt` وملفات lic_diag، و`third_party/`، ومخرجات Vivado (`.runs` `.cache` `.sim` `.gen`، و`ip/system_test/build/` وده بيتعمل تاني من سكريبتات `build_stageN.tcl`). القايمة في `.git/info/exclude`
  - أي شغل جديد: `git add -A` ثم `git commit` ثم `git push medhat medhat-work`
- النسخة التانية اللي من غير git (`openwifi-hw-master`) اتنقلت لـ`Documents\_ARCHIVE\2026-11-23\` `[مؤكد]`
- كمان فيه `Desktop\openofdm-2bb3ad1...` (90MB) `[مؤكد]`
- نسخة Vivado: 2025.1 `[من العرض]`

لو عايز Claude Code يقراه، انسخه هنا أو افتح Claude Code جوه فولدر الريبو نفسه
