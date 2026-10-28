`timescale 1ns/1ps

// Shared finite/CAF1 streaming execution core. Derived from the finite core.
// Exactly one execute fabric, preflight engine and model-memory instance.
//
// The external configuration boundary is intentionally protocol-neutral.  An
// AXI-Lite/APB adapter may translate register accesses into the descriptor and
// START ports below without entering the compute clocking contract.  Likewise,
// the two 64-bit streams are the payload side of the future AXI DMA wrapper.
// Model contents have no RTL initialization path: software/test infrastructure
// must fill the four weight banks, four parameter banks and LUT explicitly.
//
// Runtime order is fixed and fail-closed:
//   atomic program snapshot -> full preflight -> W101xH40xC1 input load
//   -> 69 descriptor execution -> two-beat/12-logit output -> completion/IRQ.
// Dense CONV2D/PWCONV/FC descriptors can only enter abi2_execute_fabric's
// Macro-CIM route.  There is no digital dense fallback in this hierarchy.
module abi2_kws_dual_core (
  input  logic                                      clk_i,
  input  logic                                      rst_ni,
  input  logic                                      flush_i,

  // Inactive descriptor-bank access and atomic publication.
  input  logic                                      desc_cfg_req_valid_i,
  output logic                                      desc_cfg_req_ready_o,
  input  logic                                      desc_cfg_req_write_i,
  input  abi2_runtime_pkg::abi2_desc_index_t        desc_cfg_index_i,
  input  logic [1:0]                                desc_cfg_word_index_i,
  input  logic [31:0]                               desc_cfg_wdata_i,
  input  logic [3:0]                                desc_cfg_wstrb_i,
  output logic                                      desc_cfg_rsp_valid_o,
  input  logic                                      desc_cfg_rsp_ready_i,
  output logic [31:0]                               desc_cfg_rsp_rdata_o,
  output logic                                      desc_cfg_rsp_error_o,
  input  logic                                      desc_staging_clear_valid_i,
  output logic                                      desc_staging_clear_ready_o,
  input  logic                                      desc_commit_valid_i,
  output logic                                      desc_commit_ready_o,
  input  abi2_runtime_pkg::abi2_desc_index_t        desc_commit_count_i,
  input  logic [31:0]                               desc_commit_program_id_i,
  input  logic [31:0]                               desc_commit_model_id_i,
  input  logic [7:0]                                desc_commit_profile_i,
  output logic                                      desc_commit_rsp_valid_o,
  input  logic                                      desc_commit_rsp_ready_i,
  output logic                                      desc_commit_rsp_error_o,
  output logic [3:0]                                desc_commit_rsp_detail_o,

  // Published model-image metadata.  These fields must describe the bytes
  // loaded through the physical SRAM loader ports below.
  input  logic                                      model_image_valid_i,
  input  logic [31:0]                               model_id_i,
  input  logic [7:0]                                model_numeric_profile_i,
  input  logic [11:0]                               model_parameter_used_records_i,
  input  logic [12:0]                               model_lut_used_bytes_i,

  input  logic                                      weight_load_valid_i,
  output logic                                      weight_load_ready_o,
  input  logic [1:0]                                weight_load_bank_i,
  input  logic [8:0]                                weight_load_row_i,
  input  logic [31:0]                               weight_load_data_i,
  input  logic [3:0]                                weight_load_strb_i,
  output logic                                      weight_load_commit_o,
  input  logic                                      parameter_load_valid_i,
  output logic                                      parameter_load_ready_o,
  input  logic [1:0]                                parameter_load_bank_i,
  input  logic [8:0]                                parameter_load_row_i,
  input  logic [127:0]                              parameter_load_data_i,
  output logic                                      parameter_load_commit_o,
  input  logic                                      lut_load_valid_i,
  output logic                                      lut_load_ready_o,
  input  logic [11:0]                               lut_load_addr_i,
  input  logic [7:0]                                lut_load_data_i,
  output logic                                      lut_load_commit_o,
  output logic                                      lut_load_bounds_error_o,

  // One job at a time.  soft_abort_i produces an ABORTED completion after all
  // accepted child transactions drain; flush_i is immediate hard recovery.
  input  logic                                      start_valid_i,
  output logic                                      start_ready_o,
  input  abi2_runtime_pkg::abi2_job_id_t            start_job_id_i,
  input  logic                                      soft_abort_i,
  output logic                                      busy_o,
  output logic [3:0]                                phase_o,

  input  logic                                      input_valid_i,
  output logic                                      input_ready_o,
  input  logic [63:0]                               input_data_i,
  input  logic [7:0]                                input_keep_i,
  input  logic                                      input_last_i,
  output logic                                      output_valid_o,
  input  logic                                      output_ready_i,
  output logic [63:0]                               output_data_o,
  output logic [7:0]                                output_keep_o,
  output logic                                      output_last_o,

  output logic                                      completion_valid_o,
  input  logic                                      completion_ready_i,
  output logic                                      completion_success_o,
  output abi2_runtime_pkg::abi2_job_id_t            completion_job_id_o,
  output abi2_runtime_pkg::abi2_runtime_error_t     completion_error_o,
  output logic                                      completion_final_src_role_is_b_o,
  output abi2_runtime_pkg::abi2_desc_index_t        completion_retired_descriptors_o,
  output abi2_runtime_pkg::abi2_desc_index_t        completion_cim_descriptors_o,
  output abi2_runtime_pkg::abi2_desc_index_t        completion_nfu_descriptors_o,
  output abi2_runtime_pkg::abi2_desc_index_t        completion_barriers_o,
  output abi2_runtime_pkg::abi2_desc_index_t        completion_swaps_o,
  output logic                                      irq_o,

  // Transaction-level observation point used by deterministic tensor
  // signoff.  It reports accepted execution writes, before the one-cycle SPAD
  // commit response; any rejected write subsequently fails the job.
  output logic                                      trace_exec_write_valid_o,
  output abi2_runtime_pkg::abi2_desc_index_t        trace_descriptor_index_o,
  output kws_npu_abi2_pkg::abi2_buffer_e            trace_buffer_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0]
                                                     trace_lane_valid_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][12:0]
                                                     trace_addr_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][7:0]
                                                     trace_data_o,

  // N64/M8/R18/ACC24 physical Macro-CIM boundary.
  output logic                                      macro_cim_en_o,
  output logic [kws_macro_profile_pkg::COMPUTE_ROW_W-1:0]                                macro_cim_row_addr_o,
  output logic [kws_macro_profile_pkg::XIN_WIDTH-1:0]                              macro_xin_o,
  output logic                                      macro_wsignd_cfg_o,
  output logic [7:0]                                macro_reuse_count_cfg_o,
  input  logic                                      macro_compute_ready_i,
  input  logic [kws_macro_profile_pkg::ACC_OUT_WIDTH-1:0]                              macro_acc_out_i,
  input  logic                                      macro_acc_valid_i,
  output logic                                      macro_global_rw_en_o,
  output logic                                      macro_global_rw_mode_o,
  output logic [kws_macro_profile_pkg::GLOBAL_ADDR_W-1:0]                                macro_global_row_addr_o,
  output logic [kws_macro_profile_pkg::GLOBAL_DATA_W-1:0]                              macro_global_wdata_o,
  output logic [kws_macro_profile_pkg::GLOBAL_BWEN_W-1:0]                               macro_global_bwen_o,
  input  logic                                      macro_global_ready_i,
  input  logic                                      macro_global_done_i,
  input  logic                                      macro_err_valid_i,
  input  logic [3:0]                                macro_err_code_i,

  // Continuous mode shares the finite execution fabric and all model banks.
  input logic stream_start_valid_i,output logic stream_start_ready_o,input logic [31:0] stream_session_id_i,
  input logic stream_model_ready_i,input logic [255:0] stream_model_image_sha256_i,
  input logic stream_stop_i,stream_abort_i,output logic stream_busy_o,output logic [5:0] stream_phase_o,
  output logic stream_done_valid_o,input logic stream_done_ready_i,output logic [7:0] stream_status_o,
  output logic [31:0] stream_session_id_o,stream_frames_committed_o,stream_decisions_o,stream_max_frame_cycles_o,
  input logic stream_input_valid_i,output logic stream_input_ready_o,input logic [63:0] stream_input_data_i,
  input logic stream_input_last_i,input logic [31:0] stream_input_frame_i,
  output logic stream_output_valid_o,input logic stream_output_ready_i,output logic [63:0] stream_output_data_o,
  output logic stream_output_last_o,output logic [31:0] stream_output_window_end_o,
  output logic stream_output_startup_context_o,
  output logic stream_trace_write_o,output logic [31:0] stream_trace_frame_o,output logic [6:0] stream_trace_node_o,
  output logic [3:0] stream_trace_lanes_o,output logic [3:0][12:0] stream_trace_addr_o,
  output logic [3:0][7:0] stream_trace_data_o,output logic stream_trace_frame_commit_o,
  output logic [31:0] stream_saturation_count_o,stream_macro_program_count_o,stream_macro_compute_count_o
);
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  `include "rtl/kws/stream/kws_stream_profile.svh"
  logic stream_owner, stream_available, sc_start_ready, sc_busy;
  logic finite_descriptor_commit_allow;
  logic sc_pf_valid,sc_pf_ready,sc_pf_result_valid,sc_pf_result_ready,sc_pf_approved,sc_pf_busy,sc_cancel;
  logic sc_pf_dreq,sc_pf_drdy,sc_pf_drsp,sc_pf_drsp_ready;
  abi2_desc_index_t sc_pf_dindex;
  logic [127:0] sc_pf_draw;
  logic sc_pf_preq,sc_pf_prdy,sc_pf_prsp,sc_pf_prsp_ready;
  logic [10:0] sc_pf_pindex;
  logic sc_cmd_valid,sc_cmd_ready,sc_retire_valid,sc_retire_ready,sc_execute_busy,sc_execute_quiescent;
  abi2_op_command_t sc_cmd;
  abi2_stream_context_t sc_stream_context;
  abi2_engine_completion_t sc_retire;
  logic sc_io_wr_valid,sc_io_wr_ready,sc_io_wr_commit,sc_io_wr_error;
  logic [3:0] sc_io_wr_lanes;
  logic [3:0][12:0] sc_io_wr_addr,sc_io_rd_addr;
  logic [3:0][7:0] sc_io_wr_data;
  logic sc_io_rd_valid,sc_io_rd_ready,sc_io_rd_rsp_valid,sc_io_rd_rsp_ready;
  logic sc_f_rd_valid,sc_f_rd_ready,sc_f_rd_rsp_valid,sc_f_rd_rsp_ready;
  logic sc_f_wr_valid,sc_f_wr_ready,sc_f_wr_commit,sc_f_wr_error;
  logic [3:0] sc_f_rd_lanes,sc_f_wr_lanes;
  logic [3:0][12:0] sc_f_rd_addr,sc_f_wr_addr;
  logic [3:0][7:0] sc_f_wr_data;
  abi2_buffer_e sc_f_rd_buffer,sc_f_wr_buffer;
  logic sc_f_role;
  logic sc_s_rd_valid,sc_s_rd_ready,sc_s_rsp_valid,sc_s_rsp_ready,sc_s_rsp_error;
  logic [3:0] sc_s_rd_lanes,sc_s_rsp_lanes,sc_s_wr_lanes;
  logic [3:0][12:0] sc_s_rd_addr,sc_s_wr_addr;
  logic [3:0][7:0] sc_s_rsp_data,sc_s_wr_data;
  logic sc_s_wr_valid,sc_s_wr_ready,sc_s_wr_commit,sc_s_wr_error,sc_use_fabric;
  logic sc_wreq,sc_wrdy,sc_wrsp,sc_wrsp_ready;
  logic [8:0] sc_wrow;
  logic [127:0] sc_wdata;
  logic sc_f_preq,sc_f_prdy,sc_f_prsp,sc_f_prsp_ready;
  abi2_param_index_t sc_f_pindex;
  logic sc_m_preq,sc_m_prdy,sc_m_prsp,sc_m_prsp_ready;
  logic [10:0] sc_m_pindex;
  logic [127:0] sc_m_pdata;
  logic sc_lreq,sc_lrdy,sc_lrsp,sc_lrsp_ready,sc_lerror;
  logic [11:0] sc_laddr;
  logic [7:0] sc_ldata;
  logic sc_pf_owner,sc_model_locked;


  localparam logic [3:0] PHASE_PREFLIGHT_START = 4'd1;
  localparam logic [3:0] PHASE_PREFLIGHT_WAIT  = 4'd2;
  localparam logic [3:0] PHASE_INPUT_START     = 4'd3;
  localparam logic [3:0] PHASE_INPUT_WAIT      = 4'd4;
  localparam logic [3:0] PHASE_EXEC_START      = 4'd5;
  localparam logic [3:0] PHASE_EXEC_WAIT       = 4'd6;
  localparam logic [3:0] PHASE_OUTPUT_START    = 4'd7;
  localparam logic [3:0] PHASE_OUTPUT_WAIT     = 4'd8;

  logic child_flush;
  logic descriptor_commit_allow;
  logic active_switch_allow_unused;
  logic model_load_locked;
  logic controller_start_valid;
  logic controller_start_ready;
  logic store_commit_valid;
  logic store_commit_ready;
  logic store_commit_rsp_valid;
  logic store_commit_rsp_ready;
  logic store_commit_rsp_error;
  logic [3:0] store_commit_rsp_detail;
  logic rejected_commit_rsp_q;

  logic active_program_valid;
  logic active_descriptor_bank;
  abi2_desc_index_t active_descriptor_count;
  logic [31:0] active_program_id;
  logic [31:0] active_model_id;
  logic [7:0] active_profile;
  logic [31:0] active_generation;

  logic descriptor_exec_req_valid;
  logic descriptor_exec_req_ready;
  abi2_desc_index_t descriptor_exec_req_index;
  logic descriptor_exec_rsp_valid;
  logic descriptor_exec_rsp_ready;
  abi2_descriptor_raw_t descriptor_exec_rsp_raw;
  logic descriptor_exec_rsp_error;

  logic preflight_start_valid;
  logic preflight_start_ready;
  abi2_desc_index_t preflight_start_count;
  logic [11:0] preflight_start_param_used;
  logic [12:0] preflight_start_lut_used;
  logic preflight_result_valid;
  logic preflight_result_ready;
  logic preflight_result_approved;
  logic [7:0] preflight_error_class;
  logic [7:0] preflight_error_detail;
  logic [7:0] preflight_record_error_detail_unused;
  abi2_desc_index_t preflight_first_descriptor;
  logic [10:0] preflight_first_record_unused;
  logic [7:0] preflight_first_body_unused;
  abi2_desc_index_t preflight_validated_unused;
  logic [15:0] preflight_records_read_unused;
  abi2_desc_index_t preflight_cim_unused;
  abi2_desc_index_t preflight_nfu_unused;
  abi2_desc_index_t preflight_barrier_unused;
  abi2_desc_index_t preflight_swap_unused;
  abi2_desc_index_t preflight_last_count_unused;
  abi2_desc_index_t preflight_last_index_unused;
  logic preflight_busy;
  logic preflight_desc_req_valid;
  logic preflight_desc_req_ready;
  abi2_desc_index_t preflight_desc_req_index;
  logic preflight_desc_rsp_valid;
  logic preflight_desc_rsp_ready;
  logic preflight_param_req_valid;
  logic preflight_param_req_ready;
  logic [10:0] preflight_param_req_index;
  logic preflight_param_rsp_valid;
  logic preflight_param_rsp_ready;
  abi2_runtime_error_t preflight_runtime_error;

  logic input_start_valid;
  logic input_start_ready;
  abi2_job_id_t input_job_id;
  abi2_desc_index_t input_op_tag;
  abi2_desc_index_t input_descriptor_index;
  logic input_src_role_is_b;
  abi2_buffer_e input_target_sel;
  abi2_spad_addr_t input_base;
  abi2_width_t input_width;
  abi2_height_t input_height;
  abi2_channel_t input_channels;
  logic input_done_valid;
  logic input_done_ready;
  abi2_engine_completion_t input_done;

  logic sequencer_start_valid;
  logic sequencer_start_ready;
  logic sequencer_start_valid_to_sequencer;
  logic sequencer_start_ready_to_controller;
  abi2_job_id_t sequencer_job_id;
  abi2_desc_index_t sequencer_descriptor_count;
  logic sequencer_initial_role;
  logic sequencer_result_valid;
  logic sequencer_result_ready;
  logic sequencer_result_success;
  abi2_runtime_error_t sequencer_result_error;
  abi2_desc_index_t sequencer_retired;
  abi2_desc_index_t sequencer_cim;
  abi2_desc_index_t sequencer_nfu;
  abi2_desc_index_t sequencer_barriers;
  abi2_desc_index_t sequencer_swaps;
  logic sequencer_role;
  logic sequencer_busy;
  logic sequencer_desc_req_valid;
  logic sequencer_desc_req_ready;
  abi2_desc_index_t sequencer_desc_req_index;
  logic sequencer_desc_rsp_valid;
  logic sequencer_desc_rsp_ready;
  logic sequencer_command_valid;
  logic sequencer_command_ready;
  abi2_op_command_t sequencer_command;
  logic fabric_retire_valid;
  logic fabric_retire_ready;
  abi2_engine_completion_t fabric_retire;
  logic fabric_quiescent;

  logic output_start_valid;
  logic output_start_ready;
  abi2_job_id_t output_job_id;
  abi2_desc_index_t output_op_tag;
  abi2_desc_index_t output_descriptor_index;
  logic output_src_role_is_b;
  abi2_buffer_e output_source_sel;
  abi2_spad_addr_t output_base;
  logic output_done_valid;
  logic output_done_ready;
  abi2_engine_completion_t output_done;

  logic job_descriptor_bank_unused;
  abi2_desc_index_t job_descriptor_count;
  logic [31:0] job_generation_unused;
  logic [31:0] job_program_id_unused;
  logic [31:0] job_model_id_unused;
  logic [7:0] job_profile_unused;
  logic [11:0] job_param_used_unused;
  logic [12:0] job_lut_used_unused;
  abi2_job_id_t job_id_unused;

  // Runtime model-memory channels.
  logic model_weight_req_valid;
  logic model_weight_req_ready;
  logic [8:0] model_weight_req_row;
  logic model_weight_rsp_valid;
  logic model_weight_rsp_ready;
  logic [127:0] model_weight_rsp_data;
  logic model_parameter_req_valid;
  logic model_parameter_req_ready;
  logic [10:0] model_parameter_req_index;
  logic model_parameter_rsp_valid;
  logic model_parameter_rsp_ready;
  logic [127:0] model_parameter_rsp_data;
  logic model_lut_req_valid;
  logic model_lut_req_ready;
  logic [11:0] model_lut_req_addr;
  logic model_lut_rsp_valid;
  logic model_lut_rsp_ready;
  logic [7:0] model_lut_rsp_data;
  logic model_lut_rsp_error;

  logic fabric_weight_req_valid;
  logic fabric_weight_req_ready;
  logic [8:0] fabric_weight_req_row;
  logic fabric_weight_rsp_valid;
  logic fabric_weight_rsp_ready;
  logic fabric_parameter_req_valid;
  logic fabric_parameter_req_ready;
  abi2_param_index_t fabric_parameter_req_index;
  logic fabric_parameter_rsp_valid;
  logic fabric_parameter_rsp_ready;
  logic fabric_lut_req_valid;
  logic fabric_lut_req_ready;
  logic [11:0] fabric_lut_req_addr;
  logic fabric_lut_rsp_valid;
  logic fabric_lut_rsp_ready;
  logic fabric_busy;
  logic [31:0] fabric_saturation_unused;
  logic [31:0] fabric_macro_program_unused;
  logic [31:0] fabric_macro_compute_unused;

  // Child SPAD channels and single-port arbitration.
  logic input_spad_role;
  logic input_spad_wr_valid;
  logic input_spad_wr_ready;
  abi2_buffer_e input_spad_wr_buffer;
  logic [SPAD_BANK_COUNT-1:0] input_spad_wr_lanes;
  abi2_spad_addr_t [SPAD_BANK_COUNT-1:0] input_spad_wr_addr;
  logic [SPAD_BANK_COUNT-1:0][7:0] input_spad_wr_data;

  logic fabric_spad_role;
  logic fabric_spad_rd_valid;
  logic fabric_spad_rd_ready;
  abi2_buffer_e fabric_spad_rd_buffer;
  logic [SPAD_BANK_COUNT-1:0] fabric_spad_rd_lanes;
  logic [SPAD_BANK_COUNT-1:0][12:0] fabric_spad_rd_addr;
  logic fabric_spad_rd_rsp_valid;
  logic fabric_spad_rd_rsp_ready;
  logic fabric_spad_wr_valid;
  logic fabric_spad_wr_ready;
  abi2_buffer_e fabric_spad_wr_buffer;
  logic [SPAD_BANK_COUNT-1:0] fabric_spad_wr_lanes;
  logic [SPAD_BANK_COUNT-1:0][12:0] fabric_spad_wr_addr;
  logic [SPAD_BANK_COUNT-1:0][7:0] fabric_spad_wr_data;

  logic output_spad_role;
  logic output_spad_rd_valid;
  logic output_spad_rd_ready;
  abi2_buffer_e output_spad_rd_buffer;
  logic [SPAD_BANK_COUNT-1:0] output_spad_rd_lanes;
  abi2_spad_addr_t [SPAD_BANK_COUNT-1:0] output_spad_rd_addr;
  logic output_spad_rd_rsp_valid;
  logic output_spad_rd_rsp_ready;

  logic spad_role;
  logic spad_rd_valid;
  logic spad_rd_ready;
  abi2_buffer_e spad_rd_buffer;
  logic [SPAD_BANK_COUNT-1:0] spad_rd_lanes;
  logic [SPAD_BANK_COUNT-1:0][12:0] spad_rd_addr;
  logic spad_rd_rsp_valid;
  logic spad_rd_rsp_ready;
  logic [SPAD_BANK_COUNT-1:0] spad_rd_rsp_lanes;
  logic [SPAD_BANK_COUNT-1:0][7:0] spad_rd_rsp_data;
  logic spad_rd_rsp_error;
  logic spad_wr_valid;
  logic spad_wr_ready;
  abi2_buffer_e spad_wr_buffer;
  logic [SPAD_BANK_COUNT-1:0] spad_wr_lanes;
  logic [SPAD_BANK_COUNT-1:0][12:0] spad_wr_addr;
  logic [SPAD_BANK_COUNT-1:0][7:0] spad_wr_data;
  logic spad_wr_commit;
  logic spad_wr_error;
  logic spad_bounds_error_unused;

  logic owner_preflight;
  logic owner_input;
  logic phase_execute;
  logic owner_execute;
  logic owner_output;
  logic bound_model_image_valid;
  abi2_desc_index_t trace_descriptor_q;

  assign owner_preflight = stream_owner ? (sc_pf_valid || preflight_busy) : (phase_o == PHASE_PREFLIGHT_START) ||
                           (phase_o == PHASE_PREFLIGHT_WAIT);
  assign owner_input = (phase_o == PHASE_INPUT_START) ||
                       (phase_o == PHASE_INPUT_WAIT);
  assign phase_execute = (phase_o == PHASE_EXEC_START) ||
                         (phase_o == PHASE_EXEC_WAIT);
  // Fabric keeps ownership after a controller abort/flush until every request
  // accepted by SRAM/SPAD/Macro has drained.  This is also part of the START
  // interlock below, so a new job cannot consume a stale response.
  assign owner_execute = phase_execute || fabric_busy || (stream_owner && sc_cmd_valid);
  assign owner_output = (phase_o == PHASE_OUTPUT_START) ||
                        (phase_o == PHASE_OUTPUT_WAIT);
  assign bound_model_image_valid = model_image_valid_i &&
      (active_model_id == model_id_i) &&
      (active_profile == model_numeric_profile_i);
  // A descriptor COMMIT scan may change the published active bank.  Do not
  // let START snapshot it until the store again advertises its idle request
  // state.  A simultaneous new COMMIT request is still resolved atomically by
  // descriptor_commit_allow (START wins and that COMMIT returns NOT_ALLOW).
  assign controller_start_valid = start_valid_i && !stream_owner && store_commit_ready &&
                                  !store_commit_rsp_valid &&
                                  !rejected_commit_rsp_q;
  assign start_ready_o = controller_start_ready && !stream_owner && store_commit_ready &&
                         !store_commit_rsp_valid &&
                         !rejected_commit_rsp_q;

  // The sequencer itself can be idle before a soft-aborted execute fabric has
  // drained.  Cross-gating its START contract makes fabric quiescence a real
  // child-idle condition for both controller START and ABORT_DRAIN.
  assign sequencer_start_valid_to_sequencer = sequencer_start_valid &&
                                               fabric_quiescent;
  assign sequencer_start_ready_to_controller = sequencer_start_ready &&
                                                fabric_quiescent;

  // A disallowed COMMIT receives an immediate held error response without
  // presenting its VALID to descriptor_store.  Consequently a CPU holding a
  // COMMIT request while inference is active cannot back-pressure the store's
  // independent execution read port and deadlock the descriptor walk.
  assign store_commit_valid = desc_commit_valid_i &&
                              descriptor_commit_allow &&
                              !rejected_commit_rsp_q;
  assign desc_commit_ready_o = rejected_commit_rsp_q ? 1'b0 :
      (descriptor_commit_allow ? store_commit_ready : 1'b1);
  assign desc_commit_rsp_valid_o = rejected_commit_rsp_q ||
                                   store_commit_rsp_valid;
  assign desc_commit_rsp_error_o = rejected_commit_rsp_q ? 1'b1 :
                                   store_commit_rsp_error;
  assign desc_commit_rsp_detail_o = rejected_commit_rsp_q ? 4'h1 :
                                    store_commit_rsp_detail;
  assign store_commit_rsp_ready = !rejected_commit_rsp_q &&
                                  desc_commit_rsp_ready_i;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rejected_commit_rsp_q <= 1'b0;
    end else if (flush_i) begin
      rejected_commit_rsp_q <= 1'b0;
    end else begin
      if (rejected_commit_rsp_q && desc_commit_rsp_ready_i)
        rejected_commit_rsp_q <= 1'b0;
      if (desc_commit_valid_i && desc_commit_ready_o &&
          !descriptor_commit_allow)
        rejected_commit_rsp_q <= 1'b1;
    end
  end

  always_comb begin
    preflight_runtime_error = '0;
    preflight_runtime_error.error_class =
        abi2_runtime_error_class_e'(preflight_error_class);
    preflight_runtime_error.detail = preflight_error_detail;
    preflight_runtime_error.descriptor_index = preflight_first_descriptor;
  end

  // Descriptor request/response owner changes only after a child reports its
  // final response, so no transaction crosses this phase mux.
  always_comb begin
    descriptor_exec_req_valid = 1'b0;
    descriptor_exec_req_index = '0;
    // Default-ready drains a stale response after preflight/sequencer abort.
    descriptor_exec_rsp_ready = 1'b1;
    preflight_desc_req_ready = 1'b0;
    preflight_desc_rsp_valid = 1'b0;
    sequencer_desc_req_ready = 1'b0;
    sequencer_desc_rsp_valid = 1'b0;
    if (owner_preflight && !stream_owner) begin
      descriptor_exec_req_valid = preflight_desc_req_valid;
      descriptor_exec_req_index = preflight_desc_req_index;
      descriptor_exec_rsp_ready = preflight_desc_rsp_ready;
      preflight_desc_req_ready = descriptor_exec_req_ready;
      preflight_desc_rsp_valid = descriptor_exec_rsp_valid;
    end else if (phase_execute) begin
      descriptor_exec_req_valid = sequencer_desc_req_valid;
      descriptor_exec_req_index = sequencer_desc_req_index;
      descriptor_exec_rsp_ready = sequencer_desc_rsp_ready;
      sequencer_desc_req_ready = descriptor_exec_req_ready;
      sequencer_desc_rsp_valid = descriptor_exec_rsp_valid;
    end
  end

  // Parameter memory is owned by preflight before execution and by the
  // shared post-op during execution.  Weight and LUT have execute-only users.
  always_comb begin
    model_parameter_req_valid = 1'b0;
    model_parameter_req_index = '0;
    // Default-ready drains any preflight response crossing an abort boundary.
    model_parameter_rsp_ready = 1'b1;
    preflight_param_req_ready = 1'b0;
    preflight_param_rsp_valid = 1'b0;
    fabric_parameter_req_ready = 1'b0;
    fabric_parameter_rsp_valid = 1'b0;
    if (owner_preflight) begin
      model_parameter_req_valid = preflight_param_req_valid;
      model_parameter_req_index = preflight_param_req_index;
      model_parameter_rsp_ready = preflight_param_rsp_ready;
      preflight_param_req_ready = model_parameter_req_ready;
      preflight_param_rsp_valid = model_parameter_rsp_valid;
    end else if (owner_execute) begin
      model_parameter_req_valid = fabric_parameter_req_valid;
      model_parameter_req_index = fabric_parameter_req_index;
      model_parameter_rsp_ready = fabric_parameter_rsp_ready;
      fabric_parameter_req_ready = model_parameter_req_ready;
      fabric_parameter_rsp_valid = model_parameter_rsp_valid;
    end
  end

  // SPAD phase mux.  Input owns writes, execution owns reads+writes, and the
  // final output formatter owns reads.  Stage completion guarantees drain.
  always_comb begin
    spad_role = 1'b0;
    spad_rd_valid = 1'b0;
    spad_rd_buffer = ABI2_BUFFER_ACT_SRC;
    spad_rd_lanes = '0;
    spad_rd_addr = '0;
    // If an input/output requester is aborted after its read was accepted,
    // consume the orphaned SPAD response before the next phase can start.
    spad_rd_rsp_ready = 1'b1;
    spad_wr_valid = 1'b0;
    spad_wr_buffer = ABI2_BUFFER_ACT_SRC;
    spad_wr_lanes = '0;
    spad_wr_addr = '0;
    spad_wr_data = '0;

    input_spad_wr_ready = 1'b0;
    fabric_spad_rd_ready = 1'b0;
    fabric_spad_rd_rsp_valid = 1'b0;
    fabric_spad_wr_ready = 1'b0;
    output_spad_rd_ready = 1'b0;
    output_spad_rd_rsp_valid = 1'b0;

    if (owner_input) begin
      spad_role = input_spad_role;
      spad_wr_valid = input_spad_wr_valid;
      spad_wr_buffer = input_spad_wr_buffer;
      spad_wr_lanes = input_spad_wr_lanes;
      spad_wr_addr = input_spad_wr_addr;
      spad_wr_data = input_spad_wr_data;
      input_spad_wr_ready = spad_wr_ready;
    end else if (owner_execute && !stream_owner) begin
      spad_role = fabric_spad_role;
      spad_rd_valid = fabric_spad_rd_valid;
      spad_rd_buffer = fabric_spad_rd_buffer;
      spad_rd_lanes = fabric_spad_rd_lanes;
      spad_rd_addr = fabric_spad_rd_addr;
      spad_rd_rsp_ready = fabric_spad_rd_rsp_ready;
      fabric_spad_rd_ready = spad_rd_ready;
      fabric_spad_rd_rsp_valid = spad_rd_rsp_valid;
      spad_wr_valid = fabric_spad_wr_valid;
      spad_wr_buffer = fabric_spad_wr_buffer;
      spad_wr_lanes = fabric_spad_wr_lanes;
      spad_wr_addr = fabric_spad_wr_addr;
      spad_wr_data = fabric_spad_wr_data;
      fabric_spad_wr_ready = spad_wr_ready;
    end else if (owner_output) begin
      spad_role = output_spad_role;
      spad_rd_valid = output_spad_rd_valid;
      spad_rd_buffer = output_spad_rd_buffer;
      spad_rd_lanes = output_spad_rd_lanes;
      spad_rd_addr = output_spad_rd_addr;
      spad_rd_rsp_ready = output_spad_rd_rsp_ready;
      output_spad_rd_ready = spad_rd_ready;
      output_spad_rd_rsp_valid = spad_rd_rsp_valid;
    end
  end

  assign trace_exec_write_valid_o = phase_execute && spad_wr_valid &&
                                    spad_wr_ready;
  assign trace_descriptor_index_o = trace_descriptor_q;
  assign trace_buffer_o = spad_wr_buffer;
  assign trace_lane_valid_o = spad_wr_lanes;
  assign trace_addr_o = spad_wr_addr;
  assign trace_data_o = spad_wr_data;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      trace_descriptor_q <= '0;
    end else if (child_flush) begin
      trace_descriptor_q <= '0;
    end else if (sequencer_command_valid && sequencer_command_ready) begin
      trace_descriptor_q <= sequencer_command.descriptor_index;
    end
  end

  abi2_descriptor_store u_descriptor_store (
    .clk_i(clk_i), .rst_ni(rst_ni), .flush_i(flush_i),
    .cfg_req_valid_i(desc_cfg_req_valid_i),
    .cfg_req_ready_o(desc_cfg_req_ready_o),
    .cfg_req_write_i(desc_cfg_req_write_i),
    .cfg_desc_index_i(desc_cfg_index_i),
    .cfg_word_index_i(desc_cfg_word_index_i),
    .cfg_wdata_i(desc_cfg_wdata_i), .cfg_wstrb_i(desc_cfg_wstrb_i),
    .cfg_rsp_valid_o(desc_cfg_rsp_valid_o),
    .cfg_rsp_ready_i(desc_cfg_rsp_ready_i),
    .cfg_rsp_rdata_o(desc_cfg_rsp_rdata_o),
    .cfg_rsp_error_o(desc_cfg_rsp_error_o),
    .staging_clear_valid_i(desc_staging_clear_valid_i),
    .staging_clear_ready_o(desc_staging_clear_ready_o),
    .commit_req_valid_i(store_commit_valid),
    .commit_req_ready_o(store_commit_ready),
    .commit_allow_i(descriptor_commit_allow),
    .commit_desc_count_i(desc_commit_count_i),
    .commit_program_id_i(desc_commit_program_id_i),
    .commit_model_id_i(desc_commit_model_id_i),
    .commit_profile_i(desc_commit_profile_i),
    .current_model_id_i(model_id_i),
    .current_profile_i(model_numeric_profile_i),
    .commit_rsp_valid_o(store_commit_rsp_valid),
    .commit_rsp_ready_i(store_commit_rsp_ready),
    .commit_rsp_error_o(store_commit_rsp_error),
    .commit_rsp_detail_o(store_commit_rsp_detail),
    .active_program_valid_o(active_program_valid),
    .active_bank_o(active_descriptor_bank),
    .active_desc_count_o(active_descriptor_count),
    .active_program_id_o(active_program_id),
    .active_model_id_o(active_model_id),
    .active_profile_o(active_profile),
    .active_generation_o(active_generation), .staging_bank_o(),
    .exec_req_valid_i(descriptor_exec_req_valid),
    .exec_req_ready_o(descriptor_exec_req_ready),
    .exec_req_bank_i(job_descriptor_bank_unused),
    .exec_req_count_i(job_descriptor_count),
    .exec_req_index_i(descriptor_exec_req_index),
    .exec_rsp_valid_o(descriptor_exec_rsp_valid),
    .exec_rsp_ready_i(descriptor_exec_rsp_ready),
    .exec_rsp_raw_o(descriptor_exec_rsp_raw),
    .exec_rsp_bounds_error_o(descriptor_exec_rsp_error)
  );

  abi2_program_preflight u_preflight (
    .clk_i(clk_i), .rst_ni(rst_ni), .flush_i(stream_owner ? sc_cancel : child_flush),
    .hard_flush_i(flush_i),
    .start_valid_i(stream_owner ? sc_pf_valid : preflight_start_valid),
    .start_ready_o(preflight_start_ready),
    .start_descriptor_count_i(stream_owner ? abi2_desc_index_t'(STREAM_STEP_COUNT) : preflight_start_count),
    .start_parameter_used_records_i(stream_owner ? 12'(STREAM_PARAMETER_RECORDS) : preflight_start_param_used),
    .start_lut_used_bytes_i(stream_owner ? 13'(STREAM_LUT_BYTES) : preflight_start_lut_used),
    .result_valid_o(preflight_result_valid),
    .result_ready_i(stream_owner ? sc_pf_result_ready : preflight_result_ready),
    .result_approved_o(preflight_result_approved),
    .result_error_class_o(preflight_error_class),
    .result_error_detail_o(preflight_error_detail),
    .result_record_error_detail_o(preflight_record_error_detail_unused),
    .result_first_descriptor_o(preflight_first_descriptor),
    .result_first_record_o(preflight_first_record_unused),
    .result_first_body_ordinal_o(preflight_first_body_unused),
    .result_validated_descriptors_o(preflight_validated_unused),
    .result_parameter_records_read_o(preflight_records_read_unused),
    .result_cim_descriptors_o(preflight_cim_unused),
    .result_nfu_descriptors_o(preflight_nfu_unused),
    .result_barrier_descriptors_o(preflight_barrier_unused),
    .result_swap_descriptors_o(preflight_swap_unused),
    .result_last_descriptors_o(preflight_last_count_unused),
    .result_last_descriptor_index_o(preflight_last_index_unused),
    .busy_o(preflight_busy),
    .descriptor_req_valid_o(preflight_desc_req_valid),
    .descriptor_req_ready_i(stream_owner ? sc_pf_drdy : preflight_desc_req_ready),
    .descriptor_req_index_o(preflight_desc_req_index),
    .descriptor_rsp_valid_i(stream_owner ? sc_pf_drsp : preflight_desc_rsp_valid),
    .descriptor_rsp_ready_o(preflight_desc_rsp_ready),
    .descriptor_rsp_raw_i(stream_owner ? sc_pf_draw : descriptor_exec_rsp_raw),
    .descriptor_rsp_error_i(stream_owner ? 1'b0 : descriptor_exec_rsp_error),
    .param_req_valid_o(preflight_param_req_valid),
    .param_req_ready_i(preflight_param_req_ready),
    .param_req_index_o(preflight_param_req_index),
    .param_rsp_valid_i(preflight_param_rsp_valid),
    .param_rsp_ready_o(preflight_param_rsp_ready),
    .param_rsp_record_i(model_parameter_rsp_data),
    .param_rsp_error_i(1'b0)
  );

  abi2_input_loader u_input_loader (
    .clk_i(clk_i), .rst_ni(rst_ni), .flush_i(child_flush),
    .hard_flush_i(flush_i),
    .cmd_valid_i(input_start_valid), .cmd_ready_o(input_start_ready),
    .cmd_job_id_i(input_job_id), .cmd_op_tag_i(input_op_tag),
    .cmd_descriptor_index_i(input_descriptor_index),
    .cmd_src_role_is_b_i(input_src_role_is_b),
    .cmd_target_sel_i(input_target_sel), .cmd_base_i(input_base),
    .cmd_width_i(input_width), .cmd_height_i(input_height),
    .cmd_channels_i(input_channels),
    .stream_valid_i(input_valid_i), .stream_ready_o(input_ready_o),
    .stream_data_i(input_data_i), .stream_keep_i(input_keep_i),
    .stream_last_i(input_last_i), .spad_src_role_is_b_o(input_spad_role),
    .spad_wr_valid_o(input_spad_wr_valid),
    .spad_wr_ready_i(input_spad_wr_ready),
    .spad_wr_buffer_o(input_spad_wr_buffer),
    .spad_wr_lane_valid_o(input_spad_wr_lanes),
    .spad_wr_addr_o(input_spad_wr_addr),
    .spad_wr_data_o(input_spad_wr_data),
    .spad_wr_commit_i(spad_wr_commit),
    .spad_wr_bounds_error_i(spad_wr_error),
    .done_valid_o(input_done_valid), .done_ready_i(input_done_ready),
    .done_o(input_done)
  );

  abi2_job_sequencer u_sequencer (
    .clk_i(clk_i), .rst_ni(rst_ni), .flush_i(child_flush),
    .start_valid_i(sequencer_start_valid_to_sequencer),
    .start_ready_o(sequencer_start_ready),
    .start_job_id_i(sequencer_job_id),
    .start_descriptor_count_i(sequencer_descriptor_count),
    .start_src_role_is_b_i(sequencer_initial_role),
    .descriptor_req_valid_o(sequencer_desc_req_valid),
    .descriptor_req_ready_i(sequencer_desc_req_ready),
    .descriptor_req_index_o(sequencer_desc_req_index),
    .descriptor_rsp_valid_i(sequencer_desc_rsp_valid),
    .descriptor_rsp_ready_o(sequencer_desc_rsp_ready),
    .descriptor_rsp_raw_i(descriptor_exec_rsp_raw),
    .descriptor_rsp_error_i(descriptor_exec_rsp_error),
    .command_valid_o(sequencer_command_valid),
    .command_ready_i(sequencer_command_ready),
    .command_o(sequencer_command),
    .retire_valid_i(fabric_retire_valid),
    .retire_ready_o(fabric_retire_ready), .retire_i(fabric_retire),
    .fabric_quiescent_i(fabric_quiescent),
    .result_valid_o(sequencer_result_valid),
    .result_ready_i(sequencer_result_ready),
    .result_success_o(sequencer_result_success),
    .result_error_o(sequencer_result_error),
    .result_retired_descriptors_o(sequencer_retired),
    .result_cim_descriptors_o(sequencer_cim),
    .result_nfu_descriptors_o(sequencer_nfu),
    .result_barriers_o(sequencer_barriers),
    .result_swaps_o(sequencer_swaps),
    .src_role_is_b_o(sequencer_role), .busy_o(sequencer_busy)
  );

  abi2_execute_fabric #(.STREAM_SUPPORT(1'b1)) u_execute_fabric (
    .clk_i(clk_i), .rst_ni(rst_ni), .flush_i(flush_i),
    .abort_i(stream_owner ? sc_cancel : (child_flush && !flush_i)),
    .cmd_valid_i(stream_owner ? sc_cmd_valid : sequencer_command_valid),
    .cmd_ready_o(sequencer_command_ready), .cmd_i(stream_owner ? sc_cmd : sequencer_command),
    .stream_context_i(stream_owner ? sc_stream_context : abi2_stream_context_t'('0)),
    .retire_valid_o(fabric_retire_valid),
    .retire_ready_i(stream_owner ? sc_retire_ready : fabric_retire_ready), .retire_o(fabric_retire),
    .quiescent_o(fabric_quiescent), .busy_o(fabric_busy),
    .saturation_count_o(fabric_saturation_unused),
    .macro_program_count_o(fabric_macro_program_unused),
    .macro_compute_count_o(fabric_macro_compute_unused),
    .weight_req_valid_o(fabric_weight_req_valid),
    .weight_req_ready_i(fabric_weight_req_ready),
    .weight_req_row_o(fabric_weight_req_row),
    .weight_rsp_valid_i(fabric_weight_rsp_valid),
    .weight_rsp_ready_o(fabric_weight_rsp_ready),
    .weight_rsp_data_i(model_weight_rsp_data), .weight_rsp_error_i(1'b0),
    .spad_src_role_is_b_o(fabric_spad_role),
    .spad_rd_req_valid_o(fabric_spad_rd_valid),
    .spad_rd_req_ready_i(stream_owner ? sc_f_rd_ready : fabric_spad_rd_ready),
    .spad_rd_buffer_o(fabric_spad_rd_buffer),
    .spad_rd_lane_valid_o(fabric_spad_rd_lanes),
    .spad_rd_addr_o(fabric_spad_rd_addr),
    .spad_rd_rsp_valid_i(stream_owner ? sc_f_rd_rsp_valid : fabric_spad_rd_rsp_valid),
    .spad_rd_rsp_ready_o(fabric_spad_rd_rsp_ready),
    .spad_rd_rsp_lane_valid_i(stream_owner ? sc_s_rsp_lanes : spad_rd_rsp_lanes),
    .spad_rd_rsp_data_i(stream_owner ? sc_s_rsp_data : spad_rd_rsp_data),
    .spad_rd_rsp_bounds_error_i(stream_owner ? sc_s_rsp_error : spad_rd_rsp_error),
    .spad_wr_valid_o(fabric_spad_wr_valid),
    .spad_wr_ready_i(stream_owner ? sc_f_wr_ready : fabric_spad_wr_ready),
    .spad_wr_buffer_o(fabric_spad_wr_buffer),
    .spad_wr_lane_valid_o(fabric_spad_wr_lanes),
    .spad_wr_addr_o(fabric_spad_wr_addr),
    .spad_wr_data_o(fabric_spad_wr_data),
    .spad_wr_commit_i(stream_owner ? sc_f_wr_commit : spad_wr_commit),
    .spad_wr_bounds_error_i(stream_owner ? sc_f_wr_error : spad_wr_error),
    .parameter_req_valid_o(fabric_parameter_req_valid),
    .parameter_req_ready_i(fabric_parameter_req_ready),
    .parameter_req_index_o(fabric_parameter_req_index),
    .parameter_rsp_valid_i(fabric_parameter_rsp_valid),
    .parameter_rsp_ready_o(fabric_parameter_rsp_ready),
    .parameter_rsp_record_i(model_parameter_rsp_data),
    .parameter_rsp_error_i(1'b0),
    .lut_req_valid_o(fabric_lut_req_valid),
    .lut_req_ready_i(fabric_lut_req_ready),
    .lut_req_addr_o(fabric_lut_req_addr),
    .lut_rsp_valid_i(fabric_lut_rsp_valid),
    .lut_rsp_ready_o(fabric_lut_rsp_ready),
    .lut_rsp_data_i(model_lut_rsp_data),
    .lut_rsp_error_i(model_lut_rsp_error),
    .macro_cim_en_o(macro_cim_en_o),
    .macro_cim_row_addr_o(macro_cim_row_addr_o), .macro_xin_o(macro_xin_o),
    .macro_wsignd_cfg_o(macro_wsignd_cfg_o),
    .macro_reuse_count_cfg_o(macro_reuse_count_cfg_o),
    .macro_compute_ready_i(macro_compute_ready_i),
    .macro_acc_out_i(macro_acc_out_i),
    .macro_acc_valid_i(macro_acc_valid_i),
    .macro_global_rw_en_o(macro_global_rw_en_o),
    .macro_global_rw_mode_o(macro_global_rw_mode_o),
    .macro_global_row_addr_o(macro_global_row_addr_o),
    .macro_global_wdata_o(macro_global_wdata_o),
    .macro_global_bwen_o(macro_global_bwen_o),
    .macro_global_ready_i(macro_global_ready_i),
    .macro_global_done_i(macro_global_done_i),
    .macro_err_valid_i(macro_err_valid_i),
    .macro_err_code_i(macro_err_code_i)
  );

  abi2_output_writer u_output_writer (
    .clk_i(clk_i), .rst_ni(rst_ni), .flush_i(child_flush),
    .cmd_valid_i(output_start_valid), .cmd_ready_o(output_start_ready),
    .cmd_job_id_i(output_job_id), .cmd_op_tag_i(output_op_tag),
    .cmd_descriptor_index_i(output_descriptor_index),
    .cmd_src_role_is_b_i(output_src_role_is_b),
    .cmd_source_sel_i(output_source_sel), .cmd_base_i(output_base),
    .spad_src_role_is_b_o(output_spad_role),
    .spad_rd_req_valid_o(output_spad_rd_valid),
    .spad_rd_req_ready_i(output_spad_rd_ready),
    .spad_rd_buffer_o(output_spad_rd_buffer),
    .spad_rd_lane_valid_o(output_spad_rd_lanes),
    .spad_rd_addr_o(output_spad_rd_addr),
    .spad_rd_rsp_valid_i(output_spad_rd_rsp_valid),
    .spad_rd_rsp_ready_o(output_spad_rd_rsp_ready),
    .spad_rd_rsp_lane_valid_i(spad_rd_rsp_lanes),
    .spad_rd_rsp_data_i(spad_rd_rsp_data),
    .spad_rd_rsp_bounds_error_i(spad_rd_rsp_error),
    .stream_valid_o(output_valid_o), .stream_ready_i(output_ready_i),
    .stream_data_o(output_data_o), .stream_keep_o(output_keep_o),
    .stream_last_o(output_last_o), .done_valid_o(output_done_valid),
    .done_ready_i(output_done_ready), .done_o(output_done)
  );

  abi2_model_mem u_model_mem (
    // Soft abort leaves accepted memory responses intact for fabric drain;
    // hard flush cancels both sides of every internal SRAM transaction.
    .clk_i(clk_i), .rst_ni(rst_ni), .flush_i(flush_i),
    .load_locked_i(model_load_locked || stream_owner),
    .weight_load_valid_i(weight_load_valid_i),
    .weight_load_ready_o(weight_load_ready_o),
    .weight_load_bank_i(weight_load_bank_i),
    .weight_load_row_i(weight_load_row_i),
    .weight_load_data_i(weight_load_data_i),
    .weight_load_strb_i(weight_load_strb_i),
    .weight_load_commit_o(weight_load_commit_o),
    .parameter_load_valid_i(parameter_load_valid_i),
    .parameter_load_ready_o(parameter_load_ready_o),
    .parameter_load_bank_i(parameter_load_bank_i),
    .parameter_load_row_i(parameter_load_row_i),
    .parameter_load_data_i(parameter_load_data_i),
    .parameter_load_commit_o(parameter_load_commit_o),
    .lut_load_valid_i(lut_load_valid_i),
    .lut_load_ready_o(lut_load_ready_o), .lut_load_addr_i(lut_load_addr_i),
    .lut_load_data_i(lut_load_data_i),
    .lut_load_commit_o(lut_load_commit_o),
    .lut_load_bounds_error_o(lut_load_bounds_error_o),
    .weight_req_valid_i(model_weight_req_valid),
    .weight_req_ready_o(model_weight_req_ready),
    .weight_req_row_i(model_weight_req_row),
    .weight_rsp_valid_o(model_weight_rsp_valid),
    .weight_rsp_ready_i(model_weight_rsp_ready),
    .weight_rsp_data_o(model_weight_rsp_data),
    .parameter_req_valid_i(model_parameter_req_valid),
    .parameter_req_ready_o(model_parameter_req_ready),
    .parameter_req_index_i(model_parameter_req_index),
    .parameter_rsp_valid_o(model_parameter_rsp_valid),
    .parameter_rsp_ready_i(model_parameter_rsp_ready),
    .parameter_rsp_data_o(model_parameter_rsp_data),
    .lut_req_valid_i(model_lut_req_valid),
    .lut_req_ready_o(model_lut_req_ready), .lut_req_addr_i(model_lut_req_addr),
    .lut_rsp_valid_o(model_lut_rsp_valid),
    .lut_rsp_ready_i(model_lut_rsp_ready),
    .lut_rsp_data_o(model_lut_rsp_data),
    .lut_rsp_bounds_error_o(model_lut_rsp_error)
  );

  assign model_weight_req_valid = owner_execute && fabric_weight_req_valid;
  assign model_weight_req_row = fabric_weight_req_row;
  assign fabric_weight_req_ready = owner_execute && model_weight_req_ready;
  assign fabric_weight_rsp_valid = owner_execute && model_weight_rsp_valid;
  assign model_weight_rsp_ready = owner_execute ?
                                  fabric_weight_rsp_ready : 1'b1;
  assign model_lut_req_valid = owner_execute && fabric_lut_req_valid;
  assign model_lut_req_addr = fabric_lut_req_addr;
  assign fabric_lut_req_ready = owner_execute && model_lut_req_ready;
  assign fabric_lut_rsp_valid = owner_execute && model_lut_rsp_valid;
  assign model_lut_rsp_ready = owner_execute ?
                               fabric_lut_rsp_ready : 1'b1;

  activation_spad_a8 u_spad (
    .clk_i(clk_i), .rst_ni(rst_ni), .flush_i(flush_i),
    .src_role_is_b_i(spad_role), .rd_req_valid_i(spad_rd_valid),
    .rd_req_ready_o(spad_rd_ready), .rd_buffer_i(spad_rd_buffer),
    .rd_lane_valid_i(spad_rd_lanes), .rd_addr_i(spad_rd_addr),
    .rd_rsp_valid_o(spad_rd_rsp_valid),
    .rd_rsp_ready_i(spad_rd_rsp_ready),
    .rd_rsp_lane_valid_o(spad_rd_rsp_lanes),
    .rd_rsp_data_o(spad_rd_rsp_data),
    .rd_rsp_bounds_error_o(spad_rd_rsp_error),
    .wr_valid_i(spad_wr_valid), .wr_ready_o(spad_wr_ready),
    .wr_buffer_i(spad_wr_buffer), .wr_lane_valid_i(spad_wr_lanes),
    .wr_addr_i(spad_wr_addr), .wr_data_i(spad_wr_data),
    .wr_commit_o(spad_wr_commit), .wr_bounds_error_o(spad_wr_error),
    .bounds_error_o(spad_bounds_error_unused)
  );

  abi2_kws_job_controller u_job_controller (
    .clk_i(clk_i), .rst_ni(rst_ni), .flush_i(flush_i),
    .soft_abort_i(soft_abort_i), .start_valid_i(controller_start_valid),
    .start_ready_o(controller_start_ready), .start_job_id_i(start_job_id_i),
    .start_active_program_valid_i(active_program_valid),
    .start_descriptor_bank_i(active_descriptor_bank),
    .start_descriptor_count_i(active_descriptor_count),
    .start_program_generation_i(active_generation),
    .start_program_id_i(active_program_id), .start_model_id_i(active_model_id),
    .start_numeric_profile_i(active_profile),
    .start_model_image_valid_i(bound_model_image_valid),
    .start_parameter_used_records_i(model_parameter_used_records_i),
    .start_lut_used_bytes_i(model_lut_used_bytes_i),
    .busy_o(busy_o), .phase_o(phase_o),
    .descriptor_commit_allow_o(finite_descriptor_commit_allow),
    .active_switch_allow_o(active_switch_allow_unused),
    .model_load_locked_o(model_load_locked), .child_flush_o(child_flush),
    .job_id_o(job_id_unused),
    .job_descriptor_bank_o(job_descriptor_bank_unused),
    .job_descriptor_count_o(job_descriptor_count),
    .job_program_generation_o(job_generation_unused),
    .job_program_id_o(job_program_id_unused),
    .job_model_id_o(job_model_id_unused),
    .job_numeric_profile_o(job_profile_unused),
    .job_parameter_used_records_o(job_param_used_unused),
    .job_lut_used_bytes_o(job_lut_used_unused),
    .preflight_start_valid_o(preflight_start_valid),
    .preflight_start_ready_i(preflight_start_ready),
    .preflight_descriptor_count_o(preflight_start_count),
    .preflight_parameter_used_records_o(preflight_start_param_used),
    .preflight_lut_used_bytes_o(preflight_start_lut_used),
    .preflight_result_valid_i(preflight_result_valid),
    .preflight_result_ready_o(preflight_result_ready),
    .preflight_result_approved_i(preflight_result_approved),
    .preflight_result_error_i(preflight_runtime_error),
    .input_start_valid_o(input_start_valid),
    .input_start_ready_i(input_start_ready), .input_job_id_o(input_job_id),
    .input_op_tag_o(input_op_tag),
    .input_descriptor_index_o(input_descriptor_index),
    .input_src_role_is_b_o(input_src_role_is_b),
    .input_target_sel_o(input_target_sel), .input_base_o(input_base),
    .input_width_o(input_width), .input_height_o(input_height),
    .input_channels_o(input_channels), .input_done_valid_i(input_done_valid),
    .input_done_ready_o(input_done_ready), .input_done_i(input_done),
    .sequencer_start_valid_o(sequencer_start_valid),
    .sequencer_start_ready_i(sequencer_start_ready_to_controller),
    .sequencer_job_id_o(sequencer_job_id),
    .sequencer_descriptor_count_o(sequencer_descriptor_count),
    .sequencer_initial_src_role_is_b_o(sequencer_initial_role),
    .sequencer_result_valid_i(sequencer_result_valid),
    .sequencer_result_ready_o(sequencer_result_ready),
    .sequencer_result_success_i(sequencer_result_success),
    .sequencer_result_error_i(sequencer_result_error),
    .sequencer_final_src_role_is_b_i(sequencer_role),
    .sequencer_retired_descriptors_i(sequencer_retired),
    .sequencer_cim_descriptors_i(sequencer_cim),
    .sequencer_nfu_descriptors_i(sequencer_nfu),
    .sequencer_barriers_i(sequencer_barriers),
    .sequencer_swaps_i(sequencer_swaps),
    .output_start_valid_o(output_start_valid),
    .output_start_ready_i(output_start_ready), .output_job_id_o(output_job_id),
    .output_op_tag_o(output_op_tag),
    .output_descriptor_index_o(output_descriptor_index),
    .output_src_role_is_b_o(output_src_role_is_b),
    .output_source_sel_o(output_source_sel), .output_base_o(output_base),
    .output_done_valid_i(output_done_valid),
    .output_done_ready_o(output_done_ready), .output_done_i(output_done),
    .completion_valid_o(completion_valid_o),
    .completion_ready_i(completion_ready_i),
    .completion_success_o(completion_success_o),
    .completion_job_id_o(completion_job_id_o),
    .completion_error_o(completion_error_o),
    .completion_final_src_role_is_b_o(completion_final_src_role_is_b_o),
    .completion_retired_descriptors_o(completion_retired_descriptors_o),
    .completion_cim_descriptors_o(completion_cim_descriptors_o),
    .completion_nfu_descriptors_o(completion_nfu_descriptors_o),
    .completion_barriers_o(completion_barriers_o),
    .completion_swaps_o(completion_swaps_o), .irq_o(irq_o)
  );


  // Owner lasts through the stream DONE handshake; START is mutually exclusive.
  assign stream_available = !busy_o && !completion_valid_o && !start_valid_i &&
      !desc_commit_valid_i && store_commit_ready && !store_commit_rsp_valid &&
      !rejected_commit_rsp_q && !weight_load_valid_i && !parameter_load_valid_i &&
      !lut_load_valid_i && fabric_quiescent;
  assign stream_start_ready_o = sc_start_ready && stream_available;
  assign stream_busy_o = sc_busy;
  assign stream_owner = sc_busy || (stream_start_valid_i && stream_start_ready_o);
  assign descriptor_commit_allow = finite_descriptor_commit_allow && !stream_owner;
  assign sc_pf_ready = preflight_start_ready;
  assign sc_pf_result_valid = preflight_result_valid;
  assign sc_pf_approved = preflight_result_approved;
  assign sc_pf_busy = preflight_busy;
  assign sc_pf_dreq = stream_owner && preflight_desc_req_valid;
  assign sc_pf_dindex = preflight_desc_req_index;
  assign sc_pf_drsp_ready = preflight_desc_rsp_ready;
  assign sc_cmd_ready = sequencer_command_ready;
  assign sc_retire_valid = fabric_retire_valid;
  assign sc_retire = fabric_retire;
  assign sc_execute_busy = stream_owner && fabric_busy;
  assign sc_execute_quiescent = fabric_quiescent;
  assign sc_f_rd_valid = stream_owner && fabric_spad_rd_valid;
  assign sc_f_rd_lanes = fabric_spad_rd_lanes;
  assign sc_f_rd_addr = fabric_spad_rd_addr;
  assign sc_f_rd_rsp_ready = fabric_spad_rd_rsp_ready;
  assign sc_f_wr_valid = stream_owner && fabric_spad_wr_valid;
  assign sc_f_wr_lanes = fabric_spad_wr_lanes;
  assign sc_f_wr_addr = fabric_spad_wr_addr;
  assign sc_f_wr_data = fabric_spad_wr_data;
  assign stream_saturation_count_o = fabric_saturation_unused;
  assign stream_macro_program_count_o = fabric_macro_program_unused;
  assign stream_macro_compute_count_o = fabric_macro_compute_unused;

  kws_stream_ctrl u_stream_ctrl (
    .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),
    .start_valid_i(stream_start_valid_i && stream_available),.start_ready_o(sc_start_ready),.session_id_i(stream_session_id_i),
    .model_ready_i(stream_model_ready_i),.model_image_sha256_i(stream_model_image_sha256_i),
    .stop_i(stream_stop_i),.abort_i(stream_abort_i),.busy_o(sc_busy),.phase_o(stream_phase_o),
    .done_valid_o(stream_done_valid_o),.done_ready_i(stream_done_ready_i),.status_o(stream_status_o),
    .session_id_o(stream_session_id_o),.frames_committed_o(stream_frames_committed_o),
    .decisions_o(stream_decisions_o),.max_frame_cycles_o(stream_max_frame_cycles_o),
    .input_valid_i(stream_input_valid_i),.input_ready_o(stream_input_ready_o),.input_data_i(stream_input_data_i),
    .input_last_i(stream_input_last_i),.input_frame_i(stream_input_frame_i),
    .output_valid_o(stream_output_valid_o),.output_ready_i(stream_output_ready_i),.output_data_o(stream_output_data_o),
    .output_last_o(stream_output_last_o),.output_window_end_o(stream_output_window_end_o),
    .output_startup_context_o(stream_output_startup_context_o),
    .preflight_valid_o(sc_pf_valid),.preflight_ready_i(sc_pf_ready),.preflight_result_valid_i(sc_pf_result_valid),
    .preflight_result_ready_o(sc_pf_result_ready),.preflight_approved_i(sc_pf_approved),.preflight_busy_i(sc_pf_busy),
    .cancel_o(sc_cancel),.cmd_valid_o(sc_cmd_valid),.cmd_ready_i(sc_cmd_ready),.cmd_o(sc_cmd),.context_o(sc_stream_context),
    .retire_valid_i(sc_retire_valid),.retire_ready_o(sc_retire_ready),.retire_i(sc_retire),
    .execute_busy_i(sc_execute_busy),.execute_quiescent_i(sc_execute_quiescent),
    .io_wr_valid_o(sc_io_wr_valid),.io_wr_ready_i(sc_io_wr_ready),.io_wr_lanes_o(sc_io_wr_lanes),
    .io_wr_addr_o(sc_io_wr_addr),.io_wr_data_o(sc_io_wr_data),.io_wr_commit_i(sc_io_wr_commit),.io_wr_error_i(sc_io_wr_error),
    .io_rd_valid_o(sc_io_rd_valid),.io_rd_ready_i(sc_io_rd_ready),.io_rd_addr_o(sc_io_rd_addr),
    .io_rd_valid_i(sc_io_rd_rsp_valid),.io_rd_ready_o(sc_io_rd_rsp_ready),.io_rd_data_i(sc_s_rsp_data),.io_rd_error_i(sc_s_rsp_error),
    .memory_pending_i(sc_s_rsp_valid||sc_s_wr_commit||sc_s_wr_error),
    .trace_frame_o(stream_trace_frame_o),.trace_node_o(stream_trace_node_o),.trace_frame_commit_o(stream_trace_frame_commit_o)
  );

  assign sc_pf_drdy=rst_ni&&!flush_i&&!sc_pf_drsp;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin sc_pf_drsp<=0;sc_pf_draw<=0;end
    else if(flush_i) sc_pf_drsp<=0;
    else begin
      if(sc_pf_drsp&&sc_pf_drsp_ready) sc_pf_drsp<=0;
      if(sc_pf_dreq&&sc_pf_drdy) begin sc_pf_drsp<=1;sc_pf_draw<=stream_descriptor(int'(sc_pf_dindex));end
    end
  end

  // A single owner persists through the fabric's last acknowledged write.
  assign sc_use_fabric=sc_execute_busy||sc_cmd_valid;
  assign sc_s_rd_valid=sc_use_fabric?sc_f_rd_valid:sc_io_rd_valid;
  assign sc_s_rd_lanes=sc_use_fabric?sc_f_rd_lanes:4'hf;
  assign sc_s_rd_addr=sc_use_fabric?sc_f_rd_addr:sc_io_rd_addr;
  assign sc_f_rd_ready=sc_use_fabric&&sc_s_rd_ready;assign sc_io_rd_ready=!sc_use_fabric&&sc_s_rd_ready;
  assign sc_f_rd_rsp_valid=sc_use_fabric&&sc_s_rsp_valid;assign sc_io_rd_rsp_valid=!sc_use_fabric&&sc_s_rsp_valid;
  assign sc_s_rsp_ready=sc_use_fabric?sc_f_rd_rsp_ready:sc_io_rd_rsp_ready;
  assign sc_s_wr_valid=sc_use_fabric?sc_f_wr_valid:sc_io_wr_valid;
  assign sc_s_wr_lanes=sc_use_fabric?sc_f_wr_lanes:sc_io_wr_lanes;
  assign sc_s_wr_addr=sc_use_fabric?sc_f_wr_addr:sc_io_wr_addr;
  assign sc_s_wr_data=sc_use_fabric?sc_f_wr_data:sc_io_wr_data;
  assign sc_f_wr_ready=sc_use_fabric&&sc_s_wr_ready;assign sc_io_wr_ready=!sc_use_fabric&&sc_s_wr_ready;
  assign sc_f_wr_commit=sc_use_fabric&&sc_s_wr_commit;assign sc_io_wr_commit=!sc_use_fabric&&sc_s_wr_commit;
  assign sc_f_wr_error=sc_use_fabric&&sc_s_wr_error;assign sc_io_wr_error=!sc_use_fabric&&sc_s_wr_error;
  kws_stream_state_store #(.ENTRIES(STREAM_TOTAL_ENTRIES)) u_state (
    .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),
    .rd_valid_i(sc_s_rd_valid),.rd_ready_o(sc_s_rd_ready),.rd_lanes_i(sc_s_rd_lanes),.rd_addr_i(sc_s_rd_addr),
    .rd_valid_o(sc_s_rsp_valid),.rd_ready_i(sc_s_rsp_ready),.rd_lanes_o(sc_s_rsp_lanes),.rd_data_o(sc_s_rsp_data),.rd_error_o(sc_s_rsp_error),
    .wr_valid_i(sc_s_wr_valid),.wr_ready_o(sc_s_wr_ready),.wr_lanes_i(sc_s_wr_lanes),.wr_addr_i(sc_s_wr_addr),.wr_data_i(sc_s_wr_data),
    .wr_commit_o(sc_s_wr_commit),.wr_error_o(sc_s_wr_error)
  );
  assign stream_trace_write_o=sc_f_wr_valid&&sc_f_wr_ready;
  assign stream_trace_lanes_o=sc_f_wr_lanes;assign stream_trace_addr_o=sc_f_wr_addr;assign stream_trace_data_o=sc_f_wr_data;

endmodule
