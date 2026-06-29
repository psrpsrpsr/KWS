# synth_norflash_writer.tcl -- out-of-context synthesis of norflash_writer for LUT/FF.
# Usage (Vivado 2019.2): vivado -mode batch -source synth_norflash_writer.tcl
read_verilog E:/vivado_pj/KWS/KWS_serial/src/norflash_writer.v
synth_design -top norflash_writer -part xc7z020clg400-2 -mode out_of_context
puts ">>> ===== UTILIZATION ====="
report_utilization
puts ">>> ===== END ====="
