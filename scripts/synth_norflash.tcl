# synth_norflash.tcl -- out-of-context synthesis of norflash_reader to gauge LUT/FF.
# Usage (Vivado 2019.2): vivado -mode batch -source synth_norflash.tcl
read_verilog E:/vivado_pj/KWS/KWS_serial/src/norflash_reader.v
synth_design -top norflash_reader -part xc7z020clg400-2 -mode out_of_context
puts ">>> ===== UTILIZATION ====="
report_utilization
puts ">>> ===== END ====="
