# Exploratory FPGA OOC budget, NOT an ASIC or board timing contract.
# check_abi2_sta.tcl sets this global before read_xdc (default 100 MHz).
# Keep control flow out of XDC: Vivado's synthesis XDC parser rejects `if`.
create_clock -name abi2_clk -period $::abi2_sta_period_ns [get_ports clk_i]
set_clock_uncertainty -setup 0.200 [get_clocks abi2_clk]
set_clock_uncertainty -hold 0.100 [get_clocks abi2_clk]

# Explicit provisional synchronous boundary budgets (also for Macro-CIM pins).
# rst_ni is timed too: recovery/removal are not hidden with a false path.
# Actual reset-release/CDC and external macro timing still require integration
# constraints. No generated clock, case analysis, false path, or MCP is added.
set abi2_data_inputs [get_ports -filter {DIRECTION == IN && NAME != clk_i}]
set_input_delay -clock [get_clocks abi2_clk] -max 2.000 $abi2_data_inputs
set_input_delay -clock [get_clocks abi2_clk] -min 0.200 $abi2_data_inputs
set_output_delay -clock [get_clocks abi2_clk] -max 2.000 [all_outputs]
# A receiver hold requirement of 0.2 ns corresponds to output -min -0.2 ns
# in this zero-board-skew exploratory budget.
set_output_delay -clock [get_clocks abi2_clk] -min -0.200 [all_outputs]
