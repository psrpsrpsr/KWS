# ============================================================================
# LEGACY / TJ-ONLY - NEVER APPLY TO Micron MT28EW256ABA1HJS-0SIT.
# This file drives A[26:0] and exports RY/BY#; on MT28 those extra address pins
# are RFU. Use constraints/mt28ew256.xdc for MT28 test/provisioning.
#
# norflash_writer.xdc -- pin + timing constraints for the PROGRAM/ERASE
# parallel-NOR (PPI) bus, for the standalone provisioning bitstream.
#
# Shares the legacy TJ adapter pinout with the legacy read-only controller
# (constraints/norflash.xdc) so ONE board adapter serves both bitstreams. The
# only differences vs. the read side:
#   * flash_dq[15:0] is BIDIRECTIONAL here (IOBUF in the wrapper: dq_i/dq_o/dq_t)
#     -> false_path BOTH -from and -to flash_dq.
#   * flash_we_n now actively toggles (program/erase), but its timing is owned by
#     the controller's cycle-counted FSM, NOT by STA -> keep false_path -to.
#   * flash_ryby_n is an INPUT (open-drain, low=busy); PULLUP + false_path -from.
#     OPTIONAL: the controller defaults to DQ6 toggle-bit done-detection
#     (CONFIG.use_ryby=0), so RY/BY# need not be wired. Pin marked TODO below.
#
# Top-level ports (kws/prov wrapper, norflash_writer instance):
#   flash_a[26:0] out, flash_dq[15:0] inout, flash_ce_n/oe_n/we_n/rst_n out,
#   flash_wp_n/byte_n out (tied high), flash_ryby_n in.
# Voltage: Bank34/35 VCCIO 3.3V -> LVCMOS33, direct connect, no level shifter.
# Pin map VERIFIED against the AC7020 manual (identical to norflash.xdc).
# ============================================================================

# ---------------------------------------------------------------------------
# Data bus DQ[15:0]  (J11 pins 3..18) -- BIDIRECTIONAL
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
# RY/BY#  -- OPTIONAL (use_ryby defaults 0; DQ6 toggle is the primary method).
# TODO: assign a free Bank34/35 pin from the AC7020 manual before the on-board
# provisioning run if RY/BY# is to be wired. Left unconstrained here so OOC
# synth / standalone elaboration do not require it.
# ---------------------------------------------------------------------------
# set_property PACKAGE_PIN <TBD> [get_ports flash_ryby_n]

# ---------------------------------------------------------------------------
# I/O standard (Bank34/35 = 3.3V) + slow slew / modest drive on the async bus
# ---------------------------------------------------------------------------
set_property IOSTANDARD LVCMOS33 [get_ports {flash_a[*]}]
set_property IOSTANDARD LVCMOS33 [get_ports {flash_dq[*]}]
set_property IOSTANDARD LVCMOS33 [get_ports {flash_ce_n flash_oe_n flash_we_n flash_rst_n flash_wp_n flash_byte_n}]

set_property SLEW SLOW  [get_ports {flash_a[*]}]
set_property DRIVE 8    [get_ports {flash_a[*]}]
set_property SLEW SLOW  [get_ports {flash_dq[*]}]
set_property DRIVE 8    [get_ports {flash_dq[*]}]
set_property SLEW SLOW  [get_ports {flash_ce_n flash_oe_n flash_we_n flash_rst_n flash_wp_n flash_byte_n}]
set_property DRIVE 8    [get_ports {flash_ce_n flash_oe_n flash_we_n flash_rst_n flash_wp_n flash_byte_n}]

# ---------------------------------------------------------------------------
# Async flash bus: NOT synchronous to the 100MHz clock. The controller's
# cycle-counted write/read AC-timing FSM owns correctness, so cut these paths
# from STA. DQ is bidirectional -> cut both directions.
# ---------------------------------------------------------------------------
set_false_path -from [get_ports {flash_dq[*]}]
set_false_path -to   [get_ports {flash_dq[*]}]
set_false_path -to   [get_ports {flash_a[*]}]
set_false_path -to   [get_ports flash_ce_n]
set_false_path -to   [get_ports flash_oe_n]
set_false_path -to   [get_ports flash_we_n]
set_false_path -to   [get_ports flash_rst_n]
set_false_path -to   [get_ports flash_wp_n]
set_false_path -to   [get_ports flash_byte_n]
# set_false_path -from [get_ports flash_ryby_n]   ;# enable with the pin above
