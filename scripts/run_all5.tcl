# run_all5.tcl — Correct Zynq boot: use target IDs
set bit_file "E:/vivado_pj/KWS/kws_bd_2021/kws_bd_2021.runs/impl_1/kws_top_wrapper.bit"
set elf_file "E:/vivado_pj/KWS/kws_vitis_ws/kws_app/Debug/kws_app.elf"
set ps_init  "E:/vivado_pj/KWS/kws_vitis_ws/kws_hw/hw/ps7_init.tcl"

connect

puts ">>> Initial targets:"
set tgt_list [targets -target-properties]
foreach t $tgt_list {
    puts "  ID=[dict get $t target_id] Name=[dict get $t name]"
}

# Program PL first
puts "\n>>> Step 1: Program FPGA..."
targets -set -filter {name =~ "xc7z020"}
fpga -file $bit_file
after 3000
puts ">>> Bitstream loaded."

puts "\n>>> Targets after bitstream:"
targets

# On fresh JTAG connection after fpga program, we need to:
# 1. Select the first Cortex-A9 core
# 2. Reset system
# 3. Run ps7_init
# 4. Download and run ELF

puts "\n>>> Step 2: Init PS..."
# Try different target names
set found 0
foreach pattern {"*Cortex*#0" "*A9*#0" "ARM*#0"} {
    if {[catch {targets -set -filter "name =~ \"$pattern\""} err] == 0} {
        puts ">>> Found ARM core with pattern: $pattern"
        set found 1
        break
    }
}

if {!$found} {
    # Fall back: list targets and select by ID
    puts ">>> ARM core not found by name. Trying target ID 2..."
    targets -set -nocase -filter {name =~ "*"}
    puts ">>> All targets:"
    targets
    # Try to use the Zynq way: stop DAP, then cores appear
    puts ">>> Attempting rst -system..."
    targets -set -filter {name =~ "DAP*" || name =~ "APU*"}
    rst -system
    after 3000
    puts ">>> After system reset:"
    targets
    targets -set -filter {name =~ "*Cortex*#0" || name =~ "*A9*#0" || name =~ "ARM*#0"}
}

puts ">>> ARM core selected. Running ps7_init..."
source $ps_init
ps7_init
after 1000
ps7_post_config
after 1000
puts ">>> PS initialized."

puts "\n>>> Step 3: Download ELF..."
dow $elf_file
after 500

puts "\n>>> Step 4: Run! Check UART (COM15, 115200)..."
con

after 60000
puts ">>> Done."
disconnect
