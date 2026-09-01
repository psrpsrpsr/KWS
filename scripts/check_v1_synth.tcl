# Full synthesis check for KWS-NPU ABI v1.1.
#
# Usage:
#   vivado ... -source scripts/check_v1_synth.tcl -tclargs fpga
#   vivado ... -source scripts/check_v1_synth.tcl -tclargs asic
#
# RTL IMPLEMENTATION_P is the source of truth.  This script only maps the
# human-readable build profile to its frozen numeric parameter value.
set script_dir [file dirname [file normalize [info script]]]
set repo_root [file dirname $script_dir]

if {$argc > 1} {
  error "usage: check_v1_synth.tcl ?fpga|asic?"
}
set build_profile "fpga"
if {$argc == 1} {
  set build_profile [string tolower [lindex $argv 0]]
}
switch -- $build_profile {
  fpga { set implementation_value 0 }
  asic { set implementation_value 1 }
  default {
    error "unknown KWS-NPU implementation profile '$build_profile'; expected fpga or asic"
  }
}
puts "KWS_NPU_V1_SYNTH_PROFILE=$build_profile IMPLEMENTATION_P=$implementation_value"

set filelist_path [file join $repo_root rtl v1 files.f]
set filelist_handle [open $filelist_path r]
set rtl_sources [list]
while {[gets $filelist_handle line] >= 0} {
  set line [string trim $line]
  if {$line eq "" || [string index $line 0] eq "#"} {
    continue
  }
  lappend rtl_sources [file normalize [file join $repo_root $line]]
}
close $filelist_handle

# Vivado 2021.1 does not expose read_verilog -include_dirs.  Resolve the
# repository-rooted `include path by compiling from the repository root.
cd $repo_root
read_verilog -sv $rtl_sources
# kws_npu_top is an SoC IP boundary (AXI plus a wide physical CIM-macro
# interface), not an FPGA package top.  OOC mode still performs technology
# synthesis while deliberately avoiding meaningless package-I/O insertion.
synth_design -top kws_npu_top -mode out_of_context \
    -part xc7a100tcsg324-1 \
    -generic IMPLEMENTATION_P=$implementation_value \
    -generic CIM_MACRO_IMPLEMENTATION_P=2

set report_dir [file join $repo_root build v1-synth-check-$build_profile]
file mkdir $report_dir
report_utilization -file [file join $report_dir utilization.rpt]
report_utilization -hierarchical -file \
    [file join $report_dir utilization_hierarchical.rpt]
report_high_fanout_nets -timing -load_types -file \
    [file join $report_dir high_fanout.rpt]
puts "KWS_NPU_V1_SYNTH_CHECK_PASS profile=$build_profile"
