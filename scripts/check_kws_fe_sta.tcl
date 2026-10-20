# Frozen FE-only Vivado 2021.1 post-synthesis OOC exploratory timing.
# Execution completion does not imply timing closure; keep negative slack.
if {$argc != 8} {
  error "usage: check_kws_fe_sta.tcl snapshot reports top part period threads filelist generic_selector; received argc=$argc argv=$argv"
}
lassign $argv snapshot_root report_dir top part period_ns threads filelist generic_selector
set snapshot_root [file normalize $snapshot_root]
set report_dir [file normalize $report_dir]
if {$top ni {kws_fe_mul32 kws_fe_rne_sat kws_fe_local_top kws_fe_axi_top kws_fe_axil_top kws_fe_axi_stream_top kws_fe_axil_stream_top kws_fe_sample_store kws_fe_pcm_ring}} {
  error "unsupported FE top: $top"
}
if {$generic_selector ni {none stream_pcm_on} || ($generic_selector ne "none" && $top ne "kws_fe_local_top")} {
  error "unsupported FE generic selector/top pair: $generic_selector / $top"
}
set generic none
if {$generic_selector eq "stream_pcm_on"} { set generic STREAM_PCM=1 }
if {![string is double -strict $period_ns] || $period_ns <= 0} { error "invalid period" }
if {$threads != 1} { error "FE exploratory runs use exactly one synthesis thread" }
file mkdir $report_dir
set metrics [open [file join $report_dir metrics.tsv] w]
proc metric {key value} {
  global metrics
  puts $metrics "$key\t[string map [list \n { } \r { } \t { }] $value]"
  flush $metrics
}
metric top $top
metric generic $generic
metric generic_selector $generic_selector
metric part $part
metric tool_version [version -short]
metric period_ns $period_ns
metric stage post_synthesis_estimate
metric boundary_budget provisional_input_max_2_min_0.2_output_max_2_min_minus0.2_ns
metric mcp_count 0
metric false_path_count 0
metric initial_status running

proc path_metrics {prefix paths} {
  if {![llength $paths]} { error "no required timing paths: $prefix" }
  set path [lindex $paths 0]
  foreach key {SLACK STARTPOINT_PIN ENDPOINT_PIN DATAPATH_DELAY LOGIC_LEVELS} suffix {slack_ns startpoint endpoint datapath_delay_ns logic_levels} {
    metric ${prefix}_${suffix} [get_property $key $path]
  }
}

proc run_baseline {} {
  global snapshot_root report_dir top part period_ns threads filelist generic
  if {[version -short] ne "2021.1"} { error "required Vivado 2021.1" }
  set_param general.maxThreads $threads
  cd $report_dir
  set source_file [open $filelist r]
  set sources [list]
  while {[gets $source_file line] >= 0} {
    set line [string trim $line]
    if {$line eq ""} { continue }
    set path [file normalize [file join $snapshot_root $line]]
    if {![file isfile $path]} { error "missing frozen source: $line" }
    lappend sources $path
  }
  close $source_file
  if {![llength $sources]} { error "empty source filelist" }
  read_verilog -sv $sources
  # Vivado 2021.1 read_verilog has no -include_dirs option. The in-memory
  # non-project source fileset provides the include search path at synthesis.
  set_property include_dirs [list $snapshot_root] [current_fileset]
  set ::fe_sta_period_ns $period_ns
  read_xdc [file join $snapshot_root constraints kws_fe_100mhz_ooc.xdc]
  if {$generic eq "none"} {
    synth_design -top $top -mode out_of_context -part $part -flatten_hierarchy rebuilt
  } else {
    synth_design -top $top -generic $generic -mode out_of_context -part $part -flatten_hierarchy rebuilt
  }
  metric synthesis completed
  if {[llength [get_clocks]] != 1 || [llength [get_clocks -quiet fe_clk]] != 1} {
    error "expected exactly one FE clock"
  }
  set actual_period [get_property PERIOD [get_clocks fe_clk]]
  metric actual_clock_period_ns $actual_period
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
  report_timing -delay_type max -max_paths 40 -nworst 1 -input_pins \
      -file [file join $report_dir setup_paths.rpt]
  report_timing -delay_type min -max_paths 20 -nworst 1 -input_pins \
      -file [file join $report_dir hold_paths.rpt]
  report_high_fanout_nets -timing -load_types -file [file join $report_dir high_fanout.rpt]
  foreach kind {max min} label {setup hold} {
    path_metrics $label [get_timing_paths -delay_type $kind -max_paths 1]
  }

  set launches [all_registers -output_pins]
  set captures [all_registers -data_pins]
  if {![llength $launches] || ![llength $captures]} { error "no sequential state" }
  foreach kind {max min} label {setup hold} {
    set paths [get_timing_paths -delay_type $kind -from $launches -to $captures -max_paths 1]
    path_metrics register_${label} $paths
    report_timing -delay_type $kind -from $launches -to $captures -max_paths 30 -nworst 1 \
        -input_pins -file [file join $report_dir register_${label}_paths.rpt]
  }

  # Unrestricted launch points into separate FE functional destinations. These
  # are reports, not timing exceptions. Include CE pins as well as data pins.
  set inventory [open [file join $report_dir capture_groups.tsv] w]
  puts $inventory "group\tpin_class\tpin"
  foreach group {window fft energy log sequencer transport csr mul_product mul_reduce mul_sign rne_shift rne_round rne_output} patterns {
    {*window_op/*}
    {*fft/*}
    {*energy_op/*}
    {*log_op/*}
    {*seq/*}
    {*transport/*}
    {*csr/*}
    {*p00_q* *p01_q* *p10_q* *p11_q*}
    {*magnitude_q*}
    {*product_o*}
    {*quotient_q* *remainder_q* *half_q*}
    {*rounded_q*}
    {*value_o* *saturated_o*}
  } {
    set selected [list]
    set data_pins [list]
    set ce_pins [list]
    foreach pin $captures {
      foreach pattern $patterns {
        if {[string match $pattern $pin]} {
          lappend selected $pin
          set leaf [lindex [split $pin /] end]
          if {[regexp {^D(\[[0-9]+\])?$} $leaf]} {
            set pin_class data
            lappend data_pins $pin
          } elseif {[string match {CE*} $leaf]} {
            set pin_class ce
            lappend ce_pins $pin
          } else { set pin_class other }
          puts $inventory "$group\t$pin_class\t$pin"
          break
        }
      }
    }
    metric ${group}_capture_pin_count [llength $selected]
    metric ${group}_data_pin_count [llength $data_pins]
    metric ${group}_ce_pin_count [llength $ce_pins]
    foreach pin_class {all data ce} pins [list $selected $data_pins $ce_pins] {
      if {![llength $pins]} { continue }
      foreach kind {max min} label {setup hold} {
        set paths [get_timing_paths -delay_type $kind -to $pins -max_paths 1]
        if {![llength $paths]} {
          metric ${group}_${pin_class}_${label}_coverage no_path
          continue
        }
        path_metrics ${group}_${pin_class}_${label} $paths
        report_timing -delay_type $kind -to $pins -max_paths 5 -nworst 1 -input_pins \
            -file [file join $report_dir ${group}_${pin_class}_${label}_paths.rpt]
      }
    }
  }
  close $inventory

  set report [open [file join $report_dir timing_summary.rpt] r]
  set text [read $report]
  close $report
  set after_header 0
  set found 0
  foreach line [split $text \n] {
    if {[string first {WNS(ns)} $line] >= 0 && [string first {TNS(ns)} $line] >= 0} {
      set after_header 1
      continue
    }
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
  if {!$found} { error "missing complete design timing totals" }
  foreach pattern {LUT* FD* DSP48* RAMB* LD*} key {lut_primitives ff_primitives dsp_primitives bram_primitives latch_primitives} {
    metric $key [llength [get_cells -hierarchical -filter "REF_NAME =~ $pattern"]]
  }
  set blackboxes [llength [get_cells -hierarchical -filter {IS_BLACKBOX == 1}]]
  metric blackbox_cells $blackboxes
  if {$blackboxes} { error "unresolved blackbox cells in FE baseline" }
  metric timing_closure not_claimed_pre_place_provisional_io
  metric status completed
  puts "KWS_FE_STA_COMPLETED top=$top (inspect slack/coverage; not signoff)"
}

if {[catch {run_baseline} message options]} {
  metric status failed
  metric error $message
  puts stderr "KWS_FE_STA_FAILED top=$top: $message"
  puts stderr [dict get $options -errorinfo]
  close $metrics
  exit 1
}
close $metrics
exit 0
