# synth_norflash_mt28ew256.tcl -- OOC synthesis of the isolated MT28EW256
# read/program/erase test controller.  This never opens or rewrites any of the
# deployed KWS, NOR-read, or provisioning projects.
#
# Usage (Vivado 2019.2):
#   vivado -mode batch -source synth_norflash_mt28ew256.tcl

read_verilog E:/vivado_pj/KWS/KWS_serial/src/norflash_mt28ew256_test_ctrl.v
synth_design -top norflash_mt28ew256_test_ctrl \
    -part xc7z020clg400-2 -mode out_of_context

puts ">>> ===== MT28EW256 TEST CTRL UTILIZATION ====="
report_utilization
puts ">>> ===== END ====="
