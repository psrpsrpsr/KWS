# =============================================================================
# Synopsys Design Compiler (DC) ASIC Standard-Cell Synthesis Ablation Script
# Target: SA-SDCIM Core (4-tier + Latch-SCM) & Full-Digital KWS Streaming NPU
#
# Usage (on Linux ASIC server with target foundry standard-cell library):
#   setenv TARGET_LIB "/path/to/foundry_stdcell_tt.db"
#   setenv LINK_LIB   "* $TARGET_LIB dw_foundation.sldb"
#   setenv CLK_PERIOD 40.0   ;# 25 MHz (or 10.0 for 100 MHz standalone core)
#   dc_shell-t -f scripts/asic/dc_sdcim_ablation.tcl
# =============================================================================

set ROOT [file normalize [file join [file dirname [info script]] .. ..]]
set OUT_ROOT [file join $ROOT build asic_dc_sdcim_ablation]
file mkdir $OUT_ROOT

if {[info exists ::env(TARGET_LIB)]} {
  set target_library $::env(TARGET_LIB)
} else {
  puts "ERROR: Please set TARGET_LIB environment variable to foundry .db path."
  exit 1
}
if {[info exists ::env(LINK_LIB)]} {
  set link_library $::env(LINK_LIB)
} else {
  set link_library [concat "*" $target_library "dw_foundation.sldb"]
}

set CLK_PERIOD_CORE [expr {[info exists ::env(CLK_PERIOD_CORE)] ? $::env(CLK_PERIOD_CORE) : 10.0}]
set CLK_PERIOD_NPU  [expr {[info exists ::env(CLK_PERIOD_NPU)]  ? $::env(CLK_PERIOD_NPU)  : 40.0}]

set CORE_SRCS [list \
  "$ROOT/generated/hw/kws_macro_profile_pkg.sv" \
  "$ROOT/rtl/kws/compute/abi2_sdcim_icg.sv" \
  "$ROOT/rtl/kws/compute/abi2_sdcim_csa42_tree.sv" \
  "$ROOT/rtl/kws/compute/abi2_sdcim_core.sv" \
]

set NPU_SRCS [list \
  "$ROOT/generated/abi2/kws_npu_abi2_pkg.sv" \
  "$ROOT/generated/hw/kws_macro_profile_pkg.sv" \
  "$ROOT/rtl/kws/compute/abi2_runtime_pkg.sv" \
  "$ROOT/rtl/kws/compute/abi2_desc_decode.sv" \
  "$ROOT/rtl/kws/compute/abi2_desc_to_runtime.sv" \
  "$ROOT/rtl/kws/compute/abi2_param_record_decode.sv" \
  "$ROOT/rtl/kws/compute/abi2_param_program_reader.sv" \
  "$ROOT/rtl/kws/compute/abi2_program_preflight.sv" \
  "$ROOT/rtl/kws/compute/abi2_model_mem.sv" \
  "$ROOT/rtl/kws/compute/abi2_mac4_acc32.sv" \
  "$ROOT/rtl/kws/compute/abi2_nfu_engine.sv" \
  "$ROOT/rtl/kws/compute/abi2_cim_dense_engine.sv" \
  "$ROOT/rtl/kws/compute/abi2_output_math.sv" \
  "$ROOT/rtl/kws/compute/abi2_postop_lane.sv" \
  "$ROOT/rtl/kws/compute/abi2_shared_postop.sv" \
  "$ROOT/rtl/kws/compute/abi2_spad_commit.sv" \
  "$ROOT/rtl/kws/compute/abi2_copy_engine.sv" \
  "$ROOT/rtl/kws/compute/abi2_execute_fabric.sv" \
  "$ROOT/rtl/kws/compute/abi2_sdcim_icg.sv" \
  "$ROOT/rtl/kws/compute/abi2_sdcim_csa42_tree.sv" \
  "$ROOT/rtl/kws/compute/abi2_sdcim_core.sv" \
  "$ROOT/rtl/kws/stream/kws_stream_state_store.sv" \
  "$ROOT/rtl/kws/stream/kws_stream_ctrl.sv" \
  "$ROOT/rtl/kws/stream/kws_npu_stream_top.sv" \
  "$ROOT/rtl/kws/stream/kws_npu_stream_sdcim_top.sv" \
]

proc run_dc_tier {tier_name top srcs params clk_period out_root root_dir} {
  set rdir [file join $out_root $tier_name]
  file mkdir $rdir
  remove_design -all
  define_design_lib WORK -path [file join $rdir work]
  set_app_var search_path [concat $search_path $root_dir]
  set_app_var hdlin_enable_rtldrc_info true
  set_app_var power_cg_auto_identify true

  # Automatic fine-grained ICG insertion for clock-gated DFF-SCM and control regs
  set_clock_gating_style -sequential_cell latch \
    -positive_edge_logic integrated \
    -control_point before \
    -minimum_bitwidth 4 \
    -max_fanout 64

  analyze -format sverilog -lib WORK $srcs
  elaborate $top -lib WORK -parameters $params
  current_design $top
  link
  uniquify

  create_clock -name clk_i -period $clk_period [get_ports clk_i]
  set_clock_uncertainty [expr {$clk_period * 0.03}] [get_clocks clk_i]
  set_input_delay  [expr {$clk_period * 0.15}] -clock clk_i [remove_from_collection [all_inputs] [get_ports {clk_i rst_ni}]]
  set_output_delay [expr {$clk_period * 0.15}] -clock clk_i [all_outputs]
  set_false_path -from [get_ports rst_ni]

  # Enable clock gating during compile_ultra
  compile_ultra -gate_clock -no_autoungroup

  report_area -hierarchy -nosplit            > [file join $rdir area.rpt]
  report_timing -max_paths 10 -delay_type max > [file join $rdir timing_setup.rpt]
  report_timing -max_paths 10 -delay_type min > [file join $rdir timing_hold.rpt]
  report_clock_gating -gated -ungated        > [file join $rdir clock_gating.rpt]
  report_power -hierarchy                    > [file join $rdir power_default.rpt]
  report_qor                                 > [file join $rdir qor.rpt]

  write -format verilog -hierarchy -output [file join $rdir "${top}_netlist.v"]
  write -format ddc     -hierarchy -output [file join $rdir "${top}.ddc"]
  write_sdc -nosplit                       [file join $rdir "${top}.sdc"]
  puts "=== DC PASS: $tier_name ==="
}

# Standalone compute-core 4-tier ASIC ablation (includes DFF-SCM vs Latch-SCM!)
run_dc_tier "CORE_T0_BASELINE_PAR"  "abi2_sdcim_core" $CORE_SRCS "ARCH_BASELINE_PAR=1,SPARSE_OPT_EN=0,USE_LATCH_SCM=0,PERF_COUNTERS_EN=0" $CLK_PERIOD_CORE $OUT_ROOT $ROOT
run_dc_tier "CORE_T1_SDCIM_FOLD"    "abi2_sdcim_core" $CORE_SRCS "ARCH_BASELINE_PAR=0,SPARSE_OPT_EN=0,USE_LATCH_SCM=0,PERF_COUNTERS_EN=0" $CLK_PERIOD_CORE $OUT_ROOT $ROOT
run_dc_tier "CORE_T2_SA_SDCIM_DFF"  "abi2_sdcim_core" $CORE_SRCS "ARCH_BASELINE_PAR=0,SPARSE_OPT_EN=1,USE_LATCH_SCM=0,PERF_COUNTERS_EN=0" $CLK_PERIOD_CORE $OUT_ROOT $ROOT
run_dc_tier "CORE_T2_SA_SDCIM_LTCH" "abi2_sdcim_core" $CORE_SRCS "ARCH_BASELINE_PAR=0,SPARSE_OPT_EN=1,USE_LATCH_SCM=1,PERF_COUNTERS_EN=0" $CLK_PERIOD_CORE $OUT_ROOT $ROOT

# Full-digital zero-blackbox KWS streaming NPU (25 MHz)
run_dc_tier "NPU_T0_BASELINE_PAR"   "kws_npu_stream_sdcim_top" $NPU_SRCS "ARCH_BASELINE_PAR=1,SPARSE_OPT_EN=0,USE_LATCH_SCM=0,K_PRUNE_PROG=0,PERF_COUNTERS_EN=0" $CLK_PERIOD_NPU $OUT_ROOT $ROOT
run_dc_tier "NPU_T3_SA_SDCIM_KPRN"  "kws_npu_stream_sdcim_top" $NPU_SRCS "ARCH_BASELINE_PAR=0,SPARSE_OPT_EN=1,USE_LATCH_SCM=0,K_PRUNE_PROG=1,PERF_COUNTERS_EN=0" $CLK_PERIOD_NPU $OUT_ROOT $ROOT
run_dc_tier "NPU_T4_SA_LATCH_KPRN"  "kws_npu_stream_sdcim_top" $NPU_SRCS "ARCH_BASELINE_PAR=0,SPARSE_OPT_EN=1,USE_LATCH_SCM=1,K_PRUNE_PROG=1,PERF_COUNTERS_EN=0" $CLK_PERIOD_NPU $OUT_ROOT $ROOT

exit
