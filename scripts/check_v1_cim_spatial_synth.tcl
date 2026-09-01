# Standalone OOC synthesis check for the CIM spatial K16 gather frontend.
# This avoids relying on the default top-level placeholder model, whose
# MODEL_IMAGE_VALID=0 constant may prune otherwise reachable compute logic.
set script_dir [file dirname [file normalize [info script]]]
set repo_root [file dirname $script_dir]

read_verilog -sv [list \
  [file join $repo_root rtl v1 pkg kws_npu_pkg.sv] \
  [file join $repo_root rtl v1 cim cim_spatial_line_fetch.sv]]

synth_design -top cim_spatial_line_fetch -mode out_of_context \
  -part xc7a100tcsg324-1

set report_dir [file join $repo_root build v1-cim-spatial-synth-check]
file mkdir $report_dir
report_utilization -file [file join $report_dir utilization.rpt]
report_utilization -hierarchical -file \
  [file join $report_dir utilization_hierarchical.rpt]

puts "KWS_NPU_V1_CIM_SPATIAL_SYNTH_CHECK_PASS"
