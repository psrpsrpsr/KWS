# Run only through run_abi2_sta.py, against its immutable source snapshot.
# Vivado 2021.1 non-project, out-of-context, post-synthesis timing baseline.
# Arguments: snapshot_root report_dir top part period_ns threads
# A completed run is NOT timing closure; negative slack is deliberately kept.
if {$argc != 6} {
  error "usage: check_abi2_sta.tcl snapshot_root report_dir top part period_ns threads"
}
lassign $argv snapshot_root report_dir top part period_ns threads
set snapshot_root [file normalize $snapshot_root]
set report_dir [file normalize $report_dir]
if {$top ni {abi2_nfu_engine abi2_shared_postop abi2_execute_fabric abi2_kws_core}} {
  error "unsupported ABI2 baseline top: $top"
}
if {![string is double -strict $period_ns] || $period_ns <= 0} {
  error "period_ns must be positive"
}
if {![string is integer -strict $threads] || $threads < 1 || $threads > 8} {
  error "threads must be in 1..8 (default 1 protects concurrent work)"
}
file mkdir $report_dir
set metrics [open [file join $report_dir metrics.tsv] w]
proc metric {key value} {
  global metrics
  puts $metrics "$key\t[string map [list \n { } \r { } \t { }] $value]"
  flush $metrics
}
metric top $top
metric part $part
metric tool_version [version -short]
metric period_ns $period_ns
metric stage post_synthesis_estimate
metric boundary_budget provisional_input_max_2_min_0.2_output_max_2_min_minus0.2_ns
metric mcp_count 0
metric false_path_count 0
metric initial_status running

# Stage-4A reporting only: never constrain, prune, or filter launch sources.
# Keep literal D pins separate from CE pins so a bank of failing enables
# cannot hide arithmetic data paths. Other capture pins (e.g. DSP A/B/OPMODE)
# remain in both the complete collection and their own report collection.
proc report_nfu_acc_commit_captures {report_dir} {
  set inventory [open [file join $report_dir acc_commit_capture_pins.tsv] w]
  puts $inventory "group\tpin_class\tpin"
  if {[catch {
    set captures [all_registers -data_pins]
    foreach group {
      acc_candidate_data acc_candidate_metadata acc_commit_accumulator
      acc_commit_iteration acc_commit_state acc_commit_completion
    } patterns {
      {*acc_candidate_q*}
      {*acc_candidate_mask_q* *acc_candidate_spad_error_q*}
      {*accumulator_q*}
      {*tap_h_q* *tap_w_q* *reduction_index_q*}
      {*state_q*}
      {*completion_q* *produced_count_q*}
    } {
      set selected [list]
      set data_pins [list]
      set ce_pins [list]
      set other_pins [list]
      foreach pin $captures {
        foreach pattern $patterns {
          # Do not require a _reg suffix: arithmetic registers can be
          # absorbed into DSP primitives or replicated by synthesis.
          if {[string match $pattern $pin]} {
            lappend selected $pin
            set leaf [lindex [split $pin /] end]
            if {[regexp {^D(\[[0-9]+\])?$} $leaf]} {
              set pin_class data
              lappend data_pins $pin
            } elseif {[string match {CE*} $leaf]} {
              set pin_class ce
              lappend ce_pins $pin
            } else {
              set pin_class other
              lappend other_pins $pin
            }
            puts $inventory "$group\t$pin_class\t$pin"
            break
          }
        }
      }
      flush $inventory
      metric ${group}_capture_pin_count [llength $selected]
      if {![llength $selected]} {
        error "required stage-4A capture group missing: $group; inspect mapping/pruning"
      }
      foreach pin_class {all data ce other} subset \
          [list $selected $data_pins $ce_pins $other_pins] {
        set prefix $group
        if {$pin_class ne "all"} {
          set prefix ${group}_${pin_class}
          metric ${prefix}_capture_pin_count [llength $subset]
        }
        if {![llength $subset]} {
          # Missing CE pins can be legal after mapping. Do not claim timing
          # passed for an absent category or invent a zero slack for it.
          metric ${prefix}_coverage absent_after_mapping
          continue
        }
        foreach kind {max min} label {setup hold} slack_name {wns whs} {
          set worst [get_timing_paths -delay_type $kind -to $subset -max_paths 1]
          if {![llength $worst]} {
            error "no $label path for stage-4A $group/$pin_class capture pins"
          }
          set slack [get_property SLACK $worst]
          if {![string is double -strict $slack] ||
              [string match -nocase {*inf*} $slack] ||
              [string equal -nocase $slack nan]} {
            error "non-finite $label slack for stage-4A $group/$pin_class: $slack"
          }
          metric ${prefix}_${slack_name}_ns $slack
          metric ${prefix}_${label}_startpoint [get_property STARTPOINT_PIN $worst]
          metric ${prefix}_${label}_endpoint [get_property ENDPOINT_PIN $worst]
          report_timing -delay_type $kind -to $subset -max_paths 10 -nworst 1 \
              -input_pins -file [file join $report_dir ${prefix}_${label}_paths.rpt]
        }
        metric ${prefix}_coverage setup_hold_reported
      }
    }
  } message options]} {
    close $inventory
    return -options $options $message
  }
  close $inventory
}
# End stage-4A reporting helper.

# Stage-5A/5R/5S/5T post-op reporting. No launch restriction or timing exception:
# both parameter/data origins and arithmetic-to-enable paths must survive.
# Keep this separate from the NFU helper and call it only for the post-op top.
proc report_postop_pipeline_captures {report_dir} {
  set inventory [open [file join $report_dir postop_capture_pins.tsv] w]
  puts $inventory "group\tpin_class\tpin"
  if {[catch {
    set captures [all_registers -data_pins]
    # New metric keys are namespaced; the legacy block still emits its own
    # counts and read_metrics deliberately rejects duplicate keys.
    set legacy_capture_names [dict create \
        postop_commit commit \
        postop_pre_lut pre_lut \
        postop_arithmetic_error arithmetic_error \
        postop_saturation_count saturation_count]
    foreach group {
      postop_packet_storage postop_packet_base postop_packet_group
      postop_packet_offset postop_packet_contract postop_packet_index
      postop_common_shift postop_branch_delta
      postop_resadd_product postop_resadd_alignment
      postop_resadd_prefix_data postop_resadd_prefix_error
      postop_numerator_data postop_numerator_metadata
      postop_rne_prep_data postop_rne_prep_metadata
      postop_rne_round_data postop_rne_round_metadata
      postop_result_data postop_result_metadata
      postop_commit postop_pre_lut postop_arithmetic_error
      postop_saturation_count postop_control
    } patterns {
      {*packet_q*}
      {*packet_lane_base_q*}
      {*packet_group_q*}
      {*packet_offset_q*}
      {*packet_identity_bad_q* *packet_height_bad_q* *packet_channel_bad_q*}
      {*packet_index_bad_q*}
      {*common_shift_q*}
      {*branch_delta_q*}
      {*resadd_product_q*}
      {*resadd_term_q*}
      {*resadd_prefix01_q*}
      {*resadd_prefix_error_q*}
      {*num_candidate_q*}
      {*num_shift_q* *num_error_q*}
      {*rne_quotient_q*}
      {*rne_increment_q* *rne_prep_error_q*}
      {*rne_rounded_q*}
      {*rne_round_error_q*}
      {*result_candidate_q*}
      {*result_saturation_q* *result_error_q*}
      {*commit_q*}
      {*pre_lut_q*}
      {error_q* */error_q*}
      {*saturation_count_q*}
      {*state_q* *pending_lane_q* *current_lane_q*}
    } {
      set selected [list]
      set data_pins [list]
      set ce_pins [list]
      set other_pins [list]
      set member_counts [dict create]
      foreach pattern $patterns { dict set member_counts $pattern 0 }
      foreach pin $captures {
        set matched 0
        foreach pattern $patterns {
          # Do not require _reg: mapping can absorb registers into DSPs.
          # For error_q, match the basename explicitly so num_error_q and
          # result_error_q cannot make a missing architectural error look OK.
          if {[string match $pattern $pin]} {
            dict incr member_counts $pattern
            set matched 1
          }
        }
        if {!$matched} { continue }
        lappend selected $pin
        set leaf [lindex [split $pin /] end]
        if {[regexp {^D(\[[0-9]+\])?$} $leaf]} {
          set pin_class data
          lappend data_pins $pin
        } elseif {[string match {CE*} $leaf]} {
          set pin_class ce
          lappend ce_pins $pin
        } else {
          set pin_class other
          lappend other_pins $pin
        }
        puts $inventory "$group\t$pin_class\t$pin"
      }
      flush $inventory
      metric ${group}_capture_pin_count [llength $selected]
      # Counts for each named register family expose partial optimization of
      # combined metadata/control groups; zero is a review item, never a pass.
      set missing_members [list]
      set member_index 0
      foreach pattern $patterns {
        set count [dict get $member_counts $pattern]
        metric ${group}_member${member_index}_pattern $pattern
        metric ${group}_member${member_index}_capture_pin_count $count
        if {!$count} { lappend missing_members $pattern }
        incr member_index
      }
      # The two error_q patterns are alternative root/hierarchical spellings,
      # not two independent register families that must both be present.
      if {$group eq "postop_arithmetic_error" && [llength $selected]} {
        set missing_members [list]
      }
      foreach pin_class {all data ce other} subset \
          [list $selected $data_pins $ce_pins $other_pins] {
        set prefix $group
        if {$pin_class ne "all"} { set prefix ${group}_${pin_class} }
        set pin_file [open [file join $report_dir ${prefix}_capture_pins.txt] w]
        puts $pin_file [join [lsort $subset] \n]
        close $pin_file
        if {$pin_class ne "all"} {
          metric ${prefix}_capture_pin_count [llength $subset]
        }
        if {![llength $subset]} {
          metric ${prefix}_coverage absent_after_mapping
        }
      }
      if {![llength $selected] || [llength $missing_members]} {
        metric ${group}_coverage mapping_review_required
        metric ${group}_missing_members $missing_members
        error "required post-op capture group/family missing: $group ($missing_members); inspect mapping/merging explicitly before changing the collection"
      }
      foreach pin_class {all data ce other} subset \
          [list $selected $data_pins $ce_pins $other_pins] {
        set prefix $group
        if {$pin_class ne "all"} { set prefix ${group}_${pin_class} }
        # CE/other can legitimately disappear after mapping. Their explicit
        # inventory and absent_after_mapping metric above are not timing PASS.
        if {![llength $subset]} { continue }
        foreach kind {max min} label {setup hold} slack_name {wns whs} {
          set worst [get_timing_paths -delay_type $kind -to $subset -max_paths 1]
          if {![llength $worst]} {
            metric ${prefix}_coverage missing_${label}_path
            error "no $label path for post-op $group/$pin_class capture pins"
          }
          set slack [get_property SLACK $worst]
          if {![string is double -strict $slack] ||
              [string match -nocase {*inf*} $slack] ||
              [string equal -nocase $slack nan]} {
            metric ${prefix}_coverage nonfinite_${label}_slack
            error "non-finite $label slack for post-op $group/$pin_class: $slack"
          }
          metric ${prefix}_${slack_name}_ns $slack
          metric ${prefix}_${label}_startpoint [get_property STARTPOINT_PIN $worst]
          metric ${prefix}_${label}_endpoint [get_property ENDPOINT_PIN $worst]
          set path_file [file join $report_dir ${prefix}_${label}_paths.rpt]
          report_timing -delay_type $kind -to $subset -max_paths 10 -nworst 1 \
              -input_pins -file $path_file
          if {$pin_class eq "all" && $kind eq "max"} {
            # Every group keeps its namespaced capture alias. Only filenames,
            # never metric keys, are aliased to the four legacy report names.
            file copy -force $path_file \
                [file join $report_dir ${group}_capture_paths.rpt]
            if {[dict exists $legacy_capture_names $group]} {
              set legacy_name [dict get $legacy_capture_names $group]
              file copy -force $path_file \
                  [file join $report_dir ${legacy_name}_capture_paths.rpt]
            }
          }
        }
        metric ${prefix}_coverage setup_hold_reported
      }
    }
    metric postop_pipeline_capture_coverage required_groups_setup_hold_reported
  } message options]} {
    close $inventory
    return -options $options $message
  }
  close $inventory
}
# End stage-5A/5R/5S/5T post-op reporting helper.

proc report_resadd_final_boundary {report_dir} {
  # Supplemental FROM/TO reports, not exceptions or replacements for the
  # unrestricted numerator D/CE coverage above. Normal and RESADD arithmetic
  # share NUM; its worst paths alone can hide the final RESADD merge.
  set launches [list]
  set patterns {*resadd_prefix01_q* *resadd_term_q* *resadd_prefix_error_q*}
  set member_counts [dict create]
  foreach pattern $patterns { dict set member_counts $pattern 0 }
  foreach pin [all_registers -output_pins] {
    set matched 0
    foreach pattern $patterns {
      if {[string match $pattern $pin]} {
        dict incr member_counts $pattern
        set matched 1
      }
    }
    if {$matched} { lappend launches $pin }
  }
  metric postop_resadd_final_launch_pin_count [llength $launches]
  set member 0
  foreach pattern $patterns {
    set count [dict get $member_counts $pattern]
    metric postop_resadd_final_member${member}_pattern $pattern
    metric postop_resadd_final_member${member}_launch_pin_count $count
    if {!$count} { error "missing RESADD final-stage launch family: $pattern" }
    incr member
  }
  set handle [open [file join $report_dir postop_resadd_final_launch_pins.txt] w]
  puts $handle [join [lsort $launches] \n]
  close $handle
  foreach group {postop_resadd_final_numerator postop_resadd_final_error} \
      pattern {*num_candidate_q* *num_error_q*} {
    set captures [list]
    foreach pin [all_registers -data_pins] {
      set leaf [lindex [split $pin /] end]
      if {[string match $pattern $pin] && [regexp {^D(\[[0-9]+\])?$} $leaf]} {
        lappend captures $pin
      }
    }
    metric ${group}_capture_pin_count [llength $captures]
    metric ${group}_scope resadd_register_origins_to_shared_NUM_data_pins_only
    if {![llength $captures]} { error "missing RESADD final capture: $group" }
    set handle [open [file join $report_dir ${group}_capture_pins.txt] w]
    puts $handle [join [lsort $captures] \n]
    close $handle
    foreach kind {max min} label {setup hold} slack_name {wns whs} {
      set worst [get_timing_paths -from $launches -to $captures -delay_type $kind -max_paths 1]
      if {![llength $worst]} { error "missing $group $label path" }
      set slack [get_property SLACK $worst]
      if {![string is double -strict $slack] ||
          [string match -nocase {*inf*} $slack] || [string equal -nocase $slack nan]} {
        error "nonfinite $group $label slack"
      }
      metric ${group}_${slack_name}_ns $slack
      metric ${group}_${label}_startpoint [get_property STARTPOINT_PIN $worst]
      metric ${group}_${label}_endpoint [get_property ENDPOINT_PIN $worst]
      report_timing -from $launches -to $captures -delay_type $kind -max_paths 10 -nworst 1 \
          -input_pins -file [file join $report_dir ${group}_${label}_paths.rpt]
    }
    metric ${group}_coverage setup_hold_reported
  }
}

proc report_packet_check_dispatch {report_dir} {
  # Supplemental registered-check flags -> architectural state/error D/CE.
  # All-origin control/error capture reports above remain authoritative too.
  set patterns {*packet_identity_bad_q* *packet_height_bad_q* *packet_channel_bad_q* *packet_index_bad_q*}
  set launches [list]
  set member 0
  foreach pattern $patterns {
    set family [list]
    foreach pin [all_registers -output_pins] {
      if {[string match $pattern $pin]} { lappend family $pin }
    }
    metric postop_packet_dispatch_member${member}_pattern $pattern
    metric postop_packet_dispatch_member${member}_launch_pin_count [llength $family]
    if {![llength $family]} { error "missing packet-check flag family: $pattern" }
    set launches [concat $launches $family]
    incr member
  }
  set launches [lsort -unique $launches]
  metric postop_packet_dispatch_launch_pin_count [llength $launches]
  set handle [open [file join $report_dir postop_packet_dispatch_launch_pins.txt] w]
  puts $handle [join $launches \n]
  close $handle
  foreach group {postop_packet_dispatch_state postop_packet_dispatch_error} patterns {
    {*state_q*}
    {error_q* */error_q*}
  } {
    set selected [list]
    set data_pins [list]
    set ce_pins [list]
    foreach pin [all_registers -data_pins] {
      set matched 0
      foreach pattern $patterns {
        if {[string match $pattern $pin]} { set matched 1 }
      }
      if {!$matched} { continue }
      set leaf [lindex [split $pin /] end]
      if {[regexp {^D(\[[0-9]+\])?$} $leaf]} {
        lappend data_pins $pin
        lappend selected $pin
      } elseif {[string match {CE*} $leaf]} {
        lappend ce_pins $pin
        lappend selected $pin
      } else { error "unexpected packet-check dispatch capture: $pin" }
    }
    if {![llength $selected]} { error "missing packet dispatch destination: $group" }
    foreach pin_class {all data ce} captures [list $selected $data_pins $ce_pins] {
      set prefix $group
      if {$pin_class ne "all"} { set prefix ${group}_${pin_class} }
      metric ${prefix}_capture_pin_count [llength $captures]
      set handle [open [file join $report_dir ${prefix}_capture_pins.txt] w]
      puts $handle [join [lsort $captures] \n]
      close $handle
      if {![llength $captures]} {
        metric ${prefix}_coverage absent_after_mapping
        continue
      }
      foreach kind {max min} label {setup hold} slack_name {wns whs} {
        set worst [get_timing_paths -from $launches -to $captures -delay_type $kind -max_paths 1]
        if {![llength $worst]} {
          if {$pin_class eq "all"} { error "no packet flags reach $group/$label" }
          metric ${prefix}_${label}_coverage no_flag_origin_path
          # e.g. state CE may depend on occupancy, not packet legality.
          continue
        }
        set slack [get_property SLACK $worst]
        if {![string is double -strict $slack] ||
            [string match -nocase {*inf*} $slack] || [string equal -nocase $slack nan]} {
          error "nonfinite packet dispatch slack: $prefix/$label"
        }
        metric ${prefix}_${slack_name}_ns $slack
        metric ${prefix}_${label}_coverage reported
        metric ${prefix}_${label}_startpoint [get_property STARTPOINT_PIN $worst]
        metric ${prefix}_${label}_endpoint [get_property ENDPOINT_PIN $worst]
        report_timing -from $launches -to $captures -delay_type $kind -max_paths 10 -nworst 1 \
            -input_pins -file [file join $report_dir ${prefix}_${label}_paths.rpt]
      }
    }
  }
}

proc run_baseline {} {
  global snapshot_root report_dir top part period_ns threads
  set_param general.maxThreads $threads
  cd $report_dir
  set filelist [open [file join $snapshot_root rtl v1 abi2 files.f] r]
  set rtl_sources [list]
  while {[gets $filelist line] >= 0} {
    set line [string trim $line]
    if {$line eq "" || [string match {#*} $line]} { continue }
    set path [file normalize [file join $snapshot_root $line]]
    # The Python runner also validates and hashes every input before execution.
    if {![file isfile $path]} { error "missing frozen source: $path" }
    lappend rtl_sources $path
  }
  close $filelist
  read_verilog -sv $rtl_sources
  set ::abi2_sta_period_ns $period_ns
  read_xdc [file join $snapshot_root constraints abi2_100mhz_ooc.xdc]
  synth_design -top $top -mode out_of_context -part $part -flatten_hierarchy rebuilt
  metric synthesis completed
  set actual_clocks [get_clocks]
  if {[llength $actual_clocks] != 1 || [llength [get_clocks -quiet abi2_clk]] != 1} {
    error "expected exactly one constrained abi2_clk"
  }
  set actual_period [get_property PERIOD [get_clocks abi2_clk]]
  metric actual_clock_period_ns $actual_period
  if {abs($actual_period - $period_ns) > 0.0001} {
    error "applied clock period differs from requested period"
  }
  write_checkpoint [file join $report_dir post_synth.dcp]
  write_xdc [file join $report_dir applied_constraints.xdc]
  report_utilization -file [file join $report_dir utilization.rpt]
  report_utilization -hierarchical -file [file join $report_dir utilization_hierarchical.rpt]
  report_clocks -file [file join $report_dir clocks.rpt]
  report_exceptions -file [file join $report_dir exceptions.rpt]
  check_timing -verbose -file [file join $report_dir check_timing.rpt]
  report_timing_summary -delay_type min_max -report_unconstrained \
      -check_timing_verbose -max_paths 20 \
      -file [file join $report_dir timing_summary.rpt]
  report_timing -delay_type max -max_paths 30 -nworst 1 -input_pins \
      -file [file join $report_dir setup_paths.rpt]
  report_timing -delay_type min -max_paths 20 -nworst 1 -input_pins \
      -file [file join $report_dir hold_paths.rpt]
  report_high_fanout_nets -timing -load_types \
      -file [file join $report_dir high_fanout.rpt]

  # Distinguish internal datapaths from provisional OOC I/O budgets.
  # Stage-2A/2B focus: keep SPAD/cache endpoints, pipeline cuts and induction
  # visible even when an unrelated packet/SSN path becomes the global worst.
  if {$top eq "abi2_nfu_engine"} {
    set spad_ports [get_ports -quiet {spad_rd_addr_o*}]
    metric spad_address_port_count [llength $spad_ports]
    if {![llength $spad_ports]} { error "NFU SPAD address ports missing" }
    report_timing -delay_type max -to $spad_ports -max_paths 10 -nworst 1 \
        -file [file join $report_dir spad_address_paths.rpt]
    metric spad_address_wns_ns [get_property SLACK \
        [get_timing_paths -delay_type max -to $spad_ports -max_paths 1]]
    # Packed struct names contain literal brackets: do not use an ambiguous
    # get_ports glob. All four 11-bit parameter fields must remain visible.
    set ssn_param_ports [list]
    foreach port [get_ports -quiet -filter {DIRECTION == OUT}] {
      if {[regexp {^packet_o\[param_index\]\[[0-3]\]\[(10|[0-9])\]$} [get_property NAME $port]]} {
        lappend ssn_param_ports $port
      }
    }
    metric ssn_param_port_count [llength $ssn_param_ports]
    if {[llength $ssn_param_ports] != 44} {
      error "expected all 44 NFU parameter output bits; inspect query/pruning"
    }
    set ssn_port_file [open [file join $report_dir ssn_param_ports.txt] w]
    puts $ssn_port_file [join [lsort $ssn_param_ports] \n]
    close $ssn_port_file
    foreach kind {max min} label {setup hold} metric_name {wns whs} {
      set paths [get_timing_paths -delay_type $kind -to $ssn_param_ports -max_paths 44 -nworst 1]
      metric ssn_param_output_${label}_path_count [llength $paths]
      if {[llength $paths] != 44} { error "incomplete NFU parameter output $label coverage" }
      report_timing -delay_type $kind -to $ssn_param_ports -max_paths 44 -nworst 1 \
          -input_pins -file [file join $report_dir ssn_param_output_${label}_paths.rpt]
      set worst [lindex $paths 0]
      metric ssn_param_output_${metric_name}_ns [get_property SLACK $worst]
      metric ssn_param_output_${label}_startpoint [get_property STARTPOINT_PIN $worst]
      metric ssn_param_output_${label}_endpoint [get_property ENDPOINT_PIN $worst]
    }
    # Include product registers absorbed into DSPs (names need not end _reg).
    set ssn_pin_file [open [file join $report_dir ssn_capture_pins.tsv] w]
    foreach group {agu_coord agu_product agu_sum cache_enable agu_setup agu_recurrence agu_iteration ssn_config ssn_group ssn_offset ssn_lane_base ssn_param_index} patterns {
      {*agu_h_q* *agu_w_q* *agu_first_w_q* *agu_tap_index_q* *agu_h_stride_q* *request_buffer_q* *request_lanes_q*}
      {*agu_h_product_q* *agu_w_product_q* *agu_first_w_product_q* *agu_weight_product_q* *agu_destination_product_q*}
      {*request_addr_q* *destination_addr_q* *resadd_spatial_addr_q* *dw_padding_q* *weight_window_valid_q* *weight_read_row_q* *weight_byte_offset_q* *weight_cross_row_q*}
      {*dw_weight_rows_q_reg*/EN*}
      {*setup_* *dilation_q* *pad_h_q* *pad_w_q* *source_groups_q* *destination_groups_q* *source_w_stride_q* *dw_h_step_q* *dw_w_step_q*}
      {*agu_h_q* *agu_w_q* *agu_h_product_q* *agu_w_product_q* *agu_weight_product_q* *request_addr_q* *request_buffer_q*}
      {*tap_h_q* *tap_w_q* *reduction_index_q* *resadd_branch_q*}
      {*ssn_param_base_q* *ssn_per_channel_q*}
      {*ssn_group_q*}
      {*ssn_offset_q* *ssn_channel_base_q*}
      {*ssn_lane_base_q*}
      {*ssn_param_index_q*}
    } {
      set selected [list]
      foreach pin [all_registers -data_pins] {
        foreach pattern $patterns {
          if {[string match $pattern $pin]} { lappend selected $pin; break }
        }
      }
      metric ${group}_capture_pin_count [llength $selected]
      if {[string match {ssn_*} $group] && ![llength $selected]} {
        error "required SSN capture group missing: $group; inspect synthesis mapping"
      }
      if {[llength $selected]} {
        report_timing -delay_type max -to $selected -max_paths 10 -nworst 1 \
            -file [file join $report_dir ${group}_capture_paths.rpt]
        metric ${group}_wns_ns [get_property SLACK \
            [get_timing_paths -delay_type max -to $selected -max_paths 1]]
        if {[string match {ssn_*} $group]} {
          foreach pin [lsort $selected] { puts $ssn_pin_file "$group\t$pin" }
          foreach kind {max min} label {setup hold} metric_name {wns whs} {
            set worst [get_timing_paths -delay_type $kind -to $selected -max_paths 1]
            if {![llength $worst]} { error "no $label path for required $group capture group" }
            if {$kind eq "min"} {
              metric ${group}_${metric_name}_ns [get_property SLACK $worst]
              report_timing -delay_type min -to $selected -max_paths 10 -nworst 1 \
                  -input_pins -file [file join $report_dir ${group}_hold_paths.rpt]
            }
            metric ${group}_${label}_startpoint [get_property STARTPOINT_PIN $worst]
            metric ${group}_${label}_endpoint [get_property ENDPOINT_PIN $worst]
          }
        }
      }
    }
    close $ssn_pin_file
    report_nfu_acc_commit_captures $report_dir
  }
  set launches [all_registers -output_pins]
  set captures [all_registers -data_pins]
  if {[llength $launches] && [llength $captures]} {
    report_timing -delay_type max -from $launches -to $captures \
        -max_paths 30 -nworst 1 -input_pins \
        -file [file join $report_dir register_setup_paths.rpt]
    set worst [get_timing_paths -delay_type max -from $launches -to $captures -max_paths 1]
    if {[llength $worst]} {
      metric register_wns_ns [get_property SLACK $worst]
      metric register_startpoint [get_property STARTPOINT_PIN $worst]
      metric register_endpoint [get_property ENDPOINT_PIN $worst]
    }
    # Keep NFU/post-op visible even if another core block owns global WNS.
    # Launches are unrestricted here so integrated RAM/fabric paths survive.
    foreach instance {u_nfu u_postop} {
      set selected [list]
      foreach pin $captures {
        if {[string match "*/$instance/*" $pin] || [string match "$instance/*" $pin]} {
          lappend selected $pin
        }
      }
      metric ${instance}_capture_pin_count [llength $selected]
      if {$top in {abi2_execute_fabric abi2_kws_core} && ![llength $selected]} {
        error "integrated $instance capture pins missing; investigate hierarchy/pruning"
      }
      if {[llength $selected]} {
        report_timing -delay_type max -to $selected -max_paths 20 -nworst 1 \
            -input_pins -file [file join $report_dir ${instance}_capture_paths.rpt]
      }
    }
    # The first 30 global paths can all terminate at different bits of one
    # statistics counter. Inspect functional outputs/error paths separately.
    foreach group {accumulator commit pre_lut arithmetic_error saturation_count} \
            pattern {*accumulator_q_reg* *commit_q_reg* *pre_lut_q_reg* *error_q_reg* *saturation_count_q_reg*} {
      set selected [list]
      foreach pin $captures {
        if {[string match $pattern $pin]} { lappend selected $pin }
      }
      metric ${group}_capture_pin_count [llength $selected]
      if {[llength $selected]} {
        report_timing -delay_type max -to $selected -max_paths 10 -nworst 1 \
            -input_pins -file [file join $report_dir ${group}_capture_paths.rpt]
      }
    }
    # Separate freshly captured data/parameter paths from command-static scale
    # controls. A configuration-origin worst path alone cannot justify MCP.
    foreach group {resadd_data normal_parameters acc_packet weight_cache} \
            pattern {*resadd_branch*_q_reg* *lane_record_q_reg* *packet_q_reg* {*dw_weight_rows_q* *weight_cache_rdata_q* *dw_lane_weight_q*}} {
      set selected [list]
      foreach pin $launches {
        foreach match_pattern $pattern {
          if {[string match $match_pattern $pin]} { lappend selected $pin; break }
        }
      }
      metric ${group}_launch_pin_count [llength $selected]
      if {[llength $selected]} {
        report_timing -delay_type max -from $selected -to $captures \
            -max_paths 10 -nworst 1 -input_pins \
            -file [file join $report_dir ${group}_launch_paths.rpt]
      }
    }
  }
  if {$top eq "abi2_shared_postop"} {
    # Run outside the optional legacy register-report block: an empty capture
    # collection must fail the required post-op checks, not skip them entirely.
    report_postop_pipeline_captures $report_dir
    report_resadd_final_boundary $report_dir
    report_packet_check_dispatch $report_dir
  }
  foreach kind {max min} label {setup hold} {
    set worst [get_timing_paths -delay_type $kind -max_paths 1]
    if {![llength $worst]} { error "no $label timing paths; baseline is not valid" }
    metric ${label}_worst_slack_ns [get_property SLACK $worst]
    metric ${label}_startpoint [get_property STARTPOINT_PIN $worst]
    metric ${label}_endpoint [get_property ENDPOINT_PIN $worst]
  }
  # Use Vivado's complete design summary for totals; do not sum a truncated
  # get_timing_paths sample and call that TNS/THS.
  set report [open [file join $report_dir timing_summary.rpt] r]
  set summary [read $report]
  close $report
  set after_header 0
  set found_totals 0
  foreach line [split $summary \n] {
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
      set found_totals 1
      break
    }
  }
  if {!$found_totals} { error "missing numeric design timing summary" }
  foreach pattern {LUT* FD* DSP48* RAMB* LD*} key {lut_primitives ff_primitives dsp_primitives bram_primitives latch_primitives} {
    metric $key [llength [get_cells -hierarchical -filter "REF_NAME =~ $pattern"]]
  }
  metric blackbox_cells [llength [get_cells -hierarchical -filter {IS_BLACKBOX == 1}]]
  # Detailed coverage remains mandatory to review even if WNS is positive.
  metric timing_closure not_claimed_pre_place_provisional_io
  metric status completed
  puts "ABI2_STA_BASELINE_COMPLETED top=$top (inspect slack/coverage; not signoff)"
}

if {[catch {run_baseline} message options]} {
  metric status failed
  metric error $message
  puts stderr "ABI2_STA_BASELINE_FAILED top=$top: $message"
  puts stderr [dict get $options -errorinfo]
  close $metrics
  exit 1
}
close $metrics
exit 0
