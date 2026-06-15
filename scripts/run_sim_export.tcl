# run_sim_export.tcl — Export sim scripts then close, run xsim externally
open_project "E:/vivado_pj/KWS/kws_v3_timing_test/kws_v3_timing_test.xpr"

set sim_dir "E:/vivado_pj/KWS/kws_v3_timing_test/kws_v3_timing_test.sim/sim_1/behav/xsim"
file mkdir $sim_dir
foreach f {system_audio_input.hex system_expected_logits.hex} {
    file copy -force "E:/vivado_pj/KWS/KWS_serial/scripts/$f" "$sim_dir/"
}

# Export simulation scripts (generates compile/elaborate/simulate .bat and .prj files)
export_simulation -simulator xsim -directory $sim_dir -force
close_project
puts ">>> Simulation scripts exported to $sim_dir"
