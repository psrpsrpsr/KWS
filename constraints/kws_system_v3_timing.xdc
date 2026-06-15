# ==============================================================================
# kws_system_v3_timing.xdc
# Timing constraints for KWS system V3 standalone timing analysis
#
# Target: xc7z020clg400-2 (ALINX AC7020)
# Design: kws_system_top_v3
#
# NOTE: This design is intended for Zynq Block Design deployment where:
#   - aclk comes from PS FCLK_CLK0 (no physical pin)
#   - All AXI-Stream ports connect to AXI DMA (internal)
#   - No PL external I/O pins are used
#
# For standalone timing analysis, aclk is treated as a top-level port.
# Pin constraints are NOT needed (Vivado auto-places for timing analysis).
# ==============================================================================

# ------------------------------------------------------------------------------
# 1. Primary Clock Definition
# ------------------------------------------------------------------------------
# In Zynq BD: PS FCLK_CLK0 is auto-constrained, do NOT duplicate.
# For standalone test: create clock on aclk port.
create_clock -period 10.000 -name sys_clk -waveform {0.000 5.000} [get_ports aclk]

# ------------------------------------------------------------------------------
# 2. Clock Uncertainty (jitter + extra setup margin)
# ------------------------------------------------------------------------------
# System jitter for Zynq PL clock from PS PLL: ~0.1ns typical
# Standalone test adds IBUF/BUFG jitter (~0.035ns TSJ) already included by Vivado.
# Keep extra margin conservative but realistic for Zynq PLL output.
set_clock_uncertainty 0.050 -setup [get_clocks sys_clk]
set_clock_uncertainty 0.050 -hold  [get_clocks sys_clk]

# ------------------------------------------------------------------------------
# 3. I/O Constraints (Standalone Timing Analysis)
# ------------------------------------------------------------------------------
# In Zynq BD: all AXI-Stream ports connect to AXI DMA (internal, no IBUF/OBUF).
# For standalone timing analysis: the IBUF+BUFG clock insertion delay (~4.5ns)
# creates artificially tight I/O timing because output ports have 0 clock delay.
# Set all I/O as false paths so only register-to-register timing is checked.
set_false_path -from [get_ports {s_axis_audio_tdata[*]}]
set_false_path -from [get_ports {s_axis_audio_tlast}]
set_false_path -from [get_ports {s_axis_audio_tvalid}]
set_false_path -from [get_ports {m_axis_logit_tready}]
set_false_path -to   [get_ports {s_axis_audio_tready}]
set_false_path -to   [get_ports {m_axis_logit_tdata[*]}]
set_false_path -to   [get_ports {m_axis_logit_tvalid}]
set_false_path -to   [get_ports {m_axis_logit_tlast}]

# ------------------------------------------------------------------------------
# 4. False Paths
# ------------------------------------------------------------------------------
# Async reset — reset assertion/de-assertion is asynchronous, no setup/hold check
set_false_path -from [get_ports aresetn]

# FFT config auto-driver: fft_cfg_done is a one-time initialization register,
# not on the critical timing path
# set_false_path -from [get_cells u_dut/fft_cfg_done_reg] (if needed)

# ------------------------------------------------------------------------------
# 6. Multicycle Paths (if any)
# ------------------------------------------------------------------------------
# Body engine runtime config signals (active_*, rom_offset, etc.) are stable
# during block processing — they change only between blocks, not every cycle.
# These are effectively static during computation.
set_multicycle_path 2 -setup -from [get_cells u_kws/u_body/cfg_*_reg*]
set_multicycle_path 1 -hold  -from [get_cells u_kws/u_body/cfg_*_reg*]

# ------------------------------------------------------------------------------
# 7. Max Fanout (optional, helps with high-fanout nets)
# ------------------------------------------------------------------------------
# set_max_fanout 50 [get_nets -hierarchical -filter {PARENT_CELL =~ "*u_body*"}]
