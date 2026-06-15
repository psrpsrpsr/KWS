# run_sim_verify2.tcl — Re-run E2E simulation after bias bug fix
open_project "E:/vivado_pj/KWS/kws_v3_timing_test/kws_v3_timing_test.xpr"

set sim_dir "E:/vivado_pj/KWS/kws_v3_timing_test/kws_v3_timing_test.sim/sim_1/behav/xsim"
file mkdir $sim_dir
file copy -force "E:/vivado_pj/KWS/KWS_serial/scripts/system_audio_input.hex" "$sim_dir/"
file copy -force "E:/vivado_pj/KWS/KWS_serial/scripts/system_expected_logits.hex" "$sim_dir/"

launch_simulation
run all
close_project
