set proj_dir    "E:/vivado_pj/KWS/kws_top_impl"
set proj_name   "kws_top_impl"
set src_dir     "E:/vivado_pj/KWS/KWS_serial/src"
set tb_dir      "E:/vivado_pj/KWS/KWS_serial/tb"
set script_dir  "E:/vivado_pj/KWS/KWS_serial/scripts"

open_project ${proj_dir}/${proj_name}.xpr

remove_files [get_files -quiet "tb_kws_top.v"]
add_files -fileset sim_1 -norecurse ${tb_dir}/tb_kws_top.v
set_property file_type SystemVerilog [get_files ${tb_dir}/tb_kws_top.v]
set_property top tb_kws_top [get_filesets sim_1]
update_compile_order -fileset sim_1

set sim_dir "${proj_dir}/${proj_name}.sim/sim_1/behav/xsim"
foreach f {kws_real_audio_input.hex kws_real_audio_expected.hex} {
    file copy -force "${script_dir}/${f}" "${sim_dir}/"
}

launch_simulation
run 30s
close_sim
close_project
