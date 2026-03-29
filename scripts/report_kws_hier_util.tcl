set proj_dir    "E:/vivado_pj/KWS/kws_synth_impl"
set proj_name   "kws_synth"

open_project ${proj_dir}/${proj_name}.xpr
open_run synth_1
report_utilization -hierarchical -hierarchical_depth 3 -file "${proj_dir}/utilization_hier_report.txt"
close_project
