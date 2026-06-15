# run_sim_manual.tcl — Run E2E sim using Vivado exec xsim flow
open_project "E:/vivado_pj/KWS/kws_v3_timing_test/kws_v3_timing_test.xpr"

# Reset simulation to force recompile
reset_simulation sim_1

set sim_dir "E:/vivado_pj/KWS/kws_v3_timing_test/kws_v3_timing_test.sim/sim_1/behav/xsim"
file mkdir $sim_dir
file copy -force "E:/vivado_pj/KWS/KWS_serial/scripts/system_audio_input.hex" "$sim_dir/"
file copy -force "E:/vivado_pj/KWS/KWS_serial/scripts/system_expected_logits.hex" "$sim_dir/"

set_property -name {xsim.simulate.runtime} -value {all} -objects [get_filesets sim_1]
set_property -name {xsim.simulate.log_all_signals} -value {true} -objects [get_filesets sim_1]

launch_simulation
run all
close_project
