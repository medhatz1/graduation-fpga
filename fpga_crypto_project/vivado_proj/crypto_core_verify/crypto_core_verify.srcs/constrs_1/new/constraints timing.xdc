# Clock constraint (100 MHz)
create_clock -period 20.000 -name clk [get_ports clk]

# Input delays (assume 2ns from source)
set_input_delay -clock clk 2.0 [get_ports {rst_n valid_in data_in[*]}]

# Output delays (assume 2ns to destination)
set_output_delay -clock clk 2.0 [get_ports {valid_out data_out[*]}]

# Don't optimize away I/O
set_property DONT_TOUCH true [get_cells dut]