###############################################################################
# FILE        : sdr_medical_crypto_core.xdc
# PROJECT     : Hybrid AI-Chaotic Image Encryption — SMC26-32 | E-JUST
# BOARD       : PYNQ-Z2  (Xilinx Zynq-7000 xc7z020clg400-1)
# TOOL        : Vivado 2022.x / 2023.x
#
# USAGE       : Add to Vivado project as "Implementation Constraint File".
#               This file covers:
#                 1. Primary clock (100 MHz)
#                 2. Input / Output timing constraints
#                 3. Asynchronous reset false-path
#                 4. DSP pipelining multi-cycle paths
#                 5. Power optimization directives
#                 6. IO standards for PYNQ-Z2 3.3V bank
#
# NOTES:
#   - sdr_medical_crypto_core is typically instantiated inside a Zynq PS/PL
#     wrapper. The clock is sourced from the PS FCLK_CLK0 (100 MHz default).
#   - If synthesising standalone for timing analysis, the virtual clock below
#     is used. Replace VIRTUAL_CLK with your actual net name when integrated.
#   - Pin assignments in Section 6 are for top-level standalone synthesis only.
#     Remove or override them in your system wrapper XDC.
#   - After running Vivado timing analysis, check:
#       report_timing_summary -delay_type min_max -max_paths 20
#       report_power -switching_activity_file {sa.saif}
###############################################################################

###############################################################################
# SECTION 1 — PRIMARY CLOCK CONSTRAINT
###############################################################################

# ------------------------------------------------------------------
# Option A: PS-sourced 100 MHz FCLK (Zynq integrated system)
# This is the recommended mode for PYNQ-Z2.
# The clock originates from the PS and enters PL via FCLK_CLK0.
# Net name: clk_in (rename to match your wrapper port).
# ------------------------------------------------------------------
create_clock -period 10.000 -name clk_100MHz -waveform {0.000 5.000} \
    [get_ports clk]

# ------------------------------------------------------------------
# Option B: Virtual clock for IP-level timing analysis (standalone synth)
# Uncomment the two lines below and comment Option A if not integrated.
# ------------------------------------------------------------------
# create_clock -period 10.000 -name clk_virtual
# set_input_delay  -clock clk_virtual -max 2.000 [all_inputs]

# Source clock uncertainty (jitter model for Zynq MMCM output)
set_input_jitter clk_100MHz 0.050

###############################################################################
# SECTION 2 — INPUT TIMING CONSTRAINTS
###############################################################################
# All control and data inputs are assumed to be registered in the PS AXI
# register block, which runs on the same 100 MHz clock domain.
# Max setup delay: 2.0 ns (register-to-IO estimate for PS-to-PL AXI path).
# Min hold  delay: 0.5 ns.

set_input_delay -clock clk_100MHz -max 2.000 [get_ports {
    rst_n
    init_req
    valid_in
    data_in[*]
    active_seed_x[*]
    active_seed_y[*]
    lfsr_seed[*]
    seed_logistic_r[*]
    seed_logistic_x0[*]
}]

set_input_delay -clock clk_100MHz -min 0.500 [get_ports {
    rst_n
    init_req
    valid_in
    data_in[*]
    active_seed_x[*]
    active_seed_y[*]
    lfsr_seed[*]
    seed_logistic_r[*]
    seed_logistic_x0[*]
}]

###############################################################################
# SECTION 3 — OUTPUT TIMING CONSTRAINTS
###############################################################################
# Outputs feed AXI-Stream TDATA / TVALID downstream consumer (also 100 MHz).
# Max output delay: 2.0 ns, Min: 0.5 ns.

set_output_delay -clock clk_100MHz -max 2.000 [get_ports {
    valid_out
    data_out[*]
    chaos_fault
    logistic_fault
    fault_combined
}]

set_output_delay -clock clk_100MHz -min 0.500 [get_ports {
    valid_out
    data_out[*]
    chaos_fault
    logistic_fault
    fault_combined
}]

###############################################################################
# SECTION 4 — ASYNCHRONOUS RESET FALSE PATH
###############################################################################
# rst_n is an active-low asynchronous reset (negedge triggered).
# Vivado must NOT perform setup/hold analysis across the async reset path.
# The reset is de-asserted synchronously (two-FF synchronizer in system wrapper
# recommended), so only the assertion edge is truly asynchronous.

set_false_path -from [get_ports rst_n]

###############################################################################
# SECTION 5 — DSP PIPELINE MULTI-CYCLE PATH CONSTRAINTS
###############################################################################
#
# henon_polymorphic_bcm.sv uses (* use_dsp = "yes" *) on five 64-bit
# multipliers.  These are mapped to DSP48E1 slices with two pipeline stages
# each (AREG=1, BREG=1, MREG=1).  The Henon datapath is:
#
#   x_reg → DSP1 (x*x) → DSP2 (A*x_sq) → adder → x_next → registered output
#   lx_reg → DSP4 (lx*(1-lx)) → DSP5 (r*lx_omx) → lx_next → registered
#
# With default Vivado pipelining these paths fit at 100 MHz without MCP.
# If timing violations appear at 100 MHz after implementation, uncomment
# the MCP constraints below to relax the DSP chains by 1 extra cycle:
#
# set_multicycle_path -setup -from [get_cells {dut/chaos_gen/x_reg_reg[*]}] \
#     -to   [get_cells {dut/chaos_gen/key_byte_reg[*]}] 2
# set_multicycle_path -hold  -from [get_cells {dut/chaos_gen/x_reg_reg[*]}] \
#     -to   [get_cells {dut/chaos_gen/key_byte_reg[*]}] 1
#
# set_multicycle_path -setup -from [get_cells {dut/chaos_gen/lx_reg_reg[*]}] \
#     -to   [get_cells {dut/chaos_gen/key_byte_reg[*]}] 2
# set_multicycle_path -hold  -from [get_cells {dut/chaos_gen/lx_reg_reg[*]}] \
#     -to   [get_cells {dut/chaos_gen/key_byte_reg[*]}] 1

###############################################################################
# SECTION 5b — E3 WATCHDOG TIMING EXCEPTIONS
###############################################################################
# The stagnation_counter (6-bit) feeds chaos_fault with a one-cycle registered
# delay.  No multi-cycle paths needed — the counter is already pipelined.
# fault_combined is a pure combinational OR of two registered signals;
# it is timing-clean at 100 MHz (LUT delay << 10 ns).
#
# If fault_combined feeds an AXI interrupt register, add output path below:
# set_max_delay -datapath_only -from [get_cells {dut/chaos_gen/chaos_fault_reg}] \
#     -to   [get_ports fault_combined] 5.000

###############################################################################
# SECTION 6 — IO STANDARDS (PYNQ-Z2 Standalone Only)
###############################################################################
# PYNQ-Z2: PL I/O banks 34 and 35 use LVCMOS33 (3.3 V).
# These pin assignments are for TOP-LEVEL STANDALONE synthesis.
# Remove this section when instantiated inside a Zynq PS/PL wrapper
# (pin assignments handled by the wrapper XDC).
#
# Uncomment and edit pin numbers to match your PYNQ-Z2 physical routing.
# Example mapping to Arduino/PMOD headers for lab testing:
#
# set_property PACKAGE_PIN  W5   [get_ports clk]
# set_property IOSTANDARD   LVCMOS33 [get_ports clk]
#
# set_property PACKAGE_PIN  V7   [get_ports rst_n]
# set_property IOSTANDARD   LVCMOS33 [get_ports rst_n]
#
# set_property PACKAGE_PIN  U8   [get_ports init_req]
# set_property IOSTANDARD   LVCMOS33 [get_ports init_req]
#
# set_property PACKAGE_PIN  V8   [get_ports valid_in]
# set_property IOSTANDARD   LVCMOS33 [get_ports valid_in]
#
# set_property PACKAGE_PIN  W6   [get_ports valid_out]
# set_property IOSTANDARD   LVCMOS33 [get_ports valid_out]
#
# set_property PACKAGE_PIN  U7   [get_ports chaos_fault]
# set_property IOSTANDARD   LVCMOS33 [get_ports chaos_fault]
#
# set_property PACKAGE_PIN  U6   [get_ports logistic_fault]
# set_property IOSTANDARD   LVCMOS33 [get_ports logistic_fault]
#
# set_property PACKAGE_PIN  V6   [get_ports fault_combined]
# set_property IOSTANDARD   LVCMOS33 [get_ports fault_combined]
#
# data_in / data_out (8-bit buses — assign to PMOD JA/JB):
# set_property PACKAGE_PIN  {Y18 Y19 Y16 Y17 U18 U19 V16 V17} [get_ports {data_in[7:0]}]
# set_property PACKAGE_PIN  {W18 W19 V18 V19 T18 T19 U16 U17} [get_ports {data_out[7:0]}]
# set_property IOSTANDARD   LVCMOS33 [get_ports {data_in[*] data_out[*]}]

###############################################################################
# SECTION 7 — POWER OPTIMIZATION DIRECTIVES
###############################################################################
# Vivado power-aware synthesis directives.
# Set switching activity annotation source for accurate power estimation.

# Tell Vivado to use switching activity from SAIF (generated by xsim -saif)
# or from VCD annotation.  After simulation, run:
#   read_saif  -file sim.saif  -instance_name tb_sdr_medical_crypto_core/dut
#   report_power

# Clock gating: BCM's "en" pin already gates the chaos generator; Vivado
# infers a CE on the flip-flops automatically — no explicit clock gate needed.

# Power constraint: budget 100 mW total (Zynq PL fabric target)
# set_switching_activity -default_toggle_rate 12.5 -default_static_probability 0.5
set_operating_conditions -process typical

###############################################################################
# SECTION 8 — TIMING EXCEPTION: SEED PORTS (quasi-static)
###############################################################################
# Seed ports (active_seed_x, active_seed_y, lfsr_seed, seed_logistic_r,
# seed_logistic_x0) are driven by the ARM PS AXI register block.
# They are stable for many frames; only change on init_req assertion.
# Relax setup timing on these wide buses to ease routing.

# set_multicycle_path -setup 2 -from [get_ports {
#     active_seed_x[*] active_seed_y[*] lfsr_seed[*]
#     seed_logistic_r[*] seed_logistic_x0[*]
# }]
# set_multicycle_path -hold  1 -from [get_ports {
#     active_seed_x[*] active_seed_y[*] lfsr_seed[*]
#     seed_logistic_r[*] seed_logistic_x0[*]
# }]

###############################################################################
# SECTION 9 — BITSTREAM CONFIGURATION (PYNQ-Z2)
###############################################################################
# Required for proper JTAG/bitstream loading on xc7z020clg400-1.

set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
set_property BITSTREAM.CONFIG.SPI_BUSWIDTH 4  [current_design]
set_property CONFIG_VOLTAGE 3.3                [current_design]
set_property CFGBVS         VCCO               [current_design]

###############################################################################
# END OF FILE : sdr_medical_crypto_core.xdc
###############################################################################
