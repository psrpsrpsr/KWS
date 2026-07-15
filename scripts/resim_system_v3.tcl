# resim_system_v3.tcl — re-run the full-system xsim (preproc+model) against
# whatever scripts/system_audio_input.hex currently holds, using the kept
# verified project kws_system_v3_impl. Used for stage-d2 bit-exact closure
# of live-mic captures (compare xsim logits vs board logits).
# Usage (Vivado 2019.2): vivado -mode batch -source resim_system_v3.tcl
open_project "E:/vivado_pj/KWS/kws_system_v3_impl/kws_system_v3_impl.xpr"

set xsim_dir "E:/vivado_pj/KWS/kws_system_v3_impl/kws_system_v3_impl.sim/sim_1/behav/xsim"
file mkdir $xsim_dir
foreach f {system_audio_input.hex system_expected_logits.hex} {
    if {[file exists "E:/vivado_pj/KWS/KWS_serial/scripts/$f"]} {
        file copy -force "E:/vivado_pj/KWS/KWS_serial/scripts/$f" "$xsim_dir/"
    }
}

set_property -name {xsim.simulate.runtime} -value {all} -objects [get_filesets sim_1]
set_property -name {xsim.simulate.log_all_signals} -value {false} -objects [get_filesets sim_1]

puts ">>> Launching simulation..."
launch_simulation
run all
puts ">>> Simulation complete."
close_project
