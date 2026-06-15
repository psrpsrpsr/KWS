# run_elf.tcl — Download ELF and run on PS (connect to existing hw_server)
set elf_file "E:/vivado_pj/KWS/kws_vitis_ws/kws_app/Debug/kws_app.elf"

puts ">>> Connecting to hw_server..."
connect -url TCP:127.0.0.1:3121

puts ">>> Targets:"
targets

# Select ARM core 0
targets -set -filter {name =~ "ARM*#0"}
puts ">>> Selected ARM core 0"

# Reset and download
rst -processor
after 500

puts ">>> Downloading ELF..."
dow $elf_file
after 500

puts ">>> Starting execution... Check UART (COM15, 115200)!"
con

# Wait 60s for execution
after 60000
puts ">>> Done."
disconnect
