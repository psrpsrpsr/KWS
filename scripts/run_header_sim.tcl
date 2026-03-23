# run_header_sim.tcl — Create project, simulate, and synthesize header_conv2d_serial
# Usage: vivado -mode batch -source run_header_sim.tcl -nojournal -nolog

set proj_dir  "E:/vivado_pj/KWS/KWS_serial_impl"
set proj_name "KWS_serial_impl"
set src_dir   "E:/vivado_pj/KWS/KWS_serial/src"
set tb_dir    "E:/vivado_pj/KWS/KWS_serial/tb"
set script_dir "E:/vivado_pj/KWS/KWS_serial/scripts"
set part      "xc7z020clg400-2"

# ============================================================================
# 1. Create project
# ============================================================================
if {[file exists ${proj_dir}]} {
    file delete -force ${proj_dir}
}
create_project ${proj_name} ${proj_dir} -part ${part} -force
puts ">>> Project created."

# ============================================================================
# 2. Add source files (no IP needed - weight ROM simulated in TB)
# ============================================================================
add_files -norecurse ${src_dir}/header_conv2d_serial.v
add_files -fileset sim_1 -norecurse ${tb_dir}/tb_header_conv2d_serial.v
set_property file_type SystemVerilog [get_files ${tb_dir}/tb_header_conv2d_serial.v]

set_property top header_conv2d_serial [get_filesets sources_1]
set_property top tb_header_conv2d_serial [get_filesets sim_1]
set_property top_lib xil_defaultlib [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1
puts ">>> Sources added."

# ============================================================================
# 3. Copy hex files to sim directory
# ============================================================================
set sim_dir "${proj_dir}/${proj_name}.sim/sim_1/behav/xsim"
file mkdir ${sim_dir}
foreach f {header_conv_weights.hex header_bn_scale.hex header_bn_bias.hex
           test_input.hex test_expected_output.hex} {
    file copy -force "${script_dir}/${f}" "${sim_dir}/"
}
puts ">>> Hex files copied."

# ============================================================================
# 4. Run simulation
# ============================================================================
puts ">>> Launching simulation..."
launch_simulation
run -all
puts ">>> Simulation complete."
close_sim

# ============================================================================
# 5. Run synthesis
# ============================================================================
puts ">>> Running synthesis..."
launch_runs synth_1 -jobs 4
wait_on_run synth_1
open_run synth_1
puts "============================================================"
puts "  Header Conv2D Serial - Synthesis Utilization"
puts "============================================================"
report_utilization
puts "============================================================"

close_project
puts ">>> All done."
