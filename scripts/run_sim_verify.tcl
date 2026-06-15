# run_sim_verify.tcl — End-to-end behavioral simulation for KWS system V3
# Run via: vivado.bat -mode batch -source run_sim_verify.tcl

set proj_path "E:/vivado_pj/KWS/kws_v3_timing_test/kws_v3_timing_test.xpr"
set sim_dir   "E:/vivado_pj/KWS/kws_v3_timing_test/kws_v3_timing_test.sim/sim_1/behav/xsim"
set hex_dir   "E:/vivado_pj/KWS/KWS_serial/scripts"

puts "=== KWS V3 Simulation Verify ==="
puts "Opening project: $proj_path"
open_project $proj_path

# Ensure sim directory exists and copy test vectors
file mkdir $sim_dir
puts "Copying test vectors to $sim_dir ..."
file copy -force "$hex_dir/system_audio_input.hex"     "$sim_dir/"
file copy -force "$hex_dir/system_expected_logits.hex"  "$sim_dir/"
puts "Test vectors copied."

# Launch and run simulation
puts "Launching simulation ..."
launch_simulation
puts "Running simulation (this may take ~30 minutes) ..."
run all
puts "Simulation complete."

close_project
puts "=== Done ==="
