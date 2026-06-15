# hw_test.tcl — Check JTAG connection
open_hw_manager
connect_hw_server
puts ">>> Hardware targets:"
foreach t [get_hw_targets] {
    puts "  Target: $t"
}
puts ">>> Done."
close_hw_manager
