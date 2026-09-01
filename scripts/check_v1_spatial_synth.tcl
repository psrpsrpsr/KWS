# Standalone OOC synthesis check for the functional NFU spatial path.
# Keeping this check separate from kws_npu_top is important while the default
# placeholder model sets MODEL_IMAGE_VALID=0 and lets top-level constant
# propagation remove otherwise reachable compute logic.
set script_dir [file dirname [file normalize [info script]]]
set repo_root [file dirname $script_dir]

read_verilog -sv [list \
  [file join $repo_root rtl v1 pkg kws_npu_pkg.sv] \
  [file join $repo_root rtl v1 nfu nfu_agu.sv] \
  [file join $repo_root rtl v1 nfu nfu_tap_window.sv] \
  [file join $repo_root rtl v1 nfu nfu_spatial_engine.sv]]

synth_design -top nfu_spatial_engine -mode out_of_context \
  -part xc7a100tcsg324-1

set report_dir [file join $repo_root build v1-spatial-synth-check]
file mkdir $report_dir
report_utilization -file [file join $report_dir utilization.rpt]
report_utilization -hierarchical -file \
  [file join $report_dir utilization_hierarchical.rpt]

puts "KWS_NPU_V1_SPATIAL_SYNTH_CHECK_PASS"
