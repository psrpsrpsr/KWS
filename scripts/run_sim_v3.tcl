# run_sim_v3.tcl — E2E simulation with workaround for broken pipe
open_project "E:/vivado_pj/KWS/kws_v3_timing_test/kws_v3_timing_test.xpr"

# Copy test vectors
set sim_dir [get_property DIRECTORY [current_fileset -simset]]
set xsim_dir "E:/vivado_pj/KWS/kws_v3_timing_test/kws_v3_timing_test.sim/sim_1/behav/xsim"
file mkdir $xsim_dir
foreach f {system_audio_input.hex system_expected_logits.hex} {
    file copy -force "E:/vivado_pj/KWS/KWS_serial/scripts/$f" "$xsim_dir/"
}

set_property -name {xsim.simulate.runtime} -value {all} -objects [get_filesets sim_1]
set_property -name {xsim.simulate.log_all_signals} -value {false} -objects [get_filesets sim_1]

# Try launch_simulation
puts ">>> Launching simulation..."
launch_simulation
run all
puts ">>> Simulation complete."
close_project
