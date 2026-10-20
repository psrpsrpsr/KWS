# FE exploratory FPGA OOC budget, not an ASIC or board timing contract.
# No MCP, false path, case analysis or unconstrained reset shortcut.
create_clock -name fe_clk -period $::fe_sta_period_ns [get_ports clk_i]
set_clock_uncertainty -setup 0.200 [get_clocks fe_clk]
set_clock_uncertainty -hold 0.100 [get_clocks fe_clk]

# Provisional synchronous boundary budgets, identical to the ABI2 baseline.
# Include rst_ni so recovery/removal are not hidden. Integration must replace
# these provisional budgets with real reset-release and external constraints.
set fe_data_inputs [get_ports -filter {DIRECTION == IN && NAME != clk_i}]
set_input_delay -clock [get_clocks fe_clk] -max 2.000 $fe_data_inputs
set_input_delay -clock [get_clocks fe_clk] -min 0.200 $fe_data_inputs
set_output_delay -clock [get_clocks fe_clk] -max 2.000 [all_outputs]
set_output_delay -clock [get_clocks fe_clk] -min -0.200 [all_outputs]
