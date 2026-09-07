# =============================================================================
# mt28ew256.xdc -- Micron MT28EW256ABA1HJS-0SIT board-test/provision bus
#
# Target board: ALINX AC7020 (xc7z020clg400-2), J11/J12 at 3.3 V.
# Flash mode:  x16 asynchronous parallel NOR, 24-bit WORD address A[23:0].
# Top ports:   flash_a[23:0], flash_dq[15:0] (inout),
#              flash_ce_n/oe_n/we_n/rst_n/wp_n/byte_n (outputs).
#
# MT28EW256 TSOP56 details that are deliberately reflected here:
#   * A23 is the highest valid address bit for the 256-Mbit device.
#   * TSOP pins 56/A24, 55/A25, 30, 28 and 27 are RFU and MUST be left NC.
#   * No A24/A25/A26 FPGA ports are exported.  Consequently AC7020 J12 pins
#     21..23 (FPGA H15/G15/K14, used by the legacy 27-bit fixture) are unused.
#   * RY/BY# is not routed to the FPGA.  The controller is built with
#     RYBY_PRESENT=0 and uses DQ polling.  The chip's open-drain RY/BY# may be
#     pulled up with 10 kohm to 3.3 V on the adapter for probing, but must not be
#     connected to an unconstrained FPGA input.
#
# Electrical assumptions:
#   * Flash VCC and VCCQ are both 3.3 V; VPP/VHH is never applied.
#   * The adapter provides external pull-ups on CE#/OE#/WE#/RST#/VPP-WP#/BYTE#
#     so the flash remains inactive while the FPGA is unconfigured/high-Z.
#   * Controller cycle counts, rather than FPGA STA, enforce asynchronous flash
#     timing.  Both directions of DQ and all outbound bus paths are false-pathed.
# =============================================================================

# -----------------------------------------------------------------------------
# Data DQ[15:0] -- AC7020 J11 pins 3..18, bidirectional through wrapper IOBUFs
# -----------------------------------------------------------------------------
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

# -----------------------------------------------------------------------------
# Control -- AC7020 J11 pins 19..24
# -----------------------------------------------------------------------------
set_property PACKAGE_PIN R16 [get_ports flash_ce_n]
set_property PACKAGE_PIN R17 [get_ports flash_oe_n]
set_property PACKAGE_PIN W20 [get_ports flash_we_n]
set_property PACKAGE_PIN V20 [get_ports flash_rst_n]
set_property PACKAGE_PIN W19 [get_ports flash_wp_n]
set_property PACKAGE_PIN W18 [get_ports flash_byte_n]

# -----------------------------------------------------------------------------
# Address A[5:0] -- AC7020 J11 pins 25..30
# -----------------------------------------------------------------------------
set_property PACKAGE_PIN Y18 [get_ports {flash_a[0]}]
set_property PACKAGE_PIN Y19 [get_ports {flash_a[1]}]
set_property PACKAGE_PIN V17 [get_ports {flash_a[2]}]
set_property PACKAGE_PIN V18 [get_ports {flash_a[3]}]
set_property PACKAGE_PIN V16 [get_ports {flash_a[4]}]
set_property PACKAGE_PIN W16 [get_ports {flash_a[5]}]

# -----------------------------------------------------------------------------
# Address A[23:6] -- AC7020 J12 pins 3..20
# -----------------------------------------------------------------------------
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

# -----------------------------------------------------------------------------
# 3.3-V I/O, conservative edge rate and drive strength for the adapter cable
# -----------------------------------------------------------------------------
set_property IOSTANDARD LVCMOS33 [get_ports {flash_a[*]}]
set_property IOSTANDARD LVCMOS33 [get_ports {flash_dq[*]}]
set_property IOSTANDARD LVCMOS33 [get_ports {flash_ce_n flash_oe_n flash_we_n flash_rst_n flash_wp_n flash_byte_n}]

set_property SLEW SLOW [get_ports {flash_a[*]}]
set_property DRIVE 8   [get_ports {flash_a[*]}]
set_property SLEW SLOW [get_ports {flash_dq[*]}]
set_property DRIVE 8   [get_ports {flash_dq[*]}]
set_property SLEW SLOW [get_ports {flash_ce_n flash_oe_n flash_we_n flash_rst_n flash_wp_n flash_byte_n}]
set_property DRIVE 8   [get_ports {flash_ce_n flash_oe_n flash_we_n flash_rst_n flash_wp_n flash_byte_n}]

# -----------------------------------------------------------------------------
# Asynchronous bus paths.  External AC timing is owned by the cycle-counted FSM.
# DQ is bidirectional for ID/CFI/read/poll and command/program cycles.
# -----------------------------------------------------------------------------
set_false_path -from [get_ports {flash_dq[*]}]
set_false_path -to   [get_ports {flash_dq[*]}]
set_false_path -to   [get_ports {flash_a[*]}]
set_false_path -to   [get_ports flash_ce_n]
set_false_path -to   [get_ports flash_oe_n]
set_false_path -to   [get_ports flash_we_n]
set_false_path -to   [get_ports flash_rst_n]
set_false_path -to   [get_ports flash_wp_n]
set_false_path -to   [get_ports flash_byte_n]
