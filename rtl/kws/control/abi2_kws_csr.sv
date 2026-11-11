`timescale 1ns/1ps

// Protocol-neutral CSR, descriptor and model-loader front end for ABI2.
//
// The 0x000-0x724 layout follows the documented v2 control/descriptor map.
// 0x800-0x850 is an explicitly provisional indirect model-loader portal.  It
// maps software writes onto the existing synthesizable Weight/Parameter/LUT
// loader ports without inventing initialized memories inside production RTL.
module abi2_kws_csr #(
  parameter integer REQUIRED_PARAMETER_RECORDS=1700,
  parameter integer REQUIRED_LUT_BYTES=3072,
  parameter bit STREAM_RESULT_IRQ=1'b0
) (
  input  logic                                      clk_i,
  input  logic                                      rst_ni,
  input  logic                                      flush_i,

  input  logic                                      cfg_req_valid_i,
  output logic                                      cfg_req_ready_o,
  input  logic                                      cfg_req_write_i,
  input  logic [11:0]                               cfg_req_addr_i,
  input  logic [31:0]                               cfg_req_wdata_i,
  input  logic [3:0]                                cfg_req_wstrb_i,
  output logic                                      cfg_rsp_valid_o,
  input  logic                                      cfg_rsp_ready_i,
  output logic [31:0]                               cfg_rsp_rdata_o,
  output logic                                      cfg_rsp_error_o,

  // abi2_descriptor_store access through abi2_kws_core.
  output logic                                      desc_cfg_req_valid_o,
  input  logic                                      desc_cfg_req_ready_i,
  output logic                                      desc_cfg_req_write_o,
  output abi2_runtime_pkg::abi2_desc_index_t        desc_cfg_index_o,
  output logic [1:0]                                desc_cfg_word_index_o,
  output logic [31:0]                               desc_cfg_wdata_o,
  output logic [3:0]                                desc_cfg_wstrb_o,
  input  logic                                      desc_cfg_rsp_valid_i,
  output logic                                      desc_cfg_rsp_ready_o,
  input  logic [31:0]                               desc_cfg_rsp_rdata_i,
  input  logic                                      desc_cfg_rsp_error_i,
  output logic                                      desc_staging_clear_valid_o,
  input  logic                                      desc_staging_clear_ready_i,
  output logic                                      desc_commit_valid_o,
  input  logic                                      desc_commit_ready_i,
  output abi2_runtime_pkg::abi2_desc_index_t        desc_commit_count_o,
  output logic [31:0]                               desc_commit_program_id_o,
  output logic [31:0]                               desc_commit_model_id_o,
  output logic [7:0]                                desc_commit_profile_o,
  input  logic                                      desc_commit_rsp_valid_i,
  output logic                                      desc_commit_rsp_ready_o,
  input  logic                                      desc_commit_rsp_error_i,
  input  logic [3:0]                                desc_commit_rsp_detail_i,

  // Model metadata and indirect physical-memory loader.
  output logic                                      model_image_valid_o,
  output logic [31:0]                               model_id_o,
  output logic [7:0]                                model_numeric_profile_o,
  output logic [11:0]                               model_parameter_used_records_o,
  output logic [12:0]                               model_lut_used_bytes_o,
  output logic                                      weight_load_valid_o,
  input  logic                                      weight_load_ready_i,
  output logic [1:0]                                weight_load_bank_o,
  output logic [8:0]                                weight_load_row_o,
  output logic [31:0]                               weight_load_data_o,
  output logic [3:0]                                weight_load_strb_o,
  input  logic                                      weight_load_commit_i,
  output logic                                      parameter_load_valid_o,
  input  logic                                      parameter_load_ready_i,
  output logic [1:0]                                parameter_load_bank_o,
  output logic [8:0]                                parameter_load_row_o,
  output logic [127:0]                              parameter_load_data_o,
  input  logic                                      parameter_load_commit_i,
  output logic                                      lut_load_valid_o,
  input  logic                                      lut_load_ready_i,
  output logic [11:0]                               lut_load_addr_o,
  output logic [7:0]                                lut_load_data_o,
  input  logic                                      lut_load_commit_i,
  input  logic                                      lut_load_bounds_error_i,

  // An accepted START is atomically presented to core and DMA by the top.
  output logic                                      job_start_valid_o,
  input  logic                                      job_start_ready_i,
  output abi2_runtime_pkg::abi2_job_id_t            job_id_o,
  output logic [63:0]                               input_addr_o,
  output logic [63:0]                               output_addr_o,
  output logic                                      soft_abort_pulse_o,

  input  logic                                      core_busy_i,
  input  logic [3:0]                                core_phase_i,
  input  logic                                      core_start_ready_i,
  input  logic                                      core_irq_i,
  input  logic                                      stream_result_published_i,
  input  logic                                      stream_session_start_i,
  input  logic                                      stream_session_end_i,
  input  logic                                      stream_result_pressure_i,
  input  logic                                      dma_busy_i,
  input  logic                                      dma_job_ready_i,
  input  logic                                      dma_axi_outstanding_i,
  input  logic                                      dma_abort_active_i,

  // Core and DMA results are sampled only as a pair.  This is what enforces
  // final-B-before-visible-DONE while retaining the core's held result.
  input  logic                                      core_completion_valid_i,
  output logic                                      core_completion_ready_o,
  input  logic                                      core_completion_success_i,
  input  abi2_runtime_pkg::abi2_job_id_t            core_completion_job_id_i,
  input  abi2_runtime_pkg::abi2_runtime_error_t     core_completion_error_i,
  input  logic                                      core_completion_final_src_role_is_b_i,
  input  abi2_runtime_pkg::abi2_desc_index_t        core_completion_retired_descriptors_i,
  input  abi2_runtime_pkg::abi2_desc_index_t        core_completion_cim_descriptors_i,
  input  abi2_runtime_pkg::abi2_desc_index_t        core_completion_nfu_descriptors_i,
  input  abi2_runtime_pkg::abi2_desc_index_t        core_completion_barriers_i,
  input  abi2_runtime_pkg::abi2_desc_index_t        core_completion_swaps_i,
  input  logic                                      dma_result_valid_i,
  output logic                                      dma_result_ready_o,
  input  abi2_runtime_pkg::abi2_runtime_error_t     dma_result_error_i,
  input  logic [63:0]                               dma_result_error_address_i,

  output logic                                      irq_o,
  output logic                                      debug_trace_enable_o
);
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  localparam logic [31:0] ABI2_VERSION = 32'h0200_0000;

  localparam logic [11:0] REG_VERSION          = 12'h000;
  localparam logic [11:0] REG_CONTROL          = 12'h004;
  localparam logic [11:0] REG_STATUS           = 12'h008;
  localparam logic [11:0] REG_ERROR_STATUS     = 12'h00c;
  localparam logic [11:0] REG_IRQ_ENABLE       = 12'h010;
  localparam logic [11:0] REG_IRQ_STATUS       = 12'h014;
  localparam logic [11:0] REG_INPUT_ADDR_LO    = 12'h018;
  localparam logic [11:0] REG_INPUT_ADDR_HI    = 12'h01c;
  localparam logic [11:0] REG_OUTPUT_ADDR_LO   = 12'h020;
  localparam logic [11:0] REG_OUTPUT_ADDR_HI   = 12'h024;
  localparam logic [11:0] REG_JOB_ID           = 12'h028;
  localparam logic [11:0] REG_MODEL_ID         = 12'h034;
  localparam logic [11:0] REG_MODEL_INFO       = 12'h038;
  localparam logic [11:0] REG_TOTAL_CYCLES     = 12'h03c;
  localparam logic [11:0] REG_OP_CYCLES        = 12'h040;
  localparam logic [11:0] REG_STALL_CYCLES     = 12'h044;
  localparam logic [11:0] REG_DESC_INDEX       = 12'h048;
  localparam logic [11:0] REG_DMA_CYCLES       = 12'h04c;
  localparam logic [11:0] REG_NFU_CYCLES       = 12'h050;
  localparam logic [11:0] REG_CIM_CYCLES       = 12'h054;
  localparam logic [11:0] REG_POSTOP_CYCLES    = 12'h058;
  localparam logic [11:0] REG_ERROR_ADDR_LO    = 12'h05c;
  localparam logic [11:0] REG_ERROR_ADDR_HI    = 12'h060;
  localparam logic [11:0] REG_DEBUG_CTRL       = 12'h064;
  localparam logic [11:0] REG_DEBUG_STATUS     = 12'h068;
  localparam logic [11:0] REG_MODEL_ABI_INFO   = 12'h06c;
  localparam logic [11:0] REG_MODEL_HASH_LO    = 12'h070;
  localparam logic [11:0] REG_MODEL_HASH_HI    = 12'h074;

  localparam logic [11:0] DESC_STAGING_BASE    = 12'h100;
  localparam logic [11:0] DESC_STAGING_LAST    = 12'h6ff;
  localparam logic [11:0] REG_PROGRAM_CTRL     = 12'h700;
  localparam logic [11:0] REG_STAGING_COUNT    = 12'h704;
  localparam logic [11:0] REG_PROGRAM_ID       = 12'h708;
  localparam logic [11:0] REG_EXPECT_MODEL     = 12'h70c;
  localparam logic [11:0] REG_PROGRAM_PROFILE  = 12'h710;
  localparam logic [11:0] REG_ACTIVE_INFO      = 12'h714;
  localparam logic [11:0] REG_ACTIVE_GEN       = 12'h718;
  localparam logic [11:0] REG_ACTIVE_ID        = 12'h71c;
  localparam logic [11:0] REG_STAGING_STATUS   = 12'h720;
  localparam logic [11:0] REG_DESC_ERROR       = 12'h724;

  // Provisional indirect model-loader portal.
  localparam logic [11:0] REG_MODEL_CONTROL    = 12'h800;
  localparam logic [11:0] REG_MODEL_STATUS     = 12'h804;
  localparam logic [11:0] REG_MODEL_STAGE_ID   = 12'h808;
  localparam logic [11:0] REG_MODEL_STAGE_PROFILE = 12'h80c;
  localparam logic [11:0] REG_MODEL_PARAM_USED = 12'h810;
  localparam logic [11:0] REG_MODEL_LUT_USED   = 12'h814;
  localparam logic [11:0] REG_MODEL_STAGE_HASH_LO = 12'h818;
  localparam logic [11:0] REG_MODEL_STAGE_HASH_HI = 12'h81c;
  localparam logic [11:0] REG_WEIGHT_LOCATION  = 12'h820;
  localparam logic [11:0] REG_WEIGHT_DATA      = 12'h824;
  localparam logic [11:0] REG_WEIGHT_STRB      = 12'h828;
  localparam logic [11:0] REG_WEIGHT_PUSH      = 12'h82c;
  localparam logic [11:0] REG_PARAMETER_LOCATION = 12'h830;
  localparam logic [11:0] REG_PARAMETER_DATA0  = 12'h834;
  localparam logic [11:0] REG_PARAMETER_DATA1  = 12'h838;
  localparam logic [11:0] REG_PARAMETER_DATA2  = 12'h83c;
  localparam logic [11:0] REG_PARAMETER_DATA3  = 12'h840;
  localparam logic [11:0] REG_PARAMETER_PUSH   = 12'h844;
  localparam logic [11:0] REG_LUT_LOCATION     = 12'h848;
  localparam logic [11:0] REG_LUT_DATA         = 12'h84c;
  localparam logic [11:0] REG_LUT_PUSH         = 12'h850;

  typedef enum logic [3:0] {
    CFG_IDLE,
    CFG_LOCAL_RSP,
    CFG_DESC_RSP,
    CFG_COMMIT_RSP,
    CFG_WEIGHT_WAIT,
    CFG_PARAMETER_WAIT,
    CFG_LUT_WAIT
  } cfg_state_e;

  cfg_state_e state_q;
  logic [31:0] local_rsp_rdata_q;
  logic        local_rsp_error_q;

  logic [63:0] input_addr_q;
  logic [63:0] output_addr_q;
  abi2_job_id_t job_id_q;
  localparam logic [11:0] REG_IRQ_BATCH = 12'h078, REG_IRQ_TIMEOUT = 12'h07c;
  logic [31:0] stream_batch_q, stream_timeout_q, stream_age_q;
  logic [31:0] stream_count_q;
  logic stream_notify;
  logic [32:0] stream_count_next;
  assign stream_count_next = {1'b0,stream_count_q} + {32'b0,stream_result_published_i};
  assign stream_notify = STREAM_RESULT_IRQ && (stream_count_next != 0) &&
    ((stream_count_next >= {1'b0,stream_batch_q}) || stream_session_end_i || stream_result_pressure_i ||
     ((stream_timeout_q != 0) && (stream_count_q != 0) && (stream_age_q >= stream_timeout_q-1)));
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin stream_count_q<=0; stream_age_q<=0; end
    else if(flush_i || stream_session_start_i || stream_notify) begin stream_count_q<=0; stream_age_q<=0; end
    else begin
      stream_count_q<=stream_count_next[31:0];
      if(stream_count_q!=0 && stream_age_q!=32'hffffffff) stream_age_q<=stream_age_q+1;
    end
  end
  logic irq_enable_q;
  logic stream_irq_enable_q, stream_irq_pending_q;
  logic irq_pending_q;
  logic done_sticky_q;
  logic error_sticky_q;
  logic aborting_q;
  logic result_pending_q;
  abi2_runtime_error_t visible_error_q;
  logic [63:0] visible_error_address_q;
  logic [3:0] visible_error_source_q;
  logic [7:0] visible_controller_state_q;
  logic visible_final_role_q;
  abi2_job_id_t visible_job_id_q;
  abi2_desc_index_t visible_retired_q;
  abi2_desc_index_t visible_cim_q;
  abi2_desc_index_t visible_nfu_q;
  abi2_desc_index_t visible_barriers_q;
  abi2_desc_index_t visible_swaps_q;

  logic [31:0] staging_program_id_q;
  logic [31:0] staging_expected_model_q;
  logic [7:0]  staging_profile_q;
  abi2_desc_index_t staging_count_q;
  logic program_valid_q;
  logic active_bank_q;
  abi2_desc_index_t active_count_q;
  logic [31:0] active_generation_q;
  logic [31:0] active_program_id_q;
  logic [31:0] active_model_id_q;
  logic [7:0]  active_profile_q;
  logic desc_error_valid_q;
  logic [3:0] desc_error_detail_q;
  logic commit_result_seen_q;

  logic model_valid_q;
  logic [31:0] model_stage_id_q;
  logic [7:0]  model_stage_profile_q;
  logic [11:0] model_stage_parameter_used_q;
  logic [12:0] model_stage_lut_used_q;
  logic [31:0] model_stage_hash_lo_q;
  logic [31:0] model_stage_hash_hi_q;
  logic [31:0] model_active_hash_lo_q;
  logic [31:0] model_active_hash_hi_q;
  logic [1:0]  weight_bank_q;
  logic [8:0]  weight_row_q;
  logic [31:0] weight_data_q;
  logic [3:0]  weight_strb_q;
  logic [1:0]  parameter_bank_q;
  logic [8:0]  parameter_row_q;
  logic [127:0] parameter_data_q;
  logic [11:0] lut_addr_q;
  logic [7:0]  lut_data_q;

  logic [31:0] total_cycles_q;
  logic [31:0] dma_cycles_q;
  logic [1:0] debug_ctrl_q;
  logic job_observed_active_q;

  logic address_aligned_c;
  logic address_is_desc_c;
  logic address_mapped_c;
  logic address_writable_c;
  logic [31:0] strobed_wdata_c;
  logic [31:0] local_read_data_c;
  logic request_is_commit_c;
  logic request_is_clear_c;
  logic request_is_start_c;
  logic request_is_abort_c;
  logic request_is_status_clear_c;
  logic request_is_weight_push_c;
  logic request_is_parameter_push_c;
  logic request_is_lut_push_c;
  logic request_is_model_clear_c;
  logic request_is_model_publish_c;
  logic control_payload_legal_c;
  logic program_control_payload_legal_c;
  logic model_control_payload_legal_c;
  logic push_payload_legal_c;
  logic load_eligible_c;
  logic program_compatible_c;
  logic commit_eligible_c;
  logic start_eligible_c;
  logic model_publish_eligible_c;
  logic [3:0] local_commit_detail_c;
  logic local_request_error_c;
  logic local_handshake;
  logic combined_result_c;
  logic [64:0] input_end_c;
  logic [64:0] output_end_c;

  function automatic logic [31:0] merge_wstrb(
    input logic [31:0] old_value,
    input logic [31:0] new_value,
    input logic [3:0]  byte_enable
  );
    logic [31:0] merged;
    int unsigned byte_index;
    begin
      merged = old_value;
      for (byte_index = 0; byte_index < 4; byte_index = byte_index + 1)
        if (byte_enable[byte_index])
          merged[byte_index*8 +: 8] = new_value[byte_index*8 +: 8];
      merge_wstrb = merged;
    end
  endfunction

  // ERROR_STATUS retains the legacy 0x01-0x0f software-visible error
  // namespace.  ABI2-only range/record failures use the v2 0x13 code.  The
  // DMA detail distinguishes endpoint R/B failures from protocol faults.
  function automatic logic [7:0] architectural_error_code(
    input abi2_runtime_error_t runtime_error,
    input logic                dma_source
  );
    begin
      if (dma_source && (runtime_error.detail == 8'h13)) begin
        architectural_error_code = 8'h03;
      end else if (dma_source && (runtime_error.detail == 8'h25)) begin
        architectural_error_code = 8'h04;
      end else begin
        unique case (runtime_error.error_class)
          ABI2_RUNTIME_ERROR_NONE:
            architectural_error_code = 8'h00;
          ABI2_RUNTIME_ERROR_BAD_JOB:
            architectural_error_code = 8'h01;
          ABI2_RUNTIME_ERROR_BAD_DESCRIPTOR:
            architectural_error_code = 8'h02;
          ABI2_RUNTIME_ERROR_BAD_PARAMETER,
          ABI2_RUNTIME_ERROR_WEIGHT_BOUNDS:
            architectural_error_code = 8'h13;
          ABI2_RUNTIME_ERROR_SPAD_BOUNDS:
            architectural_error_code = 8'h06;
          ABI2_RUNTIME_ERROR_DISPATCH:
            architectural_error_code = 8'h07;
          ABI2_RUNTIME_ERROR_NFU:
            architectural_error_code = 8'h08;
          ABI2_RUNTIME_ERROR_CIM:
            architectural_error_code = 8'h09;
          ABI2_RUNTIME_ERROR_POSTOP:
            architectural_error_code = 8'h0b;
          ABI2_RUNTIME_ERROR_PROTOCOL:
            architectural_error_code = 8'h05;
          ABI2_RUNTIME_ERROR_ABORTED:
            architectural_error_code = 8'h0e;
          default:
            architectural_error_code = 8'h0f;
        endcase
      end
    end
  endfunction

  function automatic logic address_is_local(input logic [11:0] address);
    begin
      unique case (address)
        REG_VERSION, REG_CONTROL, REG_STATUS, REG_ERROR_STATUS,
        REG_IRQ_ENABLE, REG_IRQ_STATUS, REG_IRQ_BATCH, REG_IRQ_TIMEOUT, REG_INPUT_ADDR_LO,
        REG_INPUT_ADDR_HI, REG_OUTPUT_ADDR_LO, REG_OUTPUT_ADDR_HI,
        REG_JOB_ID, REG_MODEL_ID, REG_MODEL_INFO, REG_TOTAL_CYCLES,
        REG_OP_CYCLES, REG_STALL_CYCLES, REG_DESC_INDEX,
        REG_DMA_CYCLES, REG_NFU_CYCLES, REG_CIM_CYCLES,
        REG_POSTOP_CYCLES, REG_ERROR_ADDR_LO, REG_ERROR_ADDR_HI,
        REG_DEBUG_CTRL, REG_DEBUG_STATUS, REG_MODEL_ABI_INFO,
        REG_MODEL_HASH_LO,
        REG_MODEL_HASH_HI, REG_PROGRAM_CTRL, REG_STAGING_COUNT,
        REG_PROGRAM_ID, REG_EXPECT_MODEL, REG_PROGRAM_PROFILE,
        REG_ACTIVE_INFO, REG_ACTIVE_GEN, REG_ACTIVE_ID,
        REG_STAGING_STATUS, REG_DESC_ERROR, REG_MODEL_CONTROL,
        REG_MODEL_STATUS, REG_MODEL_STAGE_ID, REG_MODEL_STAGE_PROFILE,
        REG_MODEL_PARAM_USED, REG_MODEL_LUT_USED,
        REG_MODEL_STAGE_HASH_LO, REG_MODEL_STAGE_HASH_HI,
        REG_WEIGHT_LOCATION, REG_WEIGHT_DATA, REG_WEIGHT_STRB,
        REG_WEIGHT_PUSH, REG_PARAMETER_LOCATION, REG_PARAMETER_DATA0,
        REG_PARAMETER_DATA1, REG_PARAMETER_DATA2, REG_PARAMETER_DATA3,
        REG_PARAMETER_PUSH, REG_LUT_LOCATION, REG_LUT_DATA,
        REG_LUT_PUSH: address_is_local = 1'b1;
        default:      address_is_local = 1'b0;
      endcase
    end
  endfunction

  function automatic logic address_is_writeable(input logic [11:0] address);
    begin
      unique case (address)
        REG_CONTROL, REG_IRQ_ENABLE, REG_IRQ_STATUS, REG_IRQ_BATCH, REG_IRQ_TIMEOUT, REG_INPUT_ADDR_LO,
        REG_INPUT_ADDR_HI, REG_OUTPUT_ADDR_LO, REG_OUTPUT_ADDR_HI,
        REG_JOB_ID, REG_DEBUG_CTRL, REG_PROGRAM_CTRL,
        REG_STAGING_COUNT, REG_PROGRAM_ID,
        REG_EXPECT_MODEL, REG_PROGRAM_PROFILE, REG_MODEL_CONTROL,
        REG_MODEL_STAGE_ID, REG_MODEL_STAGE_PROFILE, REG_MODEL_PARAM_USED,
        REG_MODEL_LUT_USED, REG_MODEL_STAGE_HASH_LO,
        REG_MODEL_STAGE_HASH_HI, REG_WEIGHT_LOCATION, REG_WEIGHT_DATA,
        REG_WEIGHT_STRB, REG_WEIGHT_PUSH, REG_PARAMETER_LOCATION,
        REG_PARAMETER_DATA0, REG_PARAMETER_DATA1, REG_PARAMETER_DATA2,
        REG_PARAMETER_DATA3, REG_PARAMETER_PUSH, REG_LUT_LOCATION,
        REG_LUT_DATA, REG_LUT_PUSH: address_is_writeable = 1'b1;
        default: address_is_writeable = 1'b0;
      endcase
    end
  endfunction

  assign address_aligned_c = cfg_req_addr_i[1:0] == 2'b00;
  assign address_is_desc_c = (cfg_req_addr_i >= DESC_STAGING_BASE) &&
                             (cfg_req_addr_i <= DESC_STAGING_LAST);
  assign address_mapped_c = address_is_desc_c ||
                            address_is_local(cfg_req_addr_i);
  assign address_writable_c = address_is_desc_c ||
                              address_is_writeable(cfg_req_addr_i);
  assign strobed_wdata_c = cfg_req_wdata_i & {
      {8{cfg_req_wstrb_i[3]}}, {8{cfg_req_wstrb_i[2]}},
      {8{cfg_req_wstrb_i[1]}}, {8{cfg_req_wstrb_i[0]}}};

  assign control_payload_legal_c = (strobed_wdata_c[31:3] == 0) &&
      ((strobed_wdata_c[2:0] == 3'b000) ||
       (strobed_wdata_c[2:0] == 3'b001) ||
       (strobed_wdata_c[2:0] == 3'b010) ||
       (strobed_wdata_c[2:0] == 3'b100));
  assign program_control_payload_legal_c =
      (strobed_wdata_c[31:2] == 0) &&
      (strobed_wdata_c[1:0] != 2'b11);
  assign model_control_payload_legal_c =
      (strobed_wdata_c[31:2] == 0) &&
      (strobed_wdata_c[1:0] != 2'b11);
  assign push_payload_legal_c = (strobed_wdata_c[31:1] == 0);

  assign request_is_start_c = cfg_req_write_i &&
      (cfg_req_addr_i == REG_CONTROL) && strobed_wdata_c[0];
  assign request_is_abort_c = cfg_req_write_i &&
      (cfg_req_addr_i == REG_CONTROL) && strobed_wdata_c[1];
  assign request_is_status_clear_c = cfg_req_write_i &&
      (cfg_req_addr_i == REG_CONTROL) && strobed_wdata_c[2];
  assign request_is_clear_c = cfg_req_write_i &&
      (cfg_req_addr_i == REG_PROGRAM_CTRL) && strobed_wdata_c[0];
  assign request_is_commit_c = cfg_req_write_i &&
      (cfg_req_addr_i == REG_PROGRAM_CTRL) && strobed_wdata_c[1];
  assign request_is_model_clear_c = cfg_req_write_i &&
      (cfg_req_addr_i == REG_MODEL_CONTROL) && strobed_wdata_c[0];
  assign request_is_model_publish_c = cfg_req_write_i &&
      (cfg_req_addr_i == REG_MODEL_CONTROL) && strobed_wdata_c[1];
  assign request_is_weight_push_c = cfg_req_write_i &&
      (cfg_req_addr_i == REG_WEIGHT_PUSH) && strobed_wdata_c[0];
  assign request_is_parameter_push_c = cfg_req_write_i &&
      (cfg_req_addr_i == REG_PARAMETER_PUSH) && strobed_wdata_c[0];
  assign request_is_lut_push_c = cfg_req_write_i &&
      (cfg_req_addr_i == REG_LUT_PUSH) && strobed_wdata_c[0];

  assign load_eligible_c = !core_busy_i && !dma_busy_i &&
                           !dma_axi_outstanding_i;
  assign program_compatible_c = program_valid_q && model_valid_q &&
      (active_model_id_q == model_stage_id_q) &&
      (active_profile_q == model_stage_profile_q);
  assign input_end_c = {1'b0, input_addr_q} + 65'd4040;
  assign output_end_c = {1'b0, output_addr_q} + 65'd16;
  assign commit_eligible_c = load_eligible_c && model_valid_q &&
      (staging_count_q == PRODUCTION_DESCRIPTOR_COUNT) &&
      (staging_program_id_q != 0) &&
      (staging_expected_model_q == model_stage_id_q) &&
      (staging_profile_q == model_stage_profile_q) &&
      (staging_profile_q == NUMERIC_PROFILE_W8A8_SYM_RNE);
  assign start_eligible_c = load_eligible_c && core_start_ready_i &&
      dma_job_ready_i && program_compatible_c &&
      (active_count_q == PRODUCTION_DESCRIPTOR_COUNT) &&
      (model_stage_parameter_used_q == REQUIRED_PARAMETER_RECORDS) &&
      (model_stage_lut_used_q == REQUIRED_LUT_BYTES) &&
      (input_addr_q != 0) && (output_addr_q != 0) &&
      (input_addr_q[2:0] == 3'b000) &&
      (output_addr_q[2:0] == 3'b000) &&
      !input_end_c[64] && !output_end_c[64];
  assign model_publish_eligible_c = load_eligible_c &&
      (model_stage_id_q != 0) &&
      (model_stage_profile_q == NUMERIC_PROFILE_W8A8_SYM_RNE) &&
      (model_stage_parameter_used_q == REQUIRED_PARAMETER_RECORDS) &&
      (model_stage_lut_used_q == REQUIRED_LUT_BYTES);

  always_comb begin
    if (!load_eligible_c || !model_valid_q ||
        (staging_program_id_q == 0))
      local_commit_detail_c = 4'h1;
    else if (staging_count_q != PRODUCTION_DESCRIPTOR_COUNT)
      local_commit_detail_c = 4'h2;
    else if (staging_expected_model_q != model_stage_id_q)
      local_commit_detail_c = 4'h5;
    else if ((staging_profile_q != model_stage_profile_q) ||
             (staging_profile_q != NUMERIC_PROFILE_W8A8_SYM_RNE))
      local_commit_detail_c = 4'h6;
    else
      local_commit_detail_c = 4'hf;
  end

  always_comb begin
    local_request_error_c = !address_aligned_c || !address_mapped_c ||
        (cfg_req_write_i && !address_writable_c);
    if (cfg_req_write_i && (cfg_req_addr_i == REG_CONTROL))
      local_request_error_c = local_request_error_c ||
                              !control_payload_legal_c;
    if (cfg_req_write_i && (cfg_req_addr_i == REG_PROGRAM_CTRL))
      local_request_error_c = local_request_error_c ||
                              !program_control_payload_legal_c;
    if (cfg_req_write_i && (cfg_req_addr_i == REG_MODEL_CONTROL))
      local_request_error_c = local_request_error_c ||
                              !model_control_payload_legal_c;
    if (cfg_req_write_i &&
        ((cfg_req_addr_i == REG_IRQ_ENABLE) ||
         (cfg_req_addr_i == REG_IRQ_STATUS)))
      local_request_error_c = local_request_error_c ||
                              ((strobed_wdata_c & (STREAM_RESULT_IRQ ? 32'hfffffffc : 32'hfffffffe)) != 0);
    if ((cfg_req_addr_i == REG_IRQ_BATCH) || (cfg_req_addr_i == REG_IRQ_TIMEOUT)) begin
      local_request_error_c = local_request_error_c || !STREAM_RESULT_IRQ;
      if(cfg_req_write_i) local_request_error_c = local_request_error_c || !load_eligible_c;
      if(cfg_req_write_i && cfg_req_addr_i==REG_IRQ_BATCH)
        local_request_error_c = local_request_error_c || (merge_wstrb(stream_batch_q,cfg_req_wdata_i,cfg_req_wstrb_i)==0) ||
          (merge_wstrb(stream_batch_q,cfg_req_wdata_i,cfg_req_wstrb_i)>65535);
    end
    if (cfg_req_write_i && (cfg_req_addr_i == REG_DEBUG_CTRL))
      local_request_error_c = local_request_error_c ||
                              (strobed_wdata_c[31:2] != 0);
    if (request_is_start_c)
      local_request_error_c = local_request_error_c || !start_eligible_c;
    if (request_is_abort_c)
      local_request_error_c = local_request_error_c || !core_busy_i ||
                              core_completion_valid_i || dma_result_valid_i;
    if (request_is_status_clear_c)
      local_request_error_c = local_request_error_c ||
                              core_busy_i || dma_busy_i;
    if (request_is_commit_c)
      local_request_error_c = local_request_error_c || !commit_eligible_c;
    if (request_is_model_publish_c)
      local_request_error_c = local_request_error_c ||
                              !model_publish_eligible_c;
    if (request_is_weight_push_c)
      local_request_error_c = local_request_error_c || !push_payload_legal_c ||
                              !load_eligible_c || (weight_strb_q == 0);
    if (request_is_parameter_push_c || request_is_lut_push_c)
      local_request_error_c = local_request_error_c || !push_payload_legal_c ||
                              !load_eligible_c;
    if (request_is_lut_push_c)
      local_request_error_c = local_request_error_c ||
                              (lut_addr_q >= LUT_BACKING_SECTION_BYTES);

    // Job addresses and model staging state cannot change underneath a job.
    if (cfg_req_write_i && (core_busy_i || dma_busy_i)) begin
      unique case (cfg_req_addr_i)
        REG_INPUT_ADDR_LO, REG_INPUT_ADDR_HI, REG_OUTPUT_ADDR_LO,
        REG_OUTPUT_ADDR_HI, REG_JOB_ID, REG_MODEL_CONTROL,
        REG_MODEL_STAGE_ID, REG_MODEL_STAGE_PROFILE, REG_MODEL_PARAM_USED,
        REG_MODEL_LUT_USED, REG_MODEL_STAGE_HASH_LO,
        REG_MODEL_STAGE_HASH_HI, REG_WEIGHT_LOCATION, REG_WEIGHT_DATA,
        REG_WEIGHT_STRB, REG_WEIGHT_PUSH, REG_PARAMETER_LOCATION,
        REG_PARAMETER_DATA0, REG_PARAMETER_DATA1, REG_PARAMETER_DATA2,
        REG_PARAMETER_DATA3, REG_PARAMETER_PUSH, REG_LUT_LOCATION,
        REG_LUT_DATA, REG_LUT_PUSH:
          local_request_error_c = 1'b1;
        default: begin end
      endcase
    end
  end

  always_comb begin
    local_read_data_c = 32'b0;
    unique case (cfg_req_addr_i)
      REG_VERSION: local_read_data_c = ABI2_VERSION;
      REG_CONTROL: local_read_data_c = 32'b0;
      REG_STATUS: begin
        local_read_data_c[0] = core_busy_i || dma_busy_i;
        local_read_data_c[1] = done_sticky_q;
        local_read_data_c[2] = error_sticky_q;
        local_read_data_c[3] = 1'b0; // FATAL is not implemented in this cut.
        local_read_data_c[4] = model_valid_q;
        local_read_data_c[5] = aborting_q || dma_abort_active_i;
        local_read_data_c[6] = irq_pending_q | stream_irq_pending_q;
        local_read_data_c[7] = program_compatible_c;
        local_read_data_c[8] = program_valid_q;
      end
      REG_ERROR_STATUS: begin
        local_read_data_c[7:0] = architectural_error_code(
            visible_error_q, visible_error_source_q == 4'd1);
        local_read_data_c[15:8] = {
            1'b0, visible_error_q.descriptor_index};
        local_read_data_c[23:16] = visible_controller_state_q;
        local_read_data_c[31:24] = visible_error_q.detail;
      end
      REG_IRQ_BATCH: local_read_data_c = stream_batch_q;
      REG_IRQ_TIMEOUT: local_read_data_c = stream_timeout_q;
      REG_IRQ_ENABLE: local_read_data_c[1:0] = {stream_irq_enable_q,irq_enable_q};
      REG_IRQ_STATUS: local_read_data_c[1:0] = {stream_irq_pending_q,irq_pending_q};
      REG_INPUT_ADDR_LO: local_read_data_c = input_addr_q[31:0];
      REG_INPUT_ADDR_HI: local_read_data_c = input_addr_q[63:32];
      REG_OUTPUT_ADDR_LO: local_read_data_c = output_addr_q[31:0];
      REG_OUTPUT_ADDR_HI: local_read_data_c = output_addr_q[63:32];
      REG_JOB_ID: local_read_data_c[15:0] = job_id_q;
      REG_MODEL_ID: local_read_data_c = model_valid_q ? model_stage_id_q : 0;
      REG_MODEL_INFO: begin
        local_read_data_c[7:0] = active_count_q;
        local_read_data_c[11:8] = 4'd1;
        local_read_data_c[15:12] = 4'd4;
        local_read_data_c[23:16] = model_stage_profile_q;
      end
      REG_TOTAL_CYCLES: local_read_data_c = total_cycles_q;
      // The core does not yet export the frozen per-engine cycle telemetry.
      // Keep the legacy RO offsets and return a deterministic zero rather
      // than reusing them for incompatible counter meanings.
      REG_OP_CYCLES: local_read_data_c = 32'b0;
      REG_STALL_CYCLES: local_read_data_c = 32'b0;
      REG_DESC_INDEX: begin
        if (error_sticky_q)
          local_read_data_c[6:0] = visible_error_q.descriptor_index;
        else if (visible_retired_q != 0)
          local_read_data_c[6:0] = visible_retired_q - 1'b1;
      end
      REG_DMA_CYCLES: local_read_data_c = dma_cycles_q;
      REG_NFU_CYCLES: local_read_data_c = 32'b0;
      REG_CIM_CYCLES: local_read_data_c = 32'b0;
      REG_POSTOP_CYCLES: local_read_data_c = 32'b0;
      REG_ERROR_ADDR_LO: local_read_data_c = visible_error_address_q[31:0];
      REG_ERROR_ADDR_HI: local_read_data_c = visible_error_address_q[63:32];
      REG_DEBUG_CTRL: local_read_data_c[1:0] = debug_ctrl_q;
      REG_DEBUG_STATUS: begin
        local_read_data_c[0] = core_start_ready_i;
        local_read_data_c[1] = dma_job_ready_i;
        local_read_data_c[2] = desc_cfg_req_ready_i;
        local_read_data_c[3] = desc_commit_ready_i;
        local_read_data_c[4] = weight_load_ready_i;
        local_read_data_c[5] = parameter_load_ready_i;
        local_read_data_c[6] = lut_load_ready_i;
        local_read_data_c[7] = combined_result_c;
        local_read_data_c[11:8] = core_phase_i;
        local_read_data_c[12] = result_pending_q;
        local_read_data_c[13] = core_irq_i;
        local_read_data_c[14] = dma_axi_outstanding_i;
        local_read_data_c[19:16] = visible_error_source_q;
      end
      REG_MODEL_ABI_INFO: local_read_data_c = {
          NUMERIC_PROFILE_W8A8_SYM_RNE, PARAMETER_ABI_MAJOR[7:0],
          DESCRIPTOR_ABI_MAJOR[7:0], IMAGE_ABI_MAJOR[7:0]};
      REG_MODEL_HASH_LO: local_read_data_c = model_active_hash_lo_q;
      REG_MODEL_HASH_HI: local_read_data_c = model_active_hash_hi_q;
      REG_PROGRAM_CTRL: local_read_data_c = 32'b0;
      REG_STAGING_COUNT: local_read_data_c[6:0] = staging_count_q;
      REG_PROGRAM_ID: local_read_data_c = staging_program_id_q;
      REG_EXPECT_MODEL: local_read_data_c = staging_expected_model_q;
      REG_PROGRAM_PROFILE: local_read_data_c[7:0] = staging_profile_q;
      REG_ACTIVE_INFO: begin
        local_read_data_c[7:0] = active_count_q;
        local_read_data_c[8] = active_bank_q;
        local_read_data_c[9] = program_valid_q;
        local_read_data_c[23:16] = active_profile_q;
      end
      REG_ACTIVE_GEN: local_read_data_c = active_generation_q;
      REG_ACTIVE_ID: local_read_data_c = active_program_id_q;
      REG_STAGING_STATUS: begin
        local_read_data_c[6:0] = staging_count_q;
        local_read_data_c[8] = desc_staging_clear_ready_i;
        local_read_data_c[9] = desc_commit_ready_i;
        local_read_data_c[10] = state_q == CFG_COMMIT_RSP;
        local_read_data_c[23:16] = staging_profile_q;
      end
      REG_DESC_ERROR: begin
        local_read_data_c[3:0] = desc_error_detail_q;
        local_read_data_c[8] = desc_error_valid_q;
      end
      REG_MODEL_CONTROL: local_read_data_c = 32'b0;
      REG_MODEL_STATUS: begin
        local_read_data_c[0] = model_valid_q;
        local_read_data_c[1] = load_eligible_c;
        local_read_data_c[2] = weight_load_ready_i;
        local_read_data_c[3] = parameter_load_ready_i;
        local_read_data_c[4] = lut_load_ready_i;
      end
      REG_MODEL_STAGE_ID: local_read_data_c = model_stage_id_q;
      REG_MODEL_STAGE_PROFILE: local_read_data_c[7:0] =
          model_stage_profile_q;
      REG_MODEL_PARAM_USED: local_read_data_c[11:0] =
          model_stage_parameter_used_q;
      REG_MODEL_LUT_USED: local_read_data_c[12:0] = model_stage_lut_used_q;
      REG_MODEL_STAGE_HASH_LO: local_read_data_c = model_stage_hash_lo_q;
      REG_MODEL_STAGE_HASH_HI: local_read_data_c = model_stage_hash_hi_q;
      REG_WEIGHT_LOCATION: begin
        local_read_data_c[1:0] = weight_bank_q;
        local_read_data_c[10:2] = weight_row_q;
      end
      REG_WEIGHT_DATA: local_read_data_c = weight_data_q;
      REG_WEIGHT_STRB: local_read_data_c[3:0] = weight_strb_q;
      REG_WEIGHT_PUSH: local_read_data_c = 32'b0;
      REG_PARAMETER_LOCATION: begin
        local_read_data_c[1:0] = parameter_bank_q;
        local_read_data_c[10:2] = parameter_row_q;
      end
      REG_PARAMETER_DATA0: local_read_data_c = parameter_data_q[31:0];
      REG_PARAMETER_DATA1: local_read_data_c = parameter_data_q[63:32];
      REG_PARAMETER_DATA2: local_read_data_c = parameter_data_q[95:64];
      REG_PARAMETER_DATA3: local_read_data_c = parameter_data_q[127:96];
      REG_PARAMETER_PUSH: local_read_data_c = 32'b0;
      REG_LUT_LOCATION: local_read_data_c[11:0] = lut_addr_q;
      REG_LUT_DATA: local_read_data_c[7:0] = lut_data_q;
      REG_LUT_PUSH: local_read_data_c = 32'b0;
      default: local_read_data_c = 32'b0;
    endcase
  end

  // Requests which have a downstream multi-cycle response borrow its READY.
  always_comb begin
    cfg_req_ready_o = 1'b0;
    if (state_q == CFG_IDLE) begin
      if (!address_aligned_c || !address_mapped_c) begin
        cfg_req_ready_o = 1'b1;
      end else if (address_is_desc_c) begin
        cfg_req_ready_o = desc_cfg_req_ready_i;
      end else if (request_is_commit_c && program_control_payload_legal_c &&
                   commit_eligible_c) begin
        cfg_req_ready_o = desc_commit_ready_i;
      end else if (request_is_clear_c && program_control_payload_legal_c) begin
        cfg_req_ready_o = desc_staging_clear_ready_i;
      end else if (request_is_weight_push_c && push_payload_legal_c &&
                   load_eligible_c && (weight_strb_q != 0)) begin
        cfg_req_ready_o = weight_load_ready_i;
      end else if (request_is_parameter_push_c && push_payload_legal_c &&
                   load_eligible_c) begin
        cfg_req_ready_o = parameter_load_ready_i;
      end else if (request_is_lut_push_c && push_payload_legal_c &&
                   load_eligible_c &&
                   (lut_addr_q < LUT_BACKING_SECTION_BYTES)) begin
        cfg_req_ready_o = lut_load_ready_i;
      end else if (request_is_start_c && control_payload_legal_c &&
                   start_eligible_c) begin
        cfg_req_ready_o = job_start_ready_i;
      end else begin
        cfg_req_ready_o = 1'b1;
      end
    end
  end

  assign desc_cfg_req_valid_o = rst_ni && !flush_i &&
      (state_q == CFG_IDLE) && cfg_req_valid_i && address_aligned_c &&
      address_is_desc_c;
  assign desc_cfg_req_write_o = cfg_req_write_i;
  assign desc_cfg_index_o =
      (cfg_req_addr_i - DESC_STAGING_BASE) >> 4;
  assign desc_cfg_word_index_o = cfg_req_addr_i[3:2];
  assign desc_cfg_wdata_o = cfg_req_wdata_i;
  assign desc_cfg_wstrb_o = cfg_req_wstrb_i;
  assign desc_cfg_rsp_ready_o = (state_q == CFG_DESC_RSP) &&
                                cfg_rsp_ready_i;

  assign desc_staging_clear_valid_o = rst_ni && !flush_i &&
      (state_q == CFG_IDLE) && cfg_req_valid_i && address_aligned_c &&
      request_is_clear_c && program_control_payload_legal_c;
  assign desc_commit_valid_o = rst_ni && !flush_i &&
      (state_q == CFG_IDLE) && cfg_req_valid_i && address_aligned_c &&
      request_is_commit_c && program_control_payload_legal_c &&
      commit_eligible_c;
  assign desc_commit_count_o = staging_count_q;
  assign desc_commit_program_id_o = staging_program_id_q;
  assign desc_commit_model_id_o = staging_expected_model_q;
  assign desc_commit_profile_o = staging_profile_q;
  assign desc_commit_rsp_ready_o = (state_q == CFG_COMMIT_RSP) &&
                                   cfg_rsp_ready_i;

  assign weight_load_valid_o = rst_ni && !flush_i &&
      (state_q == CFG_IDLE) && cfg_req_valid_i && address_aligned_c &&
      request_is_weight_push_c && push_payload_legal_c && load_eligible_c &&
      (weight_strb_q != 0);
  assign weight_load_bank_o = weight_bank_q;
  assign weight_load_row_o = weight_row_q;
  assign weight_load_data_o = weight_data_q;
  assign weight_load_strb_o = weight_strb_q;
  assign parameter_load_valid_o = rst_ni && !flush_i &&
      (state_q == CFG_IDLE) && cfg_req_valid_i && address_aligned_c &&
      request_is_parameter_push_c && push_payload_legal_c && load_eligible_c;
  assign parameter_load_bank_o = parameter_bank_q;
  assign parameter_load_row_o = parameter_row_q;
  assign parameter_load_data_o = parameter_data_q;
  assign lut_load_valid_o = rst_ni && !flush_i &&
      (state_q == CFG_IDLE) && cfg_req_valid_i && address_aligned_c &&
      request_is_lut_push_c && push_payload_legal_c && load_eligible_c &&
      (lut_addr_q < LUT_BACKING_SECTION_BYTES);
  assign lut_load_addr_o = lut_addr_q;
  assign lut_load_data_o = lut_data_q;

  assign job_start_valid_o = rst_ni && !flush_i &&
      (state_q == CFG_IDLE) && cfg_req_valid_i && address_aligned_c &&
      request_is_start_c && control_payload_legal_c && start_eligible_c;
  assign job_id_o = job_id_q;
  assign input_addr_o = input_addr_q;
  assign output_addr_o = output_addr_q;

  assign model_image_valid_o = model_valid_q;
  assign model_id_o = model_stage_id_q;
  assign model_numeric_profile_o = model_stage_profile_q;
  assign model_parameter_used_records_o = model_stage_parameter_used_q;
  assign model_lut_used_bytes_o = model_stage_lut_used_q;

  assign combined_result_c = core_completion_valid_i && dma_result_valid_i;
  assign core_completion_ready_o = combined_result_c && !result_pending_q;
  assign dma_result_ready_o = combined_result_c && !result_pending_q;
  assign irq_o = (irq_enable_q && irq_pending_q) ||
                 (stream_irq_enable_q && stream_irq_pending_q);
  assign debug_trace_enable_o = debug_ctrl_q[0];
  assign local_handshake = cfg_req_valid_i && cfg_req_ready_o &&
                           (state_q == CFG_IDLE);

  always_comb begin
    cfg_rsp_valid_o = 1'b0;
    cfg_rsp_rdata_o = 32'b0;
    cfg_rsp_error_o = 1'b0;
    unique case (state_q)
      CFG_LOCAL_RSP: begin
        cfg_rsp_valid_o = 1'b1;
        cfg_rsp_rdata_o = local_rsp_rdata_q;
        cfg_rsp_error_o = local_rsp_error_q;
      end
      CFG_DESC_RSP: begin
        cfg_rsp_valid_o = desc_cfg_rsp_valid_i;
        cfg_rsp_rdata_o = desc_cfg_rsp_rdata_i;
        cfg_rsp_error_o = desc_cfg_rsp_error_i;
      end
      CFG_COMMIT_RSP: begin
        cfg_rsp_valid_o = desc_commit_rsp_valid_i;
        cfg_rsp_rdata_o[3:0] = desc_commit_rsp_detail_i;
        cfg_rsp_error_o = desc_commit_rsp_error_i;
      end
      default: begin end
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    logic [31:0] merged_value;
    if (!rst_ni) begin
      state_q <= CFG_IDLE;
      local_rsp_rdata_q <= 32'b0;
      local_rsp_error_q <= 1'b0;
      input_addr_q <= 64'b0;
      output_addr_q <= 64'b0;
      job_id_q <= '0;
      stream_batch_q <= 32'd10;
      stream_timeout_q <= 0;
      irq_enable_q <= 1'b0;
      stream_irq_enable_q <= 1'b0;
      irq_pending_q <= 1'b0;
      stream_irq_pending_q <= 1'b0;
      done_sticky_q <= 1'b0;
      error_sticky_q <= 1'b0;
      aborting_q <= 1'b0;
      result_pending_q <= 1'b0;
      visible_error_q <= '0;
      visible_error_address_q <= 64'b0;
      visible_error_source_q <= 4'b0;
      visible_controller_state_q <= 8'b0;
      visible_final_role_q <= 1'b0;
      visible_job_id_q <= '0;
      visible_retired_q <= '0;
      visible_cim_q <= '0;
      visible_nfu_q <= '0;
      visible_barriers_q <= '0;
      visible_swaps_q <= '0;
      staging_program_id_q <= 32'b0;
      staging_expected_model_q <= 32'b0;
      staging_profile_q <= NUMERIC_PROFILE_W8A8_SYM_RNE;
      staging_count_q <= '0;
      program_valid_q <= 1'b0;
      active_bank_q <= 1'b0;
      active_count_q <= '0;
      active_generation_q <= 32'b0;
      active_program_id_q <= 32'b0;
      active_model_id_q <= 32'b0;
      active_profile_q <= 8'b0;
      desc_error_valid_q <= 1'b0;
      desc_error_detail_q <= 4'b0;
      commit_result_seen_q <= 1'b0;
      model_valid_q <= 1'b0;
      model_stage_id_q <= 32'b0;
      model_stage_profile_q <= NUMERIC_PROFILE_W8A8_SYM_RNE;
      model_stage_parameter_used_q <= 12'b0;
      model_stage_lut_used_q <= 13'b0;
      model_stage_hash_lo_q <= 32'b0;
      model_stage_hash_hi_q <= 32'b0;
      model_active_hash_lo_q <= 32'b0;
      model_active_hash_hi_q <= 32'b0;
      weight_bank_q <= 2'b0;
      weight_row_q <= 9'b0;
      weight_data_q <= 32'b0;
      weight_strb_q <= 4'hf;
      parameter_bank_q <= 2'b0;
      parameter_row_q <= 9'b0;
      parameter_data_q <= 128'b0;
      lut_addr_q <= 12'b0;
      lut_data_q <= 8'b0;
      total_cycles_q <= 32'b0;
      dma_cycles_q <= 32'b0;
      debug_ctrl_q <= 2'b0;
      job_observed_active_q <= 1'b0;
      soft_abort_pulse_o <= 1'b0;
    end else if (flush_i) begin
      // Active program/model mirrors intentionally survive hard flush exactly
      // as the core's descriptor/model memories do.  Only transaction/result
      // state is cancelled.
      state_q <= CFG_IDLE;
      local_rsp_rdata_q <= 32'b0;
      local_rsp_error_q <= 1'b0;
      irq_pending_q <= 1'b0;
      stream_irq_pending_q <= 1'b0;
      done_sticky_q <= 1'b0;
      error_sticky_q <= 1'b0;
      aborting_q <= 1'b0;
      result_pending_q <= 1'b0;
      visible_error_q <= '0;
      visible_error_address_q <= 64'b0;
      visible_error_source_q <= 4'b0;
      visible_controller_state_q <= 8'b0;
      job_observed_active_q <= 1'b0;
      soft_abort_pulse_o <= 1'b0;
      commit_result_seen_q <= 1'b0;
      // The descriptor store publishes one cycle before presenting its
      // response.  Preserve a just-published mirror even when flush cancels
      // the bus response in that following cycle.
      if ((state_q == CFG_COMMIT_RSP) && desc_commit_rsp_valid_i &&
          !commit_result_seen_q && !desc_commit_rsp_error_i) begin
        program_valid_q <= 1'b1;
        active_bank_q <= ~active_bank_q;
        active_count_q <= staging_count_q;
        active_generation_q <= active_generation_q + 1'b1;
        active_program_id_q <= staging_program_id_q;
        active_model_id_q <= staging_expected_model_q;
        active_profile_q <= staging_profile_q;
        staging_count_q <= '0;
        staging_program_id_q <= 32'b0;
        staging_expected_model_q <= 32'b0;
        staging_profile_q <= NUMERIC_PROFILE_W8A8_SYM_RNE;
      end
    end else begin
      soft_abort_pulse_o <= 1'b0;

      if (job_observed_active_q && !debug_ctrl_q[1])
        total_cycles_q <= total_cycles_q + 1'b1;
      if (job_observed_active_q && dma_busy_i && !debug_ctrl_q[1])
        dma_cycles_q <= dma_cycles_q + 1'b1;

      unique case (state_q)
        CFG_IDLE: begin
          if (local_handshake) begin
            if (address_is_desc_c && address_aligned_c) begin
              state_q <= CFG_DESC_RSP;
            end else if (request_is_commit_c &&
                         program_control_payload_legal_c &&
                         commit_eligible_c) begin
              commit_result_seen_q <= 1'b0;
              state_q <= CFG_COMMIT_RSP;
            end else if (request_is_weight_push_c && !local_request_error_c) begin
              model_valid_q <= 1'b0;
              state_q <= CFG_WEIGHT_WAIT;
            end else if (request_is_parameter_push_c &&
                         !local_request_error_c) begin
              model_valid_q <= 1'b0;
              state_q <= CFG_PARAMETER_WAIT;
            end else if (request_is_lut_push_c && !local_request_error_c) begin
              model_valid_q <= 1'b0;
              state_q <= CFG_LUT_WAIT;
            end else begin
              local_rsp_rdata_q <= (cfg_req_write_i ||
                                     local_request_error_c) ?
                                    32'b0 : local_read_data_c;
              local_rsp_error_q <= local_request_error_c;
              state_q <= CFG_LOCAL_RSP;
            end
          end
        end

        CFG_LOCAL_RSP: begin
          if (cfg_rsp_valid_o && cfg_rsp_ready_i)
            state_q <= CFG_IDLE;
        end

        CFG_DESC_RSP: begin
          if (desc_cfg_rsp_valid_i && desc_cfg_rsp_ready_o)
            state_q <= CFG_IDLE;
        end

        CFG_COMMIT_RSP: begin
          if (desc_commit_rsp_valid_i && !commit_result_seen_q) begin
            commit_result_seen_q <= 1'b1;
            desc_error_valid_q <= desc_commit_rsp_error_i;
            desc_error_detail_q <= desc_commit_rsp_detail_i;
            if (!desc_commit_rsp_error_i) begin
              program_valid_q <= 1'b1;
              active_bank_q <= ~active_bank_q;
              active_count_q <= staging_count_q;
              active_generation_q <= active_generation_q + 1'b1;
              active_program_id_q <= staging_program_id_q;
              active_model_id_q <= staging_expected_model_q;
              active_profile_q <= staging_profile_q;
              // The former active bank is now staging.  Do not let its old
              // metadata authorize an accidental second publication.
              staging_count_q <= '0;
              staging_program_id_q <= 32'b0;
              staging_expected_model_q <= 32'b0;
              staging_profile_q <= NUMERIC_PROFILE_W8A8_SYM_RNE;
            end
          end
          if (desc_commit_rsp_valid_i && desc_commit_rsp_ready_o) begin
            state_q <= CFG_IDLE;
          end
        end

        CFG_WEIGHT_WAIT: begin
          if (weight_load_commit_i) begin
            local_rsp_rdata_q <= 32'b0;
            local_rsp_error_q <= 1'b0;
            state_q <= CFG_LOCAL_RSP;
          end
        end

        CFG_PARAMETER_WAIT: begin
          if (parameter_load_commit_i) begin
            local_rsp_rdata_q <= 32'b0;
            local_rsp_error_q <= 1'b0;
            state_q <= CFG_LOCAL_RSP;
          end
        end

        CFG_LUT_WAIT: begin
          if (lut_load_commit_i || lut_load_bounds_error_i) begin
            local_rsp_rdata_q <= 32'b0;
            local_rsp_error_q <= lut_load_bounds_error_i;
            state_q <= CFG_LOCAL_RSP;
          end
        end

        default: state_q <= CFG_IDLE;
      endcase

      if (local_handshake && !local_request_error_c && cfg_req_write_i) begin
        unique case (cfg_req_addr_i)
          REG_CONTROL: begin
            if (request_is_abort_c)
              soft_abort_pulse_o <= 1'b1;
            if (request_is_abort_c)
              aborting_q <= 1'b1;
            if (request_is_status_clear_c) begin
              done_sticky_q <= 1'b0;
              error_sticky_q <= 1'b0;
              result_pending_q <= 1'b0;
              visible_error_q <= '0;
              visible_error_address_q <= 64'b0;
              visible_error_source_q <= 4'b0;
              visible_controller_state_q <= 8'b0;
              aborting_q <= 1'b0;
            end
            if (request_is_start_c) begin
              done_sticky_q <= 1'b0;
              error_sticky_q <= 1'b0;
              result_pending_q <= 1'b0;
              irq_pending_q <= 1'b0;
              stream_irq_pending_q <= 1'b0;
              visible_error_q <= '0;
              visible_error_address_q <= 64'b0;
              visible_error_source_q <= 4'b0;
              visible_controller_state_q <= 8'b0;
              aborting_q <= 1'b0;
              total_cycles_q <= 32'b0;
              dma_cycles_q <= 32'b0;
              job_observed_active_q <= 1'b1;
            end
          end
          REG_IRQ_BATCH: stream_batch_q <= merge_wstrb(stream_batch_q,cfg_req_wdata_i,cfg_req_wstrb_i);
          REG_IRQ_TIMEOUT: stream_timeout_q <= merge_wstrb(stream_timeout_q,cfg_req_wdata_i,cfg_req_wstrb_i);
          REG_IRQ_ENABLE: begin
            merged_value = merge_wstrb({30'b0, stream_irq_enable_q, irq_enable_q},
                                       cfg_req_wdata_i, cfg_req_wstrb_i);
            irq_enable_q <= merged_value[0];
            stream_irq_enable_q <= STREAM_RESULT_IRQ && merged_value[1];
          end
          REG_IRQ_STATUS: begin
            if (cfg_req_wstrb_i[0] && cfg_req_wdata_i[0])
              irq_pending_q <= 1'b0;
            if (STREAM_RESULT_IRQ && cfg_req_wstrb_i[0] && cfg_req_wdata_i[1])
              stream_irq_pending_q <= 1'b0;
          end
          REG_INPUT_ADDR_LO:
            input_addr_q[31:0] <= merge_wstrb(input_addr_q[31:0],
                cfg_req_wdata_i, cfg_req_wstrb_i);
          REG_INPUT_ADDR_HI:
            input_addr_q[63:32] <= merge_wstrb(input_addr_q[63:32],
                cfg_req_wdata_i, cfg_req_wstrb_i);
          REG_OUTPUT_ADDR_LO:
            output_addr_q[31:0] <= merge_wstrb(output_addr_q[31:0],
                cfg_req_wdata_i, cfg_req_wstrb_i);
          REG_OUTPUT_ADDR_HI:
            output_addr_q[63:32] <= merge_wstrb(output_addr_q[63:32],
                cfg_req_wdata_i, cfg_req_wstrb_i);
          REG_JOB_ID: begin
            merged_value = merge_wstrb({16'b0, job_id_q},
                                       cfg_req_wdata_i, cfg_req_wstrb_i);
            job_id_q <= merged_value[15:0];
          end
          REG_DEBUG_CTRL: begin
            merged_value = merge_wstrb({30'b0, debug_ctrl_q},
                                       cfg_req_wdata_i, cfg_req_wstrb_i);
            debug_ctrl_q <= merged_value[1:0];
          end
          REG_STAGING_COUNT: begin
            merged_value = merge_wstrb({25'b0, staging_count_q},
                                       cfg_req_wdata_i, cfg_req_wstrb_i);
            staging_count_q <= merged_value[ABI2_DESC_INDEX_WIDTH-1:0];
          end
          REG_PROGRAM_ID:
            staging_program_id_q <= merge_wstrb(staging_program_id_q,
                cfg_req_wdata_i, cfg_req_wstrb_i);
          REG_EXPECT_MODEL:
            staging_expected_model_q <= merge_wstrb(
                staging_expected_model_q, cfg_req_wdata_i, cfg_req_wstrb_i);
          REG_PROGRAM_PROFILE: begin
            merged_value = merge_wstrb({24'b0, staging_profile_q},
                                       cfg_req_wdata_i, cfg_req_wstrb_i);
            staging_profile_q <= merged_value[7:0];
          end
          REG_MODEL_CONTROL: begin
            if (request_is_model_clear_c)
              model_valid_q <= 1'b0;
            if (request_is_model_publish_c) begin
              model_valid_q <= 1'b1;
              model_active_hash_lo_q <= model_stage_hash_lo_q;
              model_active_hash_hi_q <= model_stage_hash_hi_q;
            end
          end
          REG_MODEL_STAGE_ID: begin
            model_stage_id_q <= merge_wstrb(model_stage_id_q,
                cfg_req_wdata_i, cfg_req_wstrb_i);
            // D04: an empty byte write must not invalidate a published model.
            if (|cfg_req_wstrb_i) model_valid_q <= 1'b0;
          end
          REG_MODEL_STAGE_PROFILE: begin
            merged_value = merge_wstrb({24'b0, model_stage_profile_q},
                                       cfg_req_wdata_i, cfg_req_wstrb_i);
            model_stage_profile_q <= merged_value[7:0];
            if (|cfg_req_wstrb_i) model_valid_q <= 1'b0;
          end
          REG_MODEL_PARAM_USED: begin
            merged_value = merge_wstrb({20'b0,
                model_stage_parameter_used_q}, cfg_req_wdata_i,
                cfg_req_wstrb_i);
            model_stage_parameter_used_q <= merged_value[11:0];
            if (|cfg_req_wstrb_i) model_valid_q <= 1'b0;
          end
          REG_MODEL_LUT_USED: begin
            merged_value = merge_wstrb({19'b0, model_stage_lut_used_q},
                                       cfg_req_wdata_i, cfg_req_wstrb_i);
            model_stage_lut_used_q <= merged_value[12:0];
            if (|cfg_req_wstrb_i) model_valid_q <= 1'b0;
          end
          REG_MODEL_STAGE_HASH_LO: begin
            model_stage_hash_lo_q <= merge_wstrb(model_stage_hash_lo_q,
                cfg_req_wdata_i, cfg_req_wstrb_i);
            if (|cfg_req_wstrb_i) model_valid_q <= 1'b0;
          end
          REG_MODEL_STAGE_HASH_HI: begin
            model_stage_hash_hi_q <= merge_wstrb(model_stage_hash_hi_q,
                cfg_req_wdata_i, cfg_req_wstrb_i);
            if (|cfg_req_wstrb_i) model_valid_q <= 1'b0;
          end
          REG_WEIGHT_LOCATION: begin
            merged_value = merge_wstrb({21'b0, weight_row_q, weight_bank_q},
                                       cfg_req_wdata_i, cfg_req_wstrb_i);
            weight_bank_q <= merged_value[1:0];
            weight_row_q <= merged_value[10:2];
          end
          REG_WEIGHT_DATA:
            weight_data_q <= merge_wstrb(weight_data_q, cfg_req_wdata_i,
                                         cfg_req_wstrb_i);
          REG_WEIGHT_STRB: begin
            merged_value = merge_wstrb({28'b0, weight_strb_q},
                                       cfg_req_wdata_i, cfg_req_wstrb_i);
            weight_strb_q <= merged_value[3:0];
          end
          REG_PARAMETER_LOCATION: begin
            merged_value = merge_wstrb(
                {21'b0, parameter_row_q, parameter_bank_q},
                cfg_req_wdata_i, cfg_req_wstrb_i);
            parameter_bank_q <= merged_value[1:0];
            parameter_row_q <= merged_value[10:2];
          end
          REG_PARAMETER_DATA0:
            parameter_data_q[31:0] <= merge_wstrb(parameter_data_q[31:0],
                cfg_req_wdata_i, cfg_req_wstrb_i);
          REG_PARAMETER_DATA1:
            parameter_data_q[63:32] <= merge_wstrb(parameter_data_q[63:32],
                cfg_req_wdata_i, cfg_req_wstrb_i);
          REG_PARAMETER_DATA2:
            parameter_data_q[95:64] <= merge_wstrb(parameter_data_q[95:64],
                cfg_req_wdata_i, cfg_req_wstrb_i);
          REG_PARAMETER_DATA3:
            parameter_data_q[127:96] <= merge_wstrb(
                parameter_data_q[127:96], cfg_req_wdata_i,
                cfg_req_wstrb_i);
          REG_LUT_LOCATION: begin
            merged_value = merge_wstrb({20'b0, lut_addr_q},
                                       cfg_req_wdata_i, cfg_req_wstrb_i);
            lut_addr_q <= merged_value[11:0];
          end
          REG_LUT_DATA: begin
            merged_value = merge_wstrb({24'b0, lut_data_q},
                                       cfg_req_wdata_i, cfg_req_wstrb_i);
            lut_data_q <= merged_value[7:0];
          end
          default: begin end
        endcase
      end

      if (desc_staging_clear_valid_o && desc_staging_clear_ready_i) begin
        staging_count_q <= '0;
        staging_program_id_q <= 32'b0;
        staging_expected_model_q <= 32'b0;
        staging_profile_q <= NUMERIC_PROFILE_W8A8_SYM_RNE;
        desc_error_valid_q <= 1'b0;
        desc_error_detail_q <= 4'b0;
      end

      if (local_handshake && request_is_commit_c &&
          local_request_error_c) begin
        desc_error_valid_q <= 1'b1;
        desc_error_detail_q <= local_commit_detail_c;
      end

      // Set wins over W1C in the same cycle. Masking never discards events.
      // Result notifications are independent of mailbox task completion/ACK.
      if (STREAM_RESULT_IRQ && stream_session_start_i) stream_irq_pending_q <= 1'b0;
      if (stream_notify && !stream_session_start_i)
        stream_irq_pending_q <= 1'b1;

      if (combined_result_c && !result_pending_q) begin
        result_pending_q <= 1'b1;
        irq_pending_q <= 1'b1;
        visible_job_id_q <= core_completion_job_id_i;
        visible_final_role_q <= core_completion_final_src_role_is_b_i;
        visible_retired_q <= core_completion_retired_descriptors_i;
        visible_cim_q <= core_completion_cim_descriptors_i;
        visible_nfu_q <= core_completion_nfu_descriptors_i;
        visible_barriers_q <= core_completion_barriers_i;
        visible_swaps_q <= core_completion_swaps_i;
        visible_controller_state_q <= {4'b0, core_phase_i};
        job_observed_active_q <= 1'b0;
        aborting_q <= 1'b0;
        if ((dma_result_error_i.error_class != ABI2_RUNTIME_ERROR_NONE) ||
            !core_completion_success_i) begin
          done_sticky_q <= 1'b0;
          error_sticky_q <= 1'b1;
          if (dma_result_error_i.error_class != ABI2_RUNTIME_ERROR_NONE) begin
            visible_error_q <= dma_result_error_i;
            visible_error_address_q <= dma_result_error_address_i;
            visible_error_source_q <= 4'd1;
          end else begin
            visible_error_q <= core_completion_error_i;
            visible_error_address_q <= 64'b0;
            visible_error_source_q <= 4'd0;
          end
        end else if (aborting_q) begin
          // An accepted ABORT is a job-owned promise, even when the core
          // enters ST_RESULT on the CSR acceptance edge and therefore sees
          // the registered abort pulse too late. Preserve real DMA/core
          // errors above; do not mutate the held core completion payload.
          // combined_result_c still waits for the DMA (including final B).
          done_sticky_q <= 1'b0;
          error_sticky_q <= 1'b1;
          visible_error_q.error_class <= ABI2_RUNTIME_ERROR_ABORTED;
          visible_error_q.detail <= 8'h5a; // wrapper accepted-abort join
          visible_error_q.descriptor_index <=
              (core_completion_retired_descriptors_i != 0) ?
              (core_completion_retired_descriptors_i - 1'b1) : '0;
          visible_error_address_q <= 64'b0;
          visible_error_source_q <= 4'd2; // wrapper, not a DMA transport error
        end else begin
          done_sticky_q <= 1'b1;
          error_sticky_q <= 1'b0;
          visible_error_q <= '0;
          visible_error_address_q <= 64'b0;
          visible_error_source_q <= 4'b0;
        end
      end
    end
  end

endmodule
