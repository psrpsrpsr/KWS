# gen_v3_sim_only.tcl — Generate sim scripts and run simulation for V3
# Assumes project already exists with all IPs generated
open_project "E:/vivado_pj/KWS/kws_system_v3_impl/kws_system_v3_impl.xpr"
set_property -name {xsim.simulate.runtime} -value {500ms} -objects [get_filesets sim_1]
launch_simulation -scripts_only
close_project
