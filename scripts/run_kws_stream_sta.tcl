# Streaming KWS independent-top FPGA OOC synthesis evidence.
# A completed run may have negative slack. No timing exception is manufactured.
if {$argc != 6 && $argc != 7} { error "usage: run_kws_stream_sta.tcl snapshot reports top part period filelist ?selected_profile?" }
lassign $argv snapshot_root report_dir top part period_ns filelist
set selected_profile 0
if {$argc == 7} {
  set selected_profile [lindex $argv 6]
  if {$selected_profile ni {0 1 2}} { error "invalid selected_profile" }
}
set snapshot_root [file normalize $snapshot_root]
set report_dir [file normalize $report_dir]
if {![regexp {^[A-Za-z_][A-Za-z_0-9]*$} $top]} { error "invalid top" }
if {![string is double -strict $period_ns] || $period_ns <= 0} { error "invalid period" }
file mkdir $report_dir
set metrics [open [file join $report_dir metrics.tsv] w]
proc metric {key value} {
  global metrics
  puts $metrics "$key\t[string map [list \n { } \r { } \t { }] $value]"
  flush $metrics
}
proc path_metrics {prefix paths} {
  if {![llength $paths]} { error "missing required timing path: $prefix" }
  set path [lindex $paths 0]
  foreach key {SLACK STARTPOINT_PIN ENDPOINT_PIN DATAPATH_DELAY LOGIC_LEVELS} suffix {slack_ns startpoint endpoint datapath_ns logic_levels} {
    metric ${prefix}_${suffix} [get_property $key $path]
  }
}
metric top $top
metric part $part
metric requested_period_ns $period_ns
metric stage post_synthesis_pre_place_estimate
metric tool_version [version -short]
metric initial_status running

proc run_measurement {} {
  global snapshot_root report_dir top part period_ns filelist selected_profile
  if {[version -short] ne "2021.1"} { error "this reproducible baseline requires Vivado 2021.1" }
  set_param general.maxThreads 1
  cd $report_dir
  set handle [open $filelist r]
  set sources [list]
  while {[gets $handle line] >= 0} {
    set line [string trim $line]
    if {$line eq ""} { continue }
    set source [file normalize [file join $snapshot_root $line]]
    if {![file isfile $source]} { error "missing frozen RTL: $line" }
    lappend sources $source
  }
  close $handle
  if {![llength $sources]} { error "empty RTL filelist" }
  read_verilog -sv $sources
  if {$selected_profile == 1} {
    # Vivado 2021.1 read_verilog -define requires compile-unit mode.
    # A fileset define applies consistently to every synthesis source instead.
    set_property verilog_define [list KWS_STREAM_PROFILE_SELECTED] [current_fileset]
  } elseif {$selected_profile == 2} {
    set_property verilog_define [list KWS_STREAM_PROFILE_LEGACY] [current_fileset]
  }
  set_property include_dirs [list $snapshot_root] [current_fileset]
  # Real, visible provisional boundary constraints. Include reset recovery and
  # removal; do not exempt reset, Macro outputs, or inconvenient long paths.
  set xdc [open [file join $report_dir provisional_boundary.xdc] w]
  puts $xdc "create_clock -name stream_clk -period $period_ns \[get_ports clk_i\]"
  puts $xdc {set_clock_uncertainty -setup 0.200 [get_clocks stream_clk]}
  puts $xdc {set_clock_uncertainty -hold 0.100 [get_clocks stream_clk]}
  puts $xdc {set stream_data_inputs [get_ports -filter {DIRECTION == IN && NAME != clk_i}]}
  puts $xdc {set_input_delay -clock [get_clocks stream_clk] -max 2.000 $stream_data_inputs}
  puts $xdc {set_input_delay -clock [get_clocks stream_clk] -min 0.200 $stream_data_inputs}
  puts $xdc {set_output_delay -clock [get_clocks stream_clk] -max 2.000 [all_outputs]}
  puts $xdc {set_output_delay -clock [get_clocks stream_clk] -min -0.200 [all_outputs]}
  close $xdc
  read_xdc [file join $report_dir provisional_boundary.xdc]
  synth_design -top $top -part $part -mode out_of_context -flatten_hierarchy rebuilt
  metric synthesis completed
  if {[llength [get_clocks]] != 1 || [llength [get_clocks -quiet stream_clk]] != 1} { error "expected one stream_clk" }
  set actual_period [get_property PERIOD [get_clocks stream_clk]]
  metric actual_period_ns $actual_period
  if {abs($actual_period - $period_ns) > 0.0001} { error "clock period mismatch" }
  write_checkpoint [file join $report_dir post_synth.dcp]
  write_xdc [file join $report_dir applied_constraints.xdc]
  report_utilization -file [file join $report_dir utilization.rpt]
  report_utilization -hierarchical -file [file join $report_dir utilization_hierarchical.rpt]
  report_clocks -file [file join $report_dir clocks.rpt]
  report_exceptions -file [file join $report_dir exceptions.rpt]
  check_timing -verbose -file [file join $report_dir check_timing.rpt]
  report_timing_summary -delay_type min_max -report_unconstrained -check_timing_verbose -max_paths 20 \
      -file [file join $report_dir timing_summary.rpt]
  report_high_fanout_nets -timing -load_types -file [file join $report_dir high_fanout.rpt]
  foreach kind {max min} label {setup hold} {
    report_timing -delay_type $kind -max_paths 40 -nworst 1 -input_pins \
        -file [file join $report_dir ${label}_paths.rpt]
    path_metrics $label [get_timing_paths -delay_type $kind -max_paths 1]
  }
  set launches [all_registers -output_pins]
  set captures [all_registers -data_pins]
  if {![llength $launches] || ![llength $captures]} { error "no sequential state" }
  foreach kind {max min} label {setup hold} {
    report_timing -delay_type $kind -from $launches -to $captures -max_paths 30 -nworst 1 -input_pins \
        -file [file join $report_dir register_${label}_paths.rpt]
    path_metrics register_${label} [get_timing_paths -delay_type $kind -from $launches -to $captures -max_paths 1]
  }
  set report [open [file join $report_dir timing_summary.rpt] r]
  set body [read $report]
  close $report
  set after_header 0
  set found 0
  foreach line [split $body \n] {
    if {[string first {WNS(ns)} $line] >= 0 && [string first {TNS(ns)} $line] >= 0} { set after_header 1; continue }
    if {!$after_header} { continue }
    set fields [regexp -all -inline {\S+} $line]
    if {[llength $fields] >= 8 && [string is double -strict [lindex $fields 0]]} {
      foreach key {wns_ns tns_ns setup_failing_endpoints setup_total_endpoints whs_ns ths_ns hold_failing_endpoints hold_total_endpoints} value [lrange $fields 0 7] {
        metric $key $value
      }
      set found 1
      break
    }
  }
  if {!$found} { error "missing design timing totals" }
  foreach pattern {LUT* FD* DSP48* RAMB* LD*} key {lut_primitives ff_primitives dsp_primitives bram_primitives latch_primitives} {
    metric $key [llength [get_cells -hierarchical -filter "REF_NAME =~ $pattern"]]
  }
  set blackboxes [llength [get_cells -hierarchical -filter {IS_BLACKBOX == 1}]]
  metric blackbox_cells $blackboxes
  if {$blackboxes} { error "unresolved RTL blackbox cells" }
  metric timing_closure not_claimed_pre_place_provisional_io
  metric status completed
  puts "KWS_STREAM_STA_COMPLETED top=$top (inspect slack and check_timing; no closure claim)"
}
if {[catch {run_measurement} message options]} {
  metric status failed
  metric error $message
  puts stderr "KWS_STREAM_STA_FAILED top=$top: $message"
  puts stderr [dict get $options -errorinfo]
  close $metrics
  exit 1
}
close $metrics
exit 0
