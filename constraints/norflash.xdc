# ============================================================================
# LEGACY / TJ-ONLY - NEVER APPLY TO Micron MT28EW256ABA1HJS-0SIT.
# This file drives A[26:0] and uses the historical adapter mapping. For MT28
# KWS read use constraints/mt28ew256_kws_read.xdc (A[23:0], RFU pins NC).
#
# norflash.xdc -- pin + timing constraints for the read-only parallel-NOR (PPI)
# bus on the ALINX AC7020 expansion headers J11 (Bank34/35) + J12 (Bank35).
#
# Top-level ports come from kws_top_wrapper.v (norflash_reader instance):
#   flash_a[26:0] (out), flash_dq[15:0] (in), flash_ce_n/oe_n (out),
#   flash_we_n/rst_n/wp_n/byte_n (out, tied high in RTL for read-only).
#
# Voltage: flash VCC=VCCQ=3.3V; Bank34/35 VCCIO default 3.3V -> LVCMOS33, direct
# connect, no level shifter. Pin map VERIFIED against the AC7020 manual (J11
# p35-36, J12 p37-39); 49 distinct pins, all Bank34/35, no collisions.
#
# The DQ bus spans Bank34 (DQ0-3,8-11) + Bank35 (DQ4-7,12-15) per the natural
# J11 split -- harmless on a ~105ns async bus (both banks 3.3V).
#
# IMPORTANT: this is the SHARED physical pinout for both the read controller
# and the (separate) provisioning project, so the board adapter wiring is
# identical for both bitstreams.
# ============================================================================

# ---------------------------------------------------------------------------
# Data bus DQ[15:0]  (J11 pins 3..18)
# ---------------------------------------------------------------------------
set_property PACKAGE_PIN N17 [get_ports {flash_dq[0]}]
set_property PACKAGE_PIN P18 [get_ports {flash_dq[1]}]
set_property PACKAGE_PIN P15 [get_ports {flash_dq[2]}]
set_property PACKAGE_PIN P16 [get_ports {flash_dq[3]}]
set_property PACKAGE_PIN L20 [get_ports {flash_dq[4]}]
set_property PACKAGE_PIN L19 [get_ports {flash_dq[5]}]
set_property PACKAGE_PIN M20 [get_ports {flash_dq[6]}]
set_property PACKAGE_PIN M19 [get_ports {flash_dq[7]}]
set_property PACKAGE_PIN T17 [get_ports {flash_dq[8]}]
set_property PACKAGE_PIN R18 [get_ports {flash_dq[9]}]
set_property PACKAGE_PIN U20 [get_ports {flash_dq[10]}]
set_property PACKAGE_PIN T20 [get_ports {flash_dq[11]}]
set_property PACKAGE_PIN K16 [get_ports {flash_dq[12]}]
set_property PACKAGE_PIN J16 [get_ports {flash_dq[13]}]
set_property PACKAGE_PIN L16 [get_ports {flash_dq[14]}]
set_property PACKAGE_PIN L17 [get_ports {flash_dq[15]}]

# ---------------------------------------------------------------------------
# Control  (J11 pins 19..24)
# ---------------------------------------------------------------------------
set_property PACKAGE_PIN R16 [get_ports flash_ce_n]
set_property PACKAGE_PIN R17 [get_ports flash_oe_n]
set_property PACKAGE_PIN W20 [get_ports flash_we_n]
set_property PACKAGE_PIN V20 [get_ports flash_rst_n]
set_property PACKAGE_PIN W19 [get_ports flash_wp_n]
set_property PACKAGE_PIN W18 [get_ports flash_byte_n]

# ---------------------------------------------------------------------------
# Address A[5:0]  (J11 pins 25..30)
# ---------------------------------------------------------------------------
set_property PACKAGE_PIN Y18 [get_ports {flash_a[0]}]
set_property PACKAGE_PIN Y19 [get_ports {flash_a[1]}]
set_property PACKAGE_PIN V17 [get_ports {flash_a[2]}]
set_property PACKAGE_PIN V18 [get_ports {flash_a[3]}]
set_property PACKAGE_PIN V16 [get_ports {flash_a[4]}]
set_property PACKAGE_PIN W16 [get_ports {flash_a[5]}]

# ---------------------------------------------------------------------------
# Address A[26:6]  (J12 pins 3..23, all Bank35)
# ---------------------------------------------------------------------------
set_property PACKAGE_PIN D18 [get_ports {flash_a[6]}]
set_property PACKAGE_PIN E17 [get_ports {flash_a[7]}]
set_property PACKAGE_PIN F16 [get_ports {flash_a[8]}]
set_property PACKAGE_PIN F17 [get_ports {flash_a[9]}]
set_property PACKAGE_PIN G19 [get_ports {flash_a[10]}]
set_property PACKAGE_PIN G20 [get_ports {flash_a[11]}]
set_property PACKAGE_PIN J18 [get_ports {flash_a[12]}]
set_property PACKAGE_PIN H18 [get_ports {flash_a[13]}]
set_property PACKAGE_PIN H20 [get_ports {flash_a[14]}]
set_property PACKAGE_PIN J20 [get_ports {flash_a[15]}]
set_property PACKAGE_PIN K18 [get_ports {flash_a[16]}]
set_property PACKAGE_PIN K17 [get_ports {flash_a[17]}]
set_property PACKAGE_PIN G17 [get_ports {flash_a[18]}]
set_property PACKAGE_PIN G18 [get_ports {flash_a[19]}]
set_property PACKAGE_PIN H16 [get_ports {flash_a[20]}]
set_property PACKAGE_PIN H17 [get_ports {flash_a[21]}]
set_property PACKAGE_PIN J19 [get_ports {flash_a[22]}]
set_property PACKAGE_PIN K19 [get_ports {flash_a[23]}]
set_property PACKAGE_PIN H15 [get_ports {flash_a[24]}]
set_property PACKAGE_PIN G15 [get_ports {flash_a[25]}]
set_property PACKAGE_PIN K14 [get_ports {flash_a[26]}]

# ---------------------------------------------------------------------------
# I/O standard (Bank34/35 = 3.3V) + slow slew / modest drive on the async bus
# ---------------------------------------------------------------------------
set_property IOSTANDARD LVCMOS33 [get_ports {flash_a[*]}]
set_property IOSTANDARD LVCMOS33 [get_ports {flash_dq[*]}]
set_property IOSTANDARD LVCMOS33 [get_ports {flash_ce_n flash_oe_n flash_we_n flash_rst_n flash_wp_n flash_byte_n}]

set_property SLEW SLOW  [get_ports {flash_a[*]}]
set_property DRIVE 8    [get_ports {flash_a[*]}]
set_property SLEW SLOW  [get_ports {flash_ce_n flash_oe_n flash_we_n flash_rst_n flash_wp_n flash_byte_n}]
set_property DRIVE 8    [get_ports {flash_ce_n flash_oe_n flash_we_n flash_rst_n flash_wp_n flash_byte_n}]

# ---------------------------------------------------------------------------
# Async flash bus: NOT synchronous to the 100MHz clock. Correctness is enforced
# by the controller's tACC/tPAGE wait-state counters, so cut these paths so they
# do not pollute the model's timing closure (protects the +0.103ns WNS sign-off).
# ---------------------------------------------------------------------------
set_false_path -from [get_ports {flash_dq[*]}]
set_false_path -to   [get_ports {flash_a[*]}]
set_false_path -to   [get_ports flash_ce_n]
set_false_path -to   [get_ports flash_oe_n]
set_false_path -to   [get_ports flash_we_n]
set_false_path -to   [get_ports flash_rst_n]
set_false_path -to   [get_ports flash_wp_n]
set_false_path -to   [get_ports flash_byte_n]

# ---------------------------------------------------------------------------
# Floorplan: confine norflash_reader to the least-congested clock region X0Y0
# (bottom-left, by the PS). The model's near-critical dw1d path runs CR X1Y2 ->
# X0Y1; norflash was placing 407/417 cells in X0Y1 right at that path's
# destination (col_buf_reg), stretching its route to a -0.001ns miss that
# phys_opt could not recover. Fencing norflash to X0Y0 frees X0Y1 for the model
# -> restores WNS >= 0. Costs norflash nothing: its only timed paths are the
# relaxed AXI-Lite (the flash bus is false-pathed above). Instance is u_norflash
# in kws_top_wrapper.
# ---------------------------------------------------------------------------
create_pblock pblock_norflash
add_cells_to_pblock [get_pblocks pblock_norflash] [get_cells u_norflash]
resize_pblock [get_pblocks pblock_norflash] -add CLOCKREGION_X0Y0:CLOCKREGION_X0Y0
