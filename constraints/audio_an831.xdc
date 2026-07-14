# ============================================================================
# audio_an831.xdc — AN831 (WM8731) audio module pins + audio-path timing
# Pins proven by the ALINX reference design (27_audio_i2s_stream, same
# xc7z020clg400-2 package). All LVCMOS33 (3.3 V HR bank).
# I2S is FPGA-master: BCLK/LRCK are register-generated in the FCLK_CLK1
# domain (~12.35 MHz); ADCDAT is captured through a 2-FF synchronizer with
# mid-eye margin by construction (see src/i2s_mic_rx.v header), so the
# external I2S pins are excluded from STA instead of given I/O delays.
# ============================================================================

# --- I2C to WM8731 (PS I2C0 via EMIO, bit-banged by the PS controller) ---
set_property PACKAGE_PIN F17 [get_ports wm8731_scl]
set_property PACKAGE_PIN F16 [get_ports wm8731_sda]
set_property IOSTANDARD LVCMOS33 [get_ports wm8731_scl]
set_property IOSTANDARD LVCMOS33 [get_ports wm8731_sda]

# --- I2S (FPGA master, codec slave) ---
set_property PACKAGE_PIN F19 [get_ports wm8731_bclk]
set_property PACKAGE_PIN H18 [get_ports wm8731_adclrc]
set_property PACKAGE_PIN G19 [get_ports wm8731_daclrc]
set_property PACKAGE_PIN G20 [get_ports wm8731_adcdat]
set_property PACKAGE_PIN F20 [get_ports wm8731_dacdat]
set_property IOSTANDARD LVCMOS33 [get_ports wm8731_bclk]
set_property IOSTANDARD LVCMOS33 [get_ports wm8731_adclrc]
set_property IOSTANDARD LVCMOS33 [get_ports wm8731_daclrc]
set_property IOSTANDARD LVCMOS33 [get_ports wm8731_adcdat]
set_property IOSTANDARD LVCMOS33 [get_ports wm8731_dacdat]

# --- Timing ---
# CDC between the two PS fabric clocks (100 MHz AXI domain <-> 12.35 MHz
# audio domain). All crossings are 2/3-FF synchronizers or the quasi-static
# toggle-handshake payload in i2s_mic_rx — bound the datapath delay instead
# of exempting it entirely.
set_max_delay -datapath_only -from [get_clocks clk_fpga_1] -to [get_clocks clk_fpga_0] 10.000
set_max_delay -datapath_only -from [get_clocks clk_fpga_0] -to [get_clocks clk_fpga_1] 10.000

# External I2S pins: source-synchronous to the register-generated BCLK
# (not a timing clock); sampled mid-eye with >150 ns margin at 3.09 MHz.
set_false_path -from [get_ports wm8731_adcdat]
set_false_path -to [get_ports {wm8731_bclk wm8731_adclrc wm8731_daclrc wm8731_dacdat}]
