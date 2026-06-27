# run_norflash.tcl -- standalone sim of norflash_reader (read-only PPI controller)
# Usage (Vivado 2019.2): vivado -mode batch -source run_norflash.tcl
# No IP required: the flash model self-initializes its memory (ramp).
set proj_dir   "E:/vivado_pj/KWS/norflash_impl"
set proj_name  "norflash_impl"
set src_dir    "E:/vivado_pj/KWS/KWS_serial/src"
set tb_dir     "E:/vivado_pj/KWS/KWS_serial/tb"
set part       "xc7z020clg400-2"

if {[file exists ${proj_dir}]} { file delete -force ${proj_dir} }
create_project ${proj_name} ${proj_dir} -part ${part} -force

add_files -norecurse ${src_dir}/norflash_reader.v
add_files -fileset sim_1 -norecurse \
    ${tb_dir}/tb_norflash_reader.v \
    ${tb_dir}/flash_model_tj28fw02ga.v
set_property top norflash_reader      [get_filesets sources_1]
set_property top tb_norflash_reader   [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1

puts ">>> Launching simulation..."
launch_simulation
run 20ms
puts ">>> Simulation complete."
close_sim
close_project
puts ">>> All done."
