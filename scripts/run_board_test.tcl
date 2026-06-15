# run_board_test.tcl — 上板完整流程：程序 PL + ps7_init(DDR) + dow elf + run
# 用法: E:/vivado2021.1/Vitis/2021.1/bin/xsct.bat run_board_test.tcl
# 串口: PuTTY 打开对应 COM，波特率 115200 / 8-N-1
#
# 关键修正 vs run_on_board.tcl: kws_app.elf 链接在 DDR(0x100000)，
# 必须先 ps7_init 初始化 DDR/时钟，否则 dow 到未初始化 DDR 会崩/卡。

set bit    "E:/vivado_pj/KWS/kws_bd_2021/kws_bd_2021.runs/impl_1/kws_top_wrapper.bit"
set elf    "E:/vivado_pj/KWS/kws_vitis_ws/kws_app/Debug/kws_app.elf"
set psinit "E:/vivado_pj/KWS/kws_vitis_ws/kws_app/_ide/psinit/ps7_init.tcl"

puts ">>> connecting..."
connect
puts ">>> targets seen:"
targets

# 1) 程序 PL（烧 bitstream）
puts ">>> programming PL ..."
targets -set -filter {name =~ "xc7z*"}
fpga -file $bit
puts ">>> bitstream programmed (board DONE LED should light)"

# 2) 选 APU core0，复位，初始化 PS（DDR/时钟）—— 必需
targets -set -filter {name =~ "*Cortex-A9*#0" || name =~ "ARM*#0"}
rst -processor
after 300
puts ">>> running ps7_init (DDR/clock init) ..."
source $psinit
ps7_init
ps7_post_config
puts ">>> ps7_init done — DDR ready"

# 3) 下载并运行 PS 应用（跑内嵌 30 样本）
puts ">>> downloading ELF ..."
dow $elf
after 300
puts ">>> starting execution — WATCH PuTTY @115200 for 30-sample output!"
con

# 让程序在板上自由运行；JTAG 可断开，UART 仍会输出到 PuTTY
after 30000
puts ">>> (waited 30s) results should be on your PuTTY terminal."
