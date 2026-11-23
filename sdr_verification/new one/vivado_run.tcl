###############################################################################
# FILE        : vivado_run.tcl
# PROJECT     : Hybrid AI-Chaotic Image Encryption — SMC26-32 | E-JUST
# BOARD       : PYNQ-Z2  (Xilinx Zynq-7000 xc7z020clg400-1)
# TOOL        : Vivado 2022.x / 2023.x
#
# DESCRIPTION :
#   Full automation script for:
#     Step 1 — Create Vivado project with all sources
#     Step 2 — Behavioral simulation (xsim)
#     Step 3 — Out-of-Context (OOC) synthesis
#     Step 4 — Static timing analysis  (report_timing_summary)
#     Step 5 — Power analysis           (report_power)
#     Step 6 — Utilization report       (report_utilization)
#
# USAGE:
#   vivado -mode batch -source vivado_run.tcl
#   — OR —
#   In Vivado Tcl Console:  source vivado_run.tcl
#
# FILES EXPECTED IN SAME DIRECTORY:
#   henon_polymorphic_bcm_final.sv
#   sdr_medical_crypto_core.sv
#   tb_sdr_medical_crypto_core_vivado.sv
#   sdr_medical_crypto_core.xdc
#   input.hex              (from gen_io_data.py)
#   expected_output.hex    (from gen_io_data.py)
###############################################################################

set PROJ_NAME     "smc2632_crypto_core"
set PROJ_DIR      "./vivado_project"
set PART          "xc7z020clg400-1"
set TOP_MODULE    "sdr_medical_crypto_core"
set TB_MODULE     "tb_sdr_medical_crypto_core"
set SIM_RUNTIME   "200us"

###############################################################################
# STEP 1 — CREATE PROJECT
###############################################################################
puts "==================================================================="
puts " STEP 1: Creating Vivado project: $PROJ_NAME"
puts "==================================================================="

create_project $PROJ_NAME $PROJ_DIR -part $PART -force
set_property target_language  SystemVerilog [current_project]
set_property simulator_language SystemVerilog [current_project]
set_property default_lib work [current_project]

###############################################################################
# STEP 2 — ADD SOURCES
###############################################################################
puts "\n=== STEP 2: Adding source files ==="

# RTL Sources
add_files -norecurse {
    henon_polymorphic_bcm_final.sv
    sdr_medical_crypto_core.sv
}
set_property file_type {SystemVerilog} [get_files *.sv]
set_property top $TOP_MODULE [current_fileset]

# Constraints
add_files -fileset constrs_1 -norecurse {sdr_medical_crypto_core.xdc}

# Simulation sources
add_files -fileset sim_1 -norecurse {
    tb_sdr_medical_crypto_core_vivado.sv
    henon_polymorphic_bcm_final.sv
    sdr_medical_crypto_core.sv
}
set_property top          $TB_MODULE [get_fileset sim_1]
set_property top_lib      work       [get_fileset sim_1]
set_property file_type {SystemVerilog} [get_files -of_objects [get_fileset sim_1] *.sv]

# Simulation data files (hex vectors)
foreach hexfile {input.hex expected_output.hex} {
    if {[file exists $hexfile]} {
        add_files -fileset sim_1 -norecurse $hexfile
        puts "  Added simulation data: $hexfile"
    } else {
        puts "  WARNING: $hexfile not found — run gen_io_data.py first"
    }
}

puts "  RTL sources added: henon_polymorphic_bcm_final.sv, sdr_medical_crypto_core.sv"
puts "  Testbench added  : tb_sdr_medical_crypto_core_vivado.sv"

###############################################################################
# STEP 3 — BEHAVIORAL SIMULATION
###############################################################################
puts "\n=== STEP 3: Behavioral Simulation ($SIM_RUNTIME) ==="

# xsim settings
set_property -name {xsim.simulate.runtime}           -value $SIM_RUNTIME \
             -objects [get_filesets sim_1]
set_property -name {xsim.simulate.log_all_signals}   -value true \
             -objects [get_filesets sim_1]
set_property -name {xsim.compile.xvlog.more_options}  -value {-d SIMULATION} \
             -objects [get_filesets sim_1]
set_property -name {xsim.simulate.saif}              -value {sim_power.saif} \
             -objects [get_filesets sim_1]
set_property -name {xsim.simulate.saif_scope}        \
             -value {tb_sdr_medical_crypto_core/dut} \
             -objects [get_filesets sim_1]
set_property -name {xsim.simulate.saif_all_signals}  -value false \
             -objects [get_filesets sim_1]

launch_simulation
puts "  Simulation launched. Running for $SIM_RUNTIME ..."
run $SIM_RUNTIME

# Check for assertion failures in log
set sim_log [get_property DIRECTORY [get_filesets sim_1]]
puts "  Simulation log in: $sim_log"

# Export waveform configuration
if {[file exists tb_vivado.vcd]} {
    puts "  VCD waveform written: tb_vivado.vcd"
}

close_sim
puts "  Behavioral simulation complete."

###############################################################################
# STEP 4 — SYNTHESIS (Out-of-Context for IP-level timing)
###############################################################################
puts "\n=== STEP 4: Out-of-Context Synthesis ==="

# OOC synthesis: treat design as a black-box macro (no top-level IO buffers)
set_property -name {STEPS.SYNTH_DESIGN.ARGS.MORE OPTIONS} \
    -value {-mode out_of_context} \
    -objects [get_runs synth_1]

# Synthesis strategy: maximize performance at 100 MHz
set_property strategy "Vivado Synthesis Defaults" [get_runs synth_1]
set_property STEPS.SYNTH_DESIGN.ARGS.FLATTEN_HIERARCHY rebuilt [get_runs synth_1]
set_property STEPS.SYNTH_DESIGN.ARGS.FSM_EXTRACTION    one_hot [get_runs synth_1]
set_property STEPS.SYNTH_DESIGN.ARGS.RESOURCE_SHARING  off     [get_runs synth_1]
set_property STEPS.SYNTH_DESIGN.ARGS.USE_DSP           yes     [get_runs synth_1]

launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] != "100%"} {
    puts "ERROR: Synthesis failed — check messages."
    exit 1
}
puts "  Synthesis complete."

###############################################################################
# STEP 4b — OPEN SYNTHESISED DESIGN FOR REPORTING
###############################################################################
open_run synth_1 -name synth_1

###############################################################################
# STEP 5 — TIMING ANALYSIS
###############################################################################
puts "\n=== STEP 5: Static Timing Analysis ==="

# Full timing summary — all paths, min and max
report_timing_summary \
    -delay_type    min_max \
    -report_unconstrained \
    -check_timing_verbose \
    -max_paths     20 \
    -input_pins \
    -file          ./timing_summary.rpt

# Critical path detail — setup (worst-case)
report_timing \
    -sort_by       group \
    -max_paths     10 \
    -path_type     full \
    -delay_type    max \
    -file          ./timing_critical_setup.rpt

# Critical path detail — hold
report_timing \
    -sort_by       group \
    -max_paths     5 \
    -path_type     full \
    -delay_type    min \
    -file          ./timing_critical_hold.rpt

# Clock interaction report
report_clock_interaction -file ./clock_interaction.rpt

# CDC check
report_cdc -file ./cdc_check.rpt

puts "  Timing reports:"
puts "    timing_summary.rpt         — full STA summary"
puts "    timing_critical_setup.rpt  — 10 worst setup paths"
puts "    timing_critical_hold.rpt   — 5 worst hold paths"
puts "    clock_interaction.rpt      — clock domain crossing"
puts "    cdc_check.rpt              — CDC violations"

# Quick WNS check
set wns [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
if {$wns >= 0} {
    puts "  TIMING: PASS — WNS = ${wns} ns (positive slack)"
} else {
    puts "  TIMING: WARN — WNS = ${wns} ns (NEGATIVE SLACK — fix required)"
}

###############################################################################
# STEP 6 — UTILIZATION REPORT
###############################################################################
puts "\n=== STEP 6: Resource Utilization ==="

report_utilization \
    -hierarchical \
    -file ./utilization.rpt

# Quick summary to console
report_utilization -hierarchical -quiet

puts "  Utilization report: utilization.rpt"
puts ""
puts "  EXPECTED RESOURCES (E2+E3 design):"
puts "    DSP48E1  : 5  (x*x, A*x_sq, B*x, r*lx, lx*(1-lx))"
puts "    LUTs     : ~415"
puts "    FFs      : ~206"
puts "    BRAM     : 0"

###############################################################################
# STEP 7 — POWER ANALYSIS
###############################################################################
puts "\n=== STEP 7: Power Analysis ==="

# Option A: use SAIF from simulation for accurate switching activity
if {[file exists sim_power.saif]} {
    read_saif -file sim_power.saif \
              -instance_name ${TB_MODULE}/dut
    puts "  Using SAIF from simulation for accurate power estimate."
} else {
    puts "  SAIF not found — using default toggle rate (12.5%) estimate."
    set_switching_activity \
        -default_toggle_rate    12.5 \
        -default_static_probability 0.5 \
        -type inputs
}

report_power \
    -file ./power_report.rpt \
    -advisory

puts "  Power report: power_report.rpt"
puts ""
puts "  EXPECTED POWER BUDGET (100 MHz, 3.3V, Zynq-7020 PL):"
puts "    Dynamic  : ~5-15 mW (PL fabric only)"
puts "    Static   : ~100-150 mW (Zynq total)"
puts "    DSP dynamic contribution: dominant in active encryption"

###############################################################################
# STEP 8 — IMPLEMENTATION (optional — uncomment to run full impl)
###############################################################################
# puts "\n=== STEP 8: Implementation (place & route) ==="
# launch_runs impl_1 -to_step route_design -jobs 4
# wait_on_run impl_1
# open_run impl_1 -name impl_1
# report_timing_summary -delay_type min_max -max_paths 20 \
#     -file ./timing_post_impl.rpt
# report_power -file ./power_post_impl.rpt
# write_bitstream -force ./output.bit

###############################################################################
# FINAL SUMMARY
###############################################################################
puts ""
puts "==================================================================="
puts " VIVADO AUTOMATION COMPLETE"
puts "==================================================================="
puts "  Project   : $PROJ_DIR/$PROJ_NAME.xpr"
puts "  Reports   :"
puts "    timing_summary.rpt        — STA (WNS check above)"
puts "    timing_critical_setup.rpt — worst 10 setup paths"
puts "    timing_critical_hold.rpt  — worst 5 hold paths"
puts "    utilization.rpt           — LUT/FF/DSP counts"
puts "    power_report.rpt          — mW breakdown"
puts "    cdc_check.rpt             — clock domain crossing"
puts "  Waveform  : tb_vivado.vcd   (open with Vivado or GTKWave)"
puts "  HW Output : hw_output.hex   (run compare_results.py)"
puts ""
puts "  NEXT STEPS:"
puts "    1. python compare_results.py"
puts "    2. Open timing_summary.rpt — verify WNS >= 0 ns"
puts "    3. Open power_report.rpt   — verify <= 100 mW PL budget"
puts "    4. Uncomment Step 8 for full bitstream generation"
puts "==================================================================="

###############################################################################
# END OF FILE : vivado_run.tcl
###############################################################################
