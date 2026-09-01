`timescale 1ns/1ps

// Address-map and program-metadata front end for descriptor_store.
//
// This block owns the 0x100-0xdff neutral configuration sub-aperture.  It
// translates the virtual staging window into descriptor index/word accesses
// and turns PROGRAM_CONTROL.COMMIT into the multi-cycle validation handshake
// implemented by descriptor_store.
module descriptor_cfg_regs #(
  parameter int unsigned ADDR_W = 12
) (
  input  logic                              clk_i,
  input  logic                              rst_ni,

  input  logic                              cfg_req_valid_i,
  output logic                              cfg_req_ready_o,
  input  logic                              cfg_req_write_i,
  input  logic [ADDR_W-1:0]                 cfg_req_addr_i,
  input  logic [31:0]                       cfg_req_wdata_i,
  input  logic [3:0]                        cfg_req_wstrb_i,
  output logic                              cfg_rsp_valid_o,
  input  logic                              cfg_rsp_ready_i,
  output logic [31:0]                       cfg_rsp_rdata_o,
  output logic                              cfg_rsp_error_o,

  input  logic                              model_valid_i,
  input  logic [31:0]                       model_id_i,
  input  logic [7:0]                        model_profile_i,
  input  logic                              busy_i,
  input  logic                              aborting_i,
  input  logic                              fatal_i,

  output logic                              store_cfg_req_valid_o,
  input  logic                              store_cfg_req_ready_i,
  output logic                              store_cfg_req_write_o,
  output logic [kws_npu_pkg::DESC_INDEX_W-1:0]
                                              store_cfg_desc_index_o,
  output logic [1:0]                        store_cfg_word_index_o,
  output logic [31:0]                       store_cfg_wdata_o,
  output logic [3:0]                        store_cfg_wstrb_o,
  input  logic                              store_cfg_rsp_valid_i,
  output logic                              store_cfg_rsp_ready_o,
  input  logic [31:0]                       store_cfg_rsp_rdata_i,
  input  logic                              store_cfg_rsp_error_i,

  output logic                              store_clear_valid_o,
  input  logic                              store_clear_ready_i,

  output logic                              store_commit_valid_o,
  input  logic                              store_commit_ready_i,
  output logic                              store_commit_allow_o,
  output logic [kws_npu_pkg::DESC_INDEX_W-1:0]
                                              store_commit_count_o,
  output logic [31:0]                       store_commit_program_id_o,
  output logic [7:0]                        store_commit_profile_o,
  output logic [31:0]                       store_commit_expected_model_id_o,
  input  logic                              store_commit_rsp_valid_i,
  output logic                              store_commit_rsp_ready_o,
  input  logic                              store_commit_rsp_error_i,
  input  logic [3:0]                        store_commit_rsp_detail_i,

  input  logic                              active_program_valid_i,
  input  logic                              active_bank_i,
  input  logic [kws_npu_pkg::DESC_INDEX_W-1:0]
                                              active_desc_count_i,
  input  logic [31:0]                       active_program_id_i,
  input  logic [7:0]                        active_profile_i,
  input  logic [31:0]                       active_expected_model_id_i,
  input  logic [31:0]                       active_generation_i
);
  import kws_npu_pkg::*;

  localparam logic [11:0] STAGING_BASE       = 12'h100;
  localparam logic [11:0] STAGING_LAST       = 12'h6ff;
  localparam logic [11:0] REG_PROGRAM_CTRL   = 12'h700;
  localparam logic [11:0] REG_STAGING_COUNT  = 12'h704;
  localparam logic [11:0] REG_PROGRAM_ID     = 12'h708;
  localparam logic [11:0] REG_EXPECT_MODEL   = 12'h70c;
  localparam logic [11:0] REG_PROGRAM_PROFILE = 12'h710;
  localparam logic [11:0] REG_ACTIVE_INFO    = 12'h714;
  localparam logic [11:0] REG_ACTIVE_GEN     = 12'h718;
  localparam logic [11:0] REG_ACTIVE_ID      = 12'h71c;
  localparam logic [11:0] REG_STAGING_STATUS = 12'h720;
  localparam logic [11:0] REG_DESC_ERROR     = 12'h724;

  localparam logic [3:0] DESC_CFG_ERR_NONE     = 4'h0;
  localparam logic [3:0] DESC_CFG_ERR_PROTOCOL = 4'hf;

  typedef enum logic [1:0] {
    DESC_CFG_IDLE,
    DESC_CFG_LOCAL_RSP,
    DESC_CFG_STORE_RSP,
    DESC_CFG_COMMIT_RSP
  } desc_cfg_state_e;

  desc_cfg_state_e state_q;
  logic [31:0] local_rsp_rdata_q;
  logic        local_rsp_error_q;

  logic [DESC_INDEX_W-1:0] staging_count_q;
  logic [31:0] staging_program_id_q;
  logic [31:0] staging_expected_model_id_q;
  logic [7:0]  staging_profile_q;
  logic        desc_error_valid_q;
  logic [3:0]  desc_error_detail_q;

  logic        address_is_staging_c;
  logic        staging_access_legal_c;
  logic        address_aligned_c;
  logic [11:0] staging_offset_c;
  logic [7:0]  staging_desc_index_wide_c;
  logic        address_is_local_reg_c;
  logic        local_reg_writable_c;
  logic [31:0] strobed_wdata_c;
  logic [31:0] local_read_data_c;
  logic        control_clear_c;
  logic        control_commit_c;
  logic        control_payload_legal_c;
  logic        control_clear_op_c;
  logic        control_commit_op_c;
  logic        local_request_error_c;
  logic        local_handshake;

  function automatic logic [31:0] merge_wstrb(
    input logic [31:0] old_value,
    input logic [31:0] new_value,
    input logic [3:0]  byte_enable
  );
    logic [31:0] merged;
    int unsigned byte_index;
    begin
      merged = old_value;
      for (byte_index = 0; byte_index < 4; byte_index++) begin
        if (byte_enable[byte_index]) begin
          merged[byte_index*8 +: 8] = new_value[byte_index*8 +: 8];
        end
      end
      return merged;
    end
  endfunction

  initial begin
    if (ADDR_W != 12) begin
      $fatal(1, "descriptor_cfg_regs requires the frozen 12-bit aperture");
    end
  end

  assign address_is_staging_c = (cfg_req_addr_i[11:0] >= STAGING_BASE) &&
                                (cfg_req_addr_i[11:0] <= STAGING_LAST);
  assign address_aligned_c = cfg_req_addr_i[1:0] == 2'b00;
  assign staging_offset_c = cfg_req_addr_i[11:0] - STAGING_BASE;
  assign staging_desc_index_wide_c = staging_offset_c[11:4];
  assign staging_access_legal_c = address_is_staging_c &&
                                  address_aligned_c &&
                                  (staging_desc_index_wide_c < DESC_DEPTH);

  always_comb begin
    address_is_local_reg_c = 1'b1;
    unique case (cfg_req_addr_i[11:0])
      REG_PROGRAM_CTRL, REG_STAGING_COUNT, REG_PROGRAM_ID, REG_EXPECT_MODEL,
      REG_PROGRAM_PROFILE, REG_ACTIVE_INFO, REG_ACTIVE_GEN, REG_ACTIVE_ID,
      REG_STAGING_STATUS, REG_DESC_ERROR: begin end
      default: address_is_local_reg_c = 1'b0;
    endcase
  end

  always_comb begin
    local_reg_writable_c = 1'b1;
    unique case (cfg_req_addr_i[11:0])
      REG_PROGRAM_CTRL, REG_STAGING_COUNT, REG_PROGRAM_ID, REG_EXPECT_MODEL,
      REG_PROGRAM_PROFILE: begin end
      default: local_reg_writable_c = 1'b0;
    endcase
  end

  assign strobed_wdata_c = cfg_req_wdata_i & {
                             {8{cfg_req_wstrb_i[3]}},
                             {8{cfg_req_wstrb_i[2]}},
                             {8{cfg_req_wstrb_i[1]}},
                             {8{cfg_req_wstrb_i[0]}}
                           };
  assign control_clear_c = cfg_req_write_i &&
                           (cfg_req_addr_i[11:0] == REG_PROGRAM_CTRL) &&
                           strobed_wdata_c[0];
  assign control_commit_c = cfg_req_write_i &&
                            (cfg_req_addr_i[11:0] == REG_PROGRAM_CTRL) &&
                            strobed_wdata_c[1];
  assign control_payload_legal_c = (strobed_wdata_c[31:2] == 0) &&
                                   !(strobed_wdata_c[1] &&
                                     strobed_wdata_c[0]);
  assign control_clear_op_c  = control_clear_c && control_payload_legal_c;
  assign control_commit_op_c = control_commit_c && control_payload_legal_c;

  always_comb begin
    local_read_data_c = '0;
    unique case (cfg_req_addr_i[11:0])
      REG_PROGRAM_CTRL:    local_read_data_c = 32'b0;
      REG_STAGING_COUNT:   local_read_data_c[6:0] = staging_count_q;
      REG_PROGRAM_ID:      local_read_data_c = staging_program_id_q;
      REG_EXPECT_MODEL:    local_read_data_c = staging_expected_model_id_q;
      REG_PROGRAM_PROFILE: local_read_data_c[7:0] = staging_profile_q;
      REG_ACTIVE_INFO: begin
        local_read_data_c[7:0]   = {1'b0, active_desc_count_i};
        local_read_data_c[8]     = active_bank_i;
        local_read_data_c[9]     = active_program_valid_i;
        local_read_data_c[23:16] = active_profile_i;
      end
      REG_ACTIVE_GEN:      local_read_data_c = active_generation_i;
      REG_ACTIVE_ID:       local_read_data_c = active_program_id_i;
      REG_STAGING_STATUS: begin
        local_read_data_c[6:0]   = staging_count_q;
        local_read_data_c[8]     = store_clear_ready_i;
        local_read_data_c[9]     = store_commit_ready_i;
        local_read_data_c[10]    = state_q == DESC_CFG_COMMIT_RSP;
        local_read_data_c[23:16] = staging_profile_q;
      end
      REG_DESC_ERROR: begin
        local_read_data_c[3:0] = desc_error_detail_q;
        local_read_data_c[8]   = desc_error_valid_q;
      end
      default: local_read_data_c = '0;
    endcase
  end

  assign local_request_error_c = !address_aligned_c ||
      !address_is_local_reg_c ||
      (cfg_req_write_i && !local_reg_writable_c) ||
      (cfg_req_write_i && (cfg_req_addr_i[11:0] == REG_PROGRAM_CTRL) &&
       !control_payload_legal_c);

  // Window accesses and multi-cycle control operations borrow the request
  // ready of the corresponding descriptor_store channel.
  always_comb begin
    cfg_req_ready_o = 1'b0;
    if (state_q == DESC_CFG_IDLE) begin
      if (address_is_staging_c) begin
        cfg_req_ready_o = staging_access_legal_c ?
                          store_cfg_req_ready_i : 1'b1;
      end else if (control_clear_op_c) begin
        cfg_req_ready_o = store_clear_ready_i;
      end else if (control_commit_op_c) begin
        cfg_req_ready_o = store_commit_ready_i;
      end else begin
        cfg_req_ready_o = 1'b1;
      end
    end
  end

  assign store_cfg_req_valid_o = (state_q == DESC_CFG_IDLE) &&
                                 cfg_req_valid_i && staging_access_legal_c;
  assign store_cfg_req_write_o = cfg_req_write_i;
  assign store_cfg_desc_index_o =
      staging_desc_index_wide_c[DESC_INDEX_W-1:0];
  assign store_cfg_word_index_o = cfg_req_addr_i[3:2];
  assign store_cfg_wdata_o      = cfg_req_wdata_i;
  assign store_cfg_wstrb_o      = cfg_req_wstrb_i;
  assign store_cfg_rsp_ready_o  = (state_q == DESC_CFG_STORE_RSP) &&
                                  cfg_rsp_ready_i;

  assign store_clear_valid_o = (state_q == DESC_CFG_IDLE) &&
                               cfg_req_valid_i && control_clear_c &&
                               control_payload_legal_c;

  assign store_commit_valid_o = (state_q == DESC_CFG_IDLE) &&
                                cfg_req_valid_i && control_commit_c &&
                                control_payload_legal_c;
  assign store_commit_allow_o = !busy_i && !aborting_i && !fatal_i &&
                                model_valid_i &&
                                (staging_profile_q == model_profile_i);
  assign store_commit_count_o = staging_count_q;
  assign store_commit_program_id_o = staging_program_id_q;
  assign store_commit_profile_o = staging_profile_q;
  assign store_commit_expected_model_id_o = staging_expected_model_id_q;
  assign store_commit_rsp_ready_o = (state_q == DESC_CFG_COMMIT_RSP) &&
                                     cfg_rsp_ready_i;

  always_comb begin
    cfg_rsp_valid_o = 1'b0;
    cfg_rsp_rdata_o = 32'b0;
    cfg_rsp_error_o = 1'b0;
    unique case (state_q)
      DESC_CFG_LOCAL_RSP: begin
        cfg_rsp_valid_o = 1'b1;
        cfg_rsp_rdata_o = local_rsp_rdata_q;
        cfg_rsp_error_o = local_rsp_error_q;
      end
      DESC_CFG_STORE_RSP: begin
        cfg_rsp_valid_o = store_cfg_rsp_valid_i;
        cfg_rsp_rdata_o = store_cfg_rsp_rdata_i;
        cfg_rsp_error_o = store_cfg_rsp_error_i;
      end
      DESC_CFG_COMMIT_RSP: begin
        cfg_rsp_valid_o = store_commit_rsp_valid_i;
        cfg_rsp_rdata_o[3:0] = store_commit_rsp_detail_i;
        cfg_rsp_error_o = store_commit_rsp_error_i;
      end
      default: begin
      end
    endcase
  end

  assign local_handshake = cfg_req_valid_i && cfg_req_ready_o &&
                           !address_is_staging_c &&
                           !control_clear_op_c && !control_commit_op_c;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    logic [31:0] merged_value;
    if (!rst_ni) begin
      state_q                        <= DESC_CFG_IDLE;
      local_rsp_rdata_q              <= '0;
      local_rsp_error_q              <= 1'b0;
      staging_count_q                <= '0;
      staging_program_id_q           <= '0;
      staging_expected_model_id_q    <= '0;
      staging_profile_q              <= '0;
      desc_error_valid_q             <= 1'b0;
      desc_error_detail_q            <= DESC_CFG_ERR_NONE;
    end else begin
      unique case (state_q)
        DESC_CFG_IDLE: begin
          if (cfg_req_valid_i && cfg_req_ready_o) begin
            if (staging_access_legal_c) begin
              state_q <= DESC_CFG_STORE_RSP;
            end else if (control_commit_op_c) begin
              state_q <= DESC_CFG_COMMIT_RSP;
            end else begin
              local_rsp_rdata_q <= cfg_req_write_i ? 32'b0 :
                                    local_read_data_c;
              local_rsp_error_q <= local_request_error_c;
              state_q           <= DESC_CFG_LOCAL_RSP;
            end
          end
        end
        DESC_CFG_LOCAL_RSP: begin
          if (cfg_rsp_valid_o && cfg_rsp_ready_i) begin
            state_q <= DESC_CFG_IDLE;
          end
        end
        DESC_CFG_STORE_RSP: begin
          if (store_cfg_rsp_valid_i && store_cfg_rsp_ready_o) begin
            state_q <= DESC_CFG_IDLE;
          end
        end
        DESC_CFG_COMMIT_RSP: begin
          if (store_commit_rsp_valid_i && store_commit_rsp_ready_o) begin
            state_q <= DESC_CFG_IDLE;
          end
        end
        default: state_q <= DESC_CFG_IDLE;
      endcase

      if (local_handshake && cfg_req_write_i && !local_request_error_c) begin
        unique case (cfg_req_addr_i[11:0])
          REG_STAGING_COUNT: begin
            merged_value = merge_wstrb({25'b0, staging_count_q},
                                       cfg_req_wdata_i, cfg_req_wstrb_i);
            staging_count_q <= merged_value[6:0];
          end
          REG_PROGRAM_ID:
            staging_program_id_q <=
                merge_wstrb(staging_program_id_q, cfg_req_wdata_i,
                            cfg_req_wstrb_i);
          REG_EXPECT_MODEL:
            staging_expected_model_id_q <=
                merge_wstrb(staging_expected_model_id_q, cfg_req_wdata_i,
                            cfg_req_wstrb_i);
          REG_PROGRAM_PROFILE: begin
            merged_value = merge_wstrb({24'b0, staging_profile_q},
                                       cfg_req_wdata_i, cfg_req_wstrb_i);
            staging_profile_q <= merged_value[7:0];
          end
          default: begin
          end
        endcase
      end

      if (store_clear_valid_o && store_clear_ready_i) begin
        staging_count_q             <= '0;
        staging_program_id_q        <= '0;
        staging_expected_model_id_q <= '0;
        staging_profile_q           <= '0;
        desc_error_valid_q          <= 1'b0;
        desc_error_detail_q         <= DESC_CFG_ERR_NONE;
      end

      if (state_q == DESC_CFG_COMMIT_RSP && store_commit_rsp_valid_i &&
          store_commit_rsp_ready_o) begin
        if (store_commit_rsp_error_i) begin
          desc_error_valid_q  <= 1'b1;
          desc_error_detail_q <= store_commit_rsp_detail_i;
        end else begin
          desc_error_valid_q  <= 1'b0;
          desc_error_detail_q <= DESC_CFG_ERR_NONE;
          // The old active bank just became staging.  Its metadata must not
          // be accidentally reused for a later commit.
          staging_count_q             <= '0;
          staging_program_id_q        <= '0;
          staging_expected_model_id_q <= '0;
          staging_profile_q           <= '0;
        end
      end

      if (local_handshake && local_request_error_c) begin
        desc_error_valid_q  <= 1'b1;
        desc_error_detail_q <= DESC_CFG_ERR_PROTOCOL;
      end
    end
  end

  logic [31:0] unused_active_expected_model_id;
  assign unused_active_expected_model_id = active_expected_model_id_i;

endmodule
