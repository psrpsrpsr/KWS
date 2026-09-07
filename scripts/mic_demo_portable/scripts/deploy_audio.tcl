# Portable AC7020 live-microphone KWS deployment.
# All payload paths are resolved relative to this script.

set script_dir [file dirname [file normalize [info script]]]
set package_dir [file dirname $script_dir]
set bit_file   [file join $package_dir payload kws_top_wrapper.bit]
set elf_file   [file join $package_dir payload kws_audio_app.elf]
set psinit_file [file join $package_dir payload ps7_init.tcl]

foreach {label path} [list BITSTREAM $bit_file ELF $elf_file PS_INIT $psinit_file] {
    if {![file isfile $path]} {
        error "$label file is missing: $path"
    }
}

if {[lsearch -exact $argv "--check"] >= 0} {
    puts "Portable deploy script check passed."
    puts "  BIT:     $bit_file ([file size $bit_file] bytes)"
    puts "  ELF:     $elf_file ([file size $elf_file] bytes)"
    puts "  PS init: $psinit_file ([file size $psinit_file] bytes)"
    exit 0
}

puts ">>> Connecting to the local Xilinx hardware server..."
connect
puts ">>> JTAG targets:"
targets

puts ">>> Programming the AC7020 PL..."
targets -set -filter {name =~ "xc7z*"}
fpga -file $bit_file
puts ">>> Bitstream programmed."

puts ">>> Selecting Cortex-A9 core 0 and initializing PS/DDR..."
targets -set -filter {name =~ "*Cortex-A9*#0" || name =~ "ARM*#0"}
rst -processor
after 300
source $psinit_file
ps7_init
ps7_post_config
puts ">>> PS/DDR initialization complete."

puts ">>> Downloading the live-microphone KWS application..."
dow $elf_file
after 300
puts ">>> Starting the application..."
con
after 500
puts ">>> Deployment complete; the application is running."
