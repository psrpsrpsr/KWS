# Out-of-context full synthesis check for the activation scratchpad.
set script_dir [file dirname [file normalize [info script]]]
set repo_root [file dirname $script_dir]

read_verilog -sv [file join $repo_root rtl v1 pkg kws_npu_pkg.sv]
read_verilog -sv [file join $repo_root rtl v1 mem activation_spad.sv]
synth_design -top activation_spad -mode out_of_context \
    -part xc7a100tcsg324-1

set report_dir [file join $repo_root build v1-spad-synth-check]
file mkdir $report_dir
report_utilization -hierarchical -file \
    [file join $report_dir utilization_hierarchical.rpt]
report_utilization -file [file join $report_dir utilization.rpt]

set ramb18_count [llength [get_cells -hierarchical -filter {REF_NAME == RAMB18E1}]]
set ramb36_count [llength [get_cells -hierarchical -filter {REF_NAME == RAMB36E1}]]
puts "KWS_NPU_V1_SPAD_RAM_COUNTS RAMB18E1=$ramb18_count RAMB36E1=$ramb36_count"
if {($ramb18_count != 8) || ($ramb36_count != 48)} {
  error "activation_spad block-RAM mapping regressed; expected RAMB18E1=8 and RAMB36E1=48"
}
puts "KWS_NPU_V1_SPAD_SYNTH_CHECK_PASS"
