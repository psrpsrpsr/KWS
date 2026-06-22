# resim_classifier.tcl — re-simulate existing classifier_impl project (reuse IPs)
# Verifies conv1x1_serial.v timing-fix did not change function.
open_project E:/vivado_pj/KWS/classifier_impl/classifier_impl.xpr
set_property top tb_classifier [get_filesets sim_1]
update_compile_order -fileset sim_1
launch_simulation
run 500ms
puts ">>> CLASSIFIER RESIM COMPLETE"
close_sim
close_project
