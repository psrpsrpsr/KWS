# Standalone OOC synthesis check for the Header FAST_A8 six-column frontend.
set script_dir [file dirname [file normalize [info script]]]
set repo_root [file dirname $script_dir]

read_verilog -sv [list \
  [file join $repo_root rtl v1 pkg kws_npu_pkg.sv] \
  [file join $repo_root rtl v1 cim cim_header_fast_a8_line_buffer.sv]]

synth_design -top cim_header_fast_a8_line_buffer -mode out_of_context \
  -part xc7a100tcsg324-1

set report_dir [file join $repo_root build v1-cim-header-fast-a8-synth-check]
file mkdir $report_dir
report_utilization -file [file join $report_dir utilization.rpt]
report_utilization -hierarchical -file \
  [file join $report_dir utilization_hierarchical.rpt]

puts "KWS_NPU_V1_CIM_HEADER_FAST_A8_SYNTH_CHECK_PASS"
