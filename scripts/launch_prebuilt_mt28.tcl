# launch_prebuilt_mt28.tcl - deploy one verified MT28 release image with XSCT.
#
# Intended for an extracted release package, where prebuilt_mt28/ is a sibling
# of KWS_serial/. Only named MT28 modes are accepted, so a historical TJ image
# cannot be selected by this launcher.
#
#   xsct launch_prebuilt_mt28.tcl test
#   xsct launch_prebuilt_mt28.tcl provision
#   xsct launch_prebuilt_mt28.tcl kws_read

if {$argc != 1} {
    error "Usage: xsct launch_prebuilt_mt28.tcl test|provision|kws_read"
}
set mode [string tolower [lindex $argv 0]]
if {$mode ni {test provision kws_read}} {
    error "Invalid mode '$mode'; allowed: test, provision, kws_read"
}

set script_dir [file dirname [file normalize [info script]]]
set release_root [file normalize [file join $script_dir .. ..]]
set payload_dir [file join $release_root prebuilt_mt28 $mode]

switch -- $mode {
    test {
        set bit_file [file join $payload_dir mt28_test_top_wrapper.bit]
        set elf_file [file join $payload_dir mt28_test_app.elf]
        puts ">>> TEST: probe is non-destructive; the UART phrase erases sector 1."
    }
    provision {
        set bit_file [file join $payload_dir mt28_provision_top_wrapper.bit]
        set elf_file [file join $payload_dir mt28_provision_app.elf]
        puts ">>> PROVISION: the UART phrase authorizes erase/program of sectors 1..8."
    }
    kws_read {
        set bit_file [file join $payload_dir kws_mt28_top_wrapper.bit]
        set elf_file [file join $payload_dir kws_mt28_kws_app.elf]
        puts ">>> KWS_READ: DQ is input-only; this image cannot program or erase."
    }
}
set psinit_file [file join $payload_dir ps7_init.tcl]

foreach {label path} [list BITSTREAM $bit_file ELF $elf_file PS_INIT $psinit_file] {
    if {![file isfile $path]} {
        error "$label file is missing: $path"
    }
}

puts ">>> Connect the UART at 115200 8-N-1 before continuing."
connect
puts ">>> JTAG targets:"
targets

puts ">>> Programming PL: $bit_file"
targets -set -filter {name =~ "xc7z*"}
fpga -file $bit_file
after 1000

puts ">>> Selecting Cortex-A9 #0 and initializing PS/DDR..."
targets -set -filter {name =~ "*Cortex-A9*#0" || name =~ "ARM*#0"}
rst -processor
after 500
source $psinit_file
ps7_init
ps7_post_config
after 500

puts ">>> Downloading ELF: $elf_file"
dow $elf_file
after 300
puts ">>> Starting $mode; follow QUICK_START_MT28.md and watch the UART."
con
