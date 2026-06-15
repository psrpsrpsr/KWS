# Use Vivado hw_manager instead of xsct to scan
open_hw_manager
connect_hw_server
puts ">>> Hardware targets:"
foreach t [get_hw_targets] {
    puts "  Target: $t"
    open_hw_target $t
    foreach d [get_hw_devices] {
        puts "    Device: $d"
    }
    close_hw_target
}
puts ">>> Done."
close_hw_manager
