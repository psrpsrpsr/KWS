# Sign-off timing & CDC constraint baseline for abi2_kws_axi_top (P5)
# Primary system clock: 25 MHz (40.0 ns) nominal FPGA/pre-signoff budget; tighten per ASIC PDK target
create_clock -name sys_clk -period 40.000 [get_ports clk_i]

# Independent asynchronous I2S serial/slot clock: up to 12.288 MHz (81.380 ns)
create_clock -name i2s_clk -period 81.380 [get_ports i2s_clk_i]

# Asynchronous clock groups: only Gray-coded kws_i2s_async_fifo bridges sys_clk <-> i2s_clk
set_clock_groups -asynchronous -group [get_clocks sys_clk] -group [get_clocks i2s_clk]

# Bound Gray pointer bus skew / max delay across the async FIFO read/write domains
set_max_delay -datapath_only -from [get_cells -hierarchical -filter {NAME =~ *u_fifo/wgray_reg*}] -to [get_cells -hierarchical -filter {NAME =~ *u_fifo/wgray_d1_reg*}] 20.000
set_max_delay -datapath_only -from [get_cells -hierarchical -filter {NAME =~ *u_fifo/rgray_reg*}] -to [get_cells -hierarchical -filter {NAME =~ *u_fifo/rgray_s1_reg*}] 20.000
