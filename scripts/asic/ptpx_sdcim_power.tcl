# =============================================================================
# Synopsys PrimePower / PrimeTime PX Gate-Level SAIF Power Signoff Script
# Evaluates SA-SDCIM & Full-Digital KWS NPU under 3 real acoustic workloads:
#   1) active_speech.saif  (continuous keyword utterances)
#   2) background.saif     (ambient noise rejection)
#   3) quiet_sleep.saif    (silence gating + PER CLOSED sleep)
#
# Usage:
#   setenv TARGET_LIB "/path/to/foundry_stdcell_tt.db"
#   setenv TIER_DIR   "build/asic_dc_sdcim_ablation/NPU_T3_SA_SDCIM_KPRN"
#   setenv TOP_NAME   "kws_npu_stream_sdcim_top"
#   setenv SAIF_FILE  "/path/to/active_speech.saif"
#   setenv STRIP_PATH "tb/u_dut"
#   pt_shell -f scripts/asic/ptpx_sdcim_power.tcl
# =============================================================================

set power_enable_analysis true
set power_analysis_mode averaged

set target_library $::env(TARGET_LIB)
set link_library   [concat "*" $target_library]
set tier_dir       $::env(TIER_DIR)
set top_name       $::env(TOP_NAME)
set saif_file      $::env(SAIF_FILE)
set strip_path     $::env(STRIP_PATH)

read_verilog [file join $tier_dir "${top_name}_netlist.v"]
current_design $top_name
link_design
read_sdc [file join $tier_dir "${top_name}.sdc"]

read_saif $saif_file -strip_path $strip_path
update_power

set out_tag [file rootname [file tail $saif_file]]
report_switching_activity -list_not_annotated > [file join $tier_dir "ptpx_${out_tag}_unannotated.rpt"]
report_power -hierarchy -levels 4 -nosplit    > [file join $tier_dir "ptpx_${out_tag}_power_hier.rpt"]
report_power -verbose                         > [file join $tier_dir "ptpx_${out_tag}_power_summary.rpt"]
puts "=== PTPX SAIF POWER DONE: $tier_dir ($out_tag) ==="
exit
