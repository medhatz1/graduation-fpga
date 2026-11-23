@echo off
cd /d "%~dp0\.."

echo ==== Step 1: Generate test vectors ====
py python\gen_io_data.py

echo.
echo ==== Step 2: Compile RTL ====
iverilog -g2012 ^
    -o sim_results\tb.vvp ^
    tb\tb_sdr_medical_crypto_core.v ^
    rtl\sdr_medical_crypto_core.v ^
    rtl\henon_polymorphic_bcm.v

echo.
echo ==== Step 3: Run simulation ====
:: نقل ملفات المدخلات لمجلد النتائج عشان المحاكاة تشوفهم
copy python\input.hex sim_results\ >nul
copy python\expected_output.hex sim_results\ >nul

cd sim_results
vvp tb.vvp
cd ..

echo.
echo ==== Step 4: Compare results ====
:: نقل المخرجات لفولدر البايثون عشان المقارنة تتم صح
copy sim_results\hw_output.hex python\ >nul
py python\compare_results.py

echo.
echo ==== Done! Check sim_results\tb_sdr_medical_crypto_core.vcd ====
pause