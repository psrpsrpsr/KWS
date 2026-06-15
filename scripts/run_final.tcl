# run_final.tcl — Handle DAP error after FPGA programming
set bit_file "E:/vivado_pj/KWS/kws_bd_2021/kws_bd_2021.runs/impl_1/kws_top_wrapper.bit"
set elf_file "E:/vivado_pj/KWS/kws_vitis_ws/kws_app/Debug/kws_app.elf"
set ps_init  "E:/vivado_pj/KWS/kws_vitis_ws/kws_hw/hw/ps7_init.tcl"

connect

puts ">>> Initial targets:"
targets

# System reset first to get clean state
puts ">>> System reset..."
targets -set -filter {name =~ "DAP*" || name =~ "APU*"}
catch {rst -system}
after 5000

puts ">>> Targets after reset:"
targets

# Now program PL
puts ">>> Step 1: Program FPGA..."
targets -set -filter {name =~ "xc7z020"}
fpga -file $bit_file
after 3000
puts ">>> Bitstream loaded."

puts ">>> Targets after bitstream:"
targets

# Select ARM core — try multiple patterns
puts ">>> Step 2: Select ARM core..."
set arm_found 0
foreach pat {"*Cortex*#0" "*A9*#0" "ARM*#0"} {
    if {[catch {targets -set -filter "name =~ \"$pat\""} err] == 0} {
        puts ">>> Found: $pat"
        set arm_found 1
        break
    }
}

if {!$arm_found} {
    puts ">>> ARM not found. Trying DAP init workaround..."
    # Select DAP and do another reset
    targets -set -filter {name =~ "DAP*" || name =~ "APU*"}
    catch {rst -system}
    after 5000
    puts ">>> Targets after 2nd reset:"
    targets
    # Try again
    targets -set -filter {name =~ "*Cortex*#0" || name =~ "*A9*#0"}
}

puts ">>> ARM selected. Init PS..."
catch {stop}
after 500

# Disable JTAG security to allow PS register access
catch {
    mwr 0xF8000008 0xDF0D
    mwr 0xF8000004 0x767B
}
after 200

source $ps_init
ps7_init
after 1000
ps7_post_config
after 1000
puts ">>> PS initialized."

# Re-program PL (ps7_init may have reset PL clocks)
puts ">>> Re-programming FPGA..."
targets -set -filter {name =~ "xc7z020"}
fpga -file $bit_file
after 2000

# Back to ARM
targets -set -filter {name =~ "*Cortex*#0" || name =~ "*A9*#0"}
after 500

puts ">>> Step 3: Download ELF..."
dow $elf_file
after 500

puts ">>> Step 4: Run! Check UART (COM15, 115200)..."
con

after 70000
puts ">>> Done."
disconnect
