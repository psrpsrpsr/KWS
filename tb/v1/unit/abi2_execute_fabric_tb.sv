`timescale 1ns/1ps
`include "tb/v1/models/abi2_cim_macro_model.sv"

module abi2_execute_fabric_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  localparam int unsigned PTYPE_WIDTH = $bits(abi2_parameter_type_e);
  localparam int unsigned PVERSION_WIDTH =
      PARAMETER_TYPE_LSB - PARAMETER_VERSION_LSB;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  logic flush = 1'b0;
  logic abort = 1'b0;
  always #5 clk = ~clk;

  logic cmd_valid;
  logic cmd_ready;
  abi2_op_command_t cmd;
  logic retire_valid;
  logic retire_ready;
  abi2_engine_completion_t retire;
  logic quiescent;
  logic fabric_busy;
  logic [31:0] saturation_count;
  logic [31:0] macro_program_count;
  logic [31:0] macro_compute_count;

  logic f_weight_req_valid;
  logic f_weight_req_ready;
  logic [8:0] f_weight_req_row;
  logic f_weight_rsp_valid;
  logic f_weight_rsp_ready;
  logic [127:0] f_weight_rsp_data;

  logic f_spad_role;
  logic f_spad_rd_req_valid;
  logic f_spad_rd_req_ready;
  abi2_buffer_e f_spad_rd_buffer;
  logic [3:0] f_spad_rd_lanes;
  logic [3:0][12:0] f_spad_rd_addr;
  logic f_spad_rd_rsp_valid;
  logic f_spad_rd_rsp_ready;
  logic [3:0] f_spad_rd_rsp_lanes;
  logic [3:0][7:0] f_spad_rd_rsp_data;
  logic f_spad_rd_rsp_error;
  logic f_spad_wr_valid;
  logic f_spad_wr_ready;
  abi2_buffer_e f_spad_wr_buffer;
  logic [3:0] f_spad_wr_lanes;
  logic [3:0][12:0] f_spad_wr_addr;
  logic [3:0][7:0] f_spad_wr_data;
  logic f_spad_wr_commit;
  logic f_spad_wr_error;

  logic f_parameter_req_valid;
  logic f_parameter_req_ready;
  abi2_param_index_t f_parameter_req_index;
  logic f_parameter_rsp_valid;
  logic f_parameter_rsp_ready;
  abi2_parameter_record_raw_t f_parameter_rsp_record;
  logic f_lut_req_valid;
  logic f_lut_req_ready;
  logic [11:0] f_lut_req_addr;
  logic f_lut_rsp_valid;
  logic f_lut_rsp_ready;
  logic [7:0] f_lut_rsp_data;
  logic f_lut_rsp_error;

  logic macro_cim_en;
  logic [4:0] macro_row;
  logic [511:0] macro_xin;
  logic macro_signed;
  logic [7:0] macro_reuse;
  logic macro_compute_ready;
  logic [191:0] macro_acc;
  logic macro_acc_valid;
  logic macro_global_en;
  logic macro_global_mode;
  logic [9:0] macro_global_addr;
  logic [127:0] macro_global_data;
  logic [15:0] macro_global_bwen;
  logic macro_global_ready;
  logic macro_global_done;
  logic macro_err_valid;
  logic [3:0] macro_err_code;

  // ASIC-safe model memory loader pins.
  logic load_locked;
  logic weight_load_valid;
  logic weight_load_ready;
  logic [1:0] weight_load_bank;
  logic [8:0] weight_load_row;
  logic [31:0] weight_load_data;
  logic [3:0] weight_load_strb;
  logic weight_load_commit;
  logic parameter_load_valid;
  logic parameter_load_ready;
  logic [1:0] parameter_load_bank;
  logic [8:0] parameter_load_row;
  logic [127:0] parameter_load_data;
  logic parameter_load_commit;
  logic lut_load_valid;
  logic lut_load_ready;
  logic [11:0] lut_load_addr;
  logic [7:0] lut_load_data;
  logic lut_load_commit;
  logic lut_load_error;

  logic m_weight_req_valid;
  logic m_weight_req_ready;
  logic m_parameter_req_valid;
  logic m_parameter_req_ready;

  // SPAD host mux used only while the fabric is quiescent.
  logic host_mode;
  logic host_role;
  logic host_rd_valid;
  logic host_rd_ready;
  abi2_buffer_e host_rd_buffer;
  logic [3:0] host_rd_lanes;
  logic [3:0][12:0] host_rd_addr;
  logic host_rsp_valid;
  logic host_rsp_ready;
  logic [3:0] host_rsp_lanes;
  logic [3:0][7:0] host_rsp_data;
  logic host_rsp_error;
  logic host_wr_valid;
  logic host_wr_ready;
  abi2_buffer_e host_wr_buffer;
  logic [3:0] host_wr_lanes;
  logic [3:0][12:0] host_wr_addr;
  logic [3:0][7:0] host_wr_data;
  logic host_wr_commit;
  logic host_wr_error;

  logic s_rd_req_valid;
  logic s_rd_req_ready;
  abi2_buffer_e s_rd_buffer;
  logic [3:0] s_rd_lanes;
  logic [3:0][12:0] s_rd_addr;
  logic s_rsp_valid;
  logic s_rsp_ready;
  logic [3:0] s_rsp_lanes;
  logic [3:0][7:0] s_rsp_data;
  logic s_rsp_error;
  logic s_wr_valid;
  logic s_wr_ready;
  abi2_buffer_e s_wr_buffer;
  logic [3:0] s_wr_lanes;
  logic [3:0][12:0] s_wr_addr;
  logic [3:0][7:0] s_wr_data;
  logic s_wr_commit;
  logic s_wr_error;
  logic s_bounds_error;

  logic [31:0] cycle_count;
  integer nfu_launches;
  integer cim_launches;
  integer copy_launches;
  integer arithmetic_commits;
  integer last_arithmetic_commit_cycle;
  logic command_active;

  abi2_execute_fabric dut (
    .clk_i(clk), .rst_ni(rst_n), .flush_i(flush), .abort_i(abort),
    .cmd_valid_i(cmd_valid), .cmd_ready_o(cmd_ready), .cmd_i(cmd),
    .retire_valid_o(retire_valid), .retire_ready_i(retire_ready),
    .retire_o(retire), .quiescent_o(quiescent), .busy_o(fabric_busy),
    .saturation_count_o(saturation_count),
    .macro_program_count_o(macro_program_count),
    .macro_compute_count_o(macro_compute_count),
    .weight_req_valid_o(f_weight_req_valid),
    .weight_req_ready_i(f_weight_req_ready),
    .weight_req_row_o(f_weight_req_row),
    .weight_rsp_valid_i(f_weight_rsp_valid),
    .weight_rsp_ready_o(f_weight_rsp_ready),
    .weight_rsp_data_i(f_weight_rsp_data), .weight_rsp_error_i(1'b0),
    .spad_src_role_is_b_o(f_spad_role),
    .spad_rd_req_valid_o(f_spad_rd_req_valid),
    .spad_rd_req_ready_i(f_spad_rd_req_ready),
    .spad_rd_buffer_o(f_spad_rd_buffer),
    .spad_rd_lane_valid_o(f_spad_rd_lanes),
    .spad_rd_addr_o(f_spad_rd_addr),
    .spad_rd_rsp_valid_i(f_spad_rd_rsp_valid),
    .spad_rd_rsp_ready_o(f_spad_rd_rsp_ready),
    .spad_rd_rsp_lane_valid_i(f_spad_rd_rsp_lanes),
    .spad_rd_rsp_data_i(f_spad_rd_rsp_data),
    .spad_rd_rsp_bounds_error_i(f_spad_rd_rsp_error),
    .spad_wr_valid_o(f_spad_wr_valid),
    .spad_wr_ready_i(f_spad_wr_ready),
    .spad_wr_buffer_o(f_spad_wr_buffer),
    .spad_wr_lane_valid_o(f_spad_wr_lanes),
    .spad_wr_addr_o(f_spad_wr_addr), .spad_wr_data_o(f_spad_wr_data),
    .spad_wr_commit_i(f_spad_wr_commit),
    .spad_wr_bounds_error_i(f_spad_wr_error),
    .parameter_req_valid_o(f_parameter_req_valid),
    .parameter_req_ready_i(f_parameter_req_ready),
    .parameter_req_index_o(f_parameter_req_index),
    .parameter_rsp_valid_i(f_parameter_rsp_valid),
    .parameter_rsp_ready_o(f_parameter_rsp_ready),
    .parameter_rsp_record_i(f_parameter_rsp_record),
    .parameter_rsp_error_i(1'b0),
    .lut_req_valid_o(f_lut_req_valid),
    .lut_req_ready_i(f_lut_req_ready), .lut_req_addr_o(f_lut_req_addr),
    .lut_rsp_valid_i(f_lut_rsp_valid),
    .lut_rsp_ready_o(f_lut_rsp_ready), .lut_rsp_data_i(f_lut_rsp_data),
    .lut_rsp_error_i(f_lut_rsp_error),
    .macro_cim_en_o(macro_cim_en), .macro_cim_row_addr_o(macro_row),
    .macro_xin_o(macro_xin), .macro_wsignd_cfg_o(macro_signed),
    .macro_reuse_count_cfg_o(macro_reuse),
    .macro_compute_ready_i(macro_compute_ready),
    .macro_acc_out_i(macro_acc), .macro_acc_valid_i(macro_acc_valid),
    .macro_global_rw_en_o(macro_global_en),
    .macro_global_rw_mode_o(macro_global_mode),
    .macro_global_row_addr_o(macro_global_addr),
    .macro_global_wdata_o(macro_global_data),
    .macro_global_bwen_o(macro_global_bwen),
    .macro_global_ready_i(macro_global_ready),
    .macro_global_done_i(macro_global_done),
    .macro_err_valid_i(macro_err_valid), .macro_err_code_i(macro_err_code)
  );

  abi2_cim_macro_model macro_model (
    .clk_i(clk), .rst_ni(rst_n), .cim_en_i(macro_cim_en),
    .cim_row_addr_i(macro_row), .xin_i(macro_xin),
    .wsignd_cfg_i(macro_signed), .reuse_count_cfg_i(macro_reuse),
    .compute_ready_o(macro_compute_ready), .acc_out_o(macro_acc),
    .acc_valid_o(macro_acc_valid), .global_rw_en_i(macro_global_en),
    .global_rw_mode_i(macro_global_mode),
    .global_row_addr_i(macro_global_addr),
    .global_wdata_i(macro_global_data), .global_bwen_i(macro_global_bwen),
    .global_ready_o(macro_global_ready), .global_done_o(macro_global_done),
    .err_valid_o(macro_err_valid), .err_code_o(macro_err_code)
  );

  // Deterministic request stalls exercise stable held requests in both
  // engines without making the test timing random.
  assign m_weight_req_valid = f_weight_req_valid && (cycle_count[1:0] != 2'b01);
  assign f_weight_req_ready = m_weight_req_ready &&
                              (cycle_count[1:0] != 2'b01);
  assign m_parameter_req_valid = f_parameter_req_valid &&
                                 (cycle_count[2:0] != 3'b011);
  assign f_parameter_req_ready = m_parameter_req_ready &&
                                 (cycle_count[2:0] != 3'b011);

  abi2_model_mem model_mem (
    .clk_i(clk), .rst_ni(rst_n), .flush_i(flush),
    .load_locked_i(load_locked),
    .weight_load_valid_i(weight_load_valid),
    .weight_load_ready_o(weight_load_ready),
    .weight_load_bank_i(weight_load_bank),
    .weight_load_row_i(weight_load_row), .weight_load_data_i(weight_load_data),
    .weight_load_strb_i(weight_load_strb),
    .weight_load_commit_o(weight_load_commit),
    .parameter_load_valid_i(parameter_load_valid),
    .parameter_load_ready_o(parameter_load_ready),
    .parameter_load_bank_i(parameter_load_bank),
    .parameter_load_row_i(parameter_load_row),
    .parameter_load_data_i(parameter_load_data),
    .parameter_load_commit_o(parameter_load_commit),
    .lut_load_valid_i(lut_load_valid), .lut_load_ready_o(lut_load_ready),
    .lut_load_addr_i(lut_load_addr), .lut_load_data_i(lut_load_data),
    .lut_load_commit_o(lut_load_commit),
    .lut_load_bounds_error_o(lut_load_error),
    .weight_req_valid_i(m_weight_req_valid),
    .weight_req_ready_o(m_weight_req_ready),
    .weight_req_row_i(f_weight_req_row),
    .weight_rsp_valid_o(f_weight_rsp_valid),
    .weight_rsp_ready_i(f_weight_rsp_ready),
    .weight_rsp_data_o(f_weight_rsp_data),
    .parameter_req_valid_i(m_parameter_req_valid),
    .parameter_req_ready_o(m_parameter_req_ready),
    .parameter_req_index_i(f_parameter_req_index),
    .parameter_rsp_valid_o(f_parameter_rsp_valid),
    .parameter_rsp_ready_i(f_parameter_rsp_ready),
    .parameter_rsp_data_o(f_parameter_rsp_record),
    .lut_req_valid_i(f_lut_req_valid), .lut_req_ready_o(f_lut_req_ready),
    .lut_req_addr_i(f_lut_req_addr), .lut_rsp_valid_o(f_lut_rsp_valid),
    .lut_rsp_ready_i(f_lut_rsp_ready), .lut_rsp_data_o(f_lut_rsp_data),
    .lut_rsp_bounds_error_o(f_lut_rsp_error)
  );

  // Host/fabric arbitration plus independent request stalls.
  assign s_rd_req_valid = host_mode ? host_rd_valid :
      (f_spad_rd_req_valid && (cycle_count[1:0] != 2'b10));
  assign s_rd_buffer = host_mode ? host_rd_buffer : f_spad_rd_buffer;
  assign s_rd_lanes = host_mode ? host_rd_lanes : f_spad_rd_lanes;
  assign s_rd_addr = host_mode ? host_rd_addr : f_spad_rd_addr;
  assign host_rd_ready = host_mode && s_rd_req_ready;
  assign f_spad_rd_req_ready = !host_mode && s_rd_req_ready &&
                               (cycle_count[1:0] != 2'b10);
  assign s_rsp_ready = host_mode ? host_rsp_ready : f_spad_rd_rsp_ready;
  assign host_rsp_valid = host_mode && s_rsp_valid;
  assign host_rsp_lanes = s_rsp_lanes;
  assign host_rsp_data = s_rsp_data;
  assign host_rsp_error = s_rsp_error;
  assign f_spad_rd_rsp_valid = !host_mode && s_rsp_valid;
  assign f_spad_rd_rsp_lanes = s_rsp_lanes;
  assign f_spad_rd_rsp_data = s_rsp_data;
  assign f_spad_rd_rsp_error = s_rsp_error;

  assign s_wr_valid = host_mode ? host_wr_valid :
      (f_spad_wr_valid && (cycle_count[2:0] != 3'b101));
  assign s_wr_buffer = host_mode ? host_wr_buffer : f_spad_wr_buffer;
  assign s_wr_lanes = host_mode ? host_wr_lanes : f_spad_wr_lanes;
  assign s_wr_addr = host_mode ? host_wr_addr : f_spad_wr_addr;
  assign s_wr_data = host_mode ? host_wr_data : f_spad_wr_data;
  assign host_wr_ready = host_mode && s_wr_ready;
  assign f_spad_wr_ready = !host_mode && s_wr_ready &&
                           (cycle_count[2:0] != 3'b101);
  assign host_wr_commit = host_mode && s_wr_commit;
  assign host_wr_error = host_mode && s_wr_error;
  assign f_spad_wr_commit = !host_mode && s_wr_commit;
  assign f_spad_wr_error = !host_mode && s_wr_error;

  activation_spad_a8 spad (
    .clk_i(clk), .rst_ni(rst_n), .flush_i(flush),
    .src_role_is_b_i(host_mode ? host_role : f_spad_role),
    .rd_req_valid_i(s_rd_req_valid), .rd_req_ready_o(s_rd_req_ready),
    .rd_buffer_i(s_rd_buffer), .rd_lane_valid_i(s_rd_lanes),
    .rd_addr_i(s_rd_addr), .rd_rsp_valid_o(s_rsp_valid),
    .rd_rsp_ready_i(s_rsp_ready), .rd_rsp_lane_valid_o(s_rsp_lanes),
    .rd_rsp_data_o(s_rsp_data), .rd_rsp_bounds_error_o(s_rsp_error),
    .wr_valid_i(s_wr_valid), .wr_ready_o(s_wr_ready),
    .wr_buffer_i(s_wr_buffer), .wr_lane_valid_i(s_wr_lanes),
    .wr_addr_i(s_wr_addr), .wr_data_i(s_wr_data),
    .wr_commit_o(s_wr_commit), .wr_bounds_error_o(s_wr_error),
    .bounds_error_o(s_bounds_error)
  );

  function automatic abi2_parameter_record_raw_t base_record(
    input abi2_parameter_type_e record_type
  );
    begin
      base_record = '0;
      base_record[PARAMETER_TYPE_LSB +: PTYPE_WIDTH] = record_type;
      base_record[PARAMETER_VERSION_LSB +: PVERSION_WIDTH] =
          PARAMETER_RECORD_VERSION;
    end
  endfunction

  function automatic abi2_parameter_record_raw_t affine_record;
    begin
      affine_record = base_record(ABI2_PARAMETER_TYPE_AFFINE_OC);
      affine_record[PARAM_AFFINE_OC_MULTIPLIER_LSB +:
                    PARAM_AFFINE_OC_MULTIPLIER_WIDTH] = 32'sd1;
      affine_record[PARAM_AFFINE_OC_SHIFT_LSB +:
                    PARAM_AFFINE_OC_SHIFT_WIDTH] = 0;
      affine_record[PARAM_AFFINE_OC_FLAGS_LSB +:
                    PARAM_AFFINE_OC_FLAGS_WIDTH] =
          PARAM_AFFINE_OC_FLAGS_REQUIRED_VALUE;
    end
  endfunction

  function automatic abi2_parameter_record_raw_t scale_record(
    input logic [1:0] branch_id
  );
    begin
      scale_record = base_record(ABI2_PARAMETER_TYPE_SCALE);
      scale_record[PARAM_SCALE_MULTIPLIER_LSB +:
                   PARAM_SCALE_MULTIPLIER_WIDTH] = 32'sd1;
      scale_record[PARAM_SCALE_SHIFT_LSB +:
                   PARAM_SCALE_SHIFT_WIDTH] = 0;
      scale_record[PARAM_SCALE_DIVISOR_LSB +:
                   PARAM_SCALE_DIVISOR_WIDTH] = 1;
      scale_record[PARAM_SCALE_BRANCH_ID_LSB +:
                   PARAM_SCALE_BRANCH_ID_WIDTH] = branch_id;
      scale_record[PARAM_SCALE_FLAGS_LSB +:
                   PARAM_SCALE_FLAGS_WIDTH] = PARAM_SCALE_FLAGS_REQUIRED_VALUE;
    end
  endfunction

  task automatic load_weight_word(
    input logic [1:0] bank,
    input logic [31:0] data
  );
    begin
      @(negedge clk);
      weight_load_bank = bank;
      weight_load_row = 0;
      weight_load_data = data;
      weight_load_strb = 4'hf;
      weight_load_valid = 1'b1;
      while (!weight_load_ready) @(negedge clk);
      @(posedge clk);
      @(negedge clk);
      weight_load_valid = 1'b0;
      if (!weight_load_commit)
        $fatal(1, "weight loader did not commit bank %0d", bank);
    end
  endtask

  task automatic load_parameter(
    input integer index,
    input abi2_parameter_record_raw_t record
  );
    begin
      @(negedge clk);
      parameter_load_bank = index[1:0];
      parameter_load_row = index >> 2;
      parameter_load_data = record;
      parameter_load_valid = 1'b1;
      while (!parameter_load_ready) @(negedge clk);
      @(posedge clk);
      @(negedge clk);
      parameter_load_valid = 1'b0;
      if (!parameter_load_commit)
        $fatal(1, "parameter loader did not commit index %0d", index);
    end
  endtask

  task automatic host_write4(
    input abi2_buffer_e buffer,
    input logic [12:0] address,
    input logic signed [7:0] d0,
    input logic signed [7:0] d1,
    input logic signed [7:0] d2,
    input logic signed [7:0] d3
  );
    begin
      if (!quiescent) $fatal(1, "host write while fabric not quiescent");
      host_mode = 1'b1;
      host_role = 1'b0;
      @(negedge clk);
      host_wr_buffer = buffer;
      host_wr_lanes = 4'hf;
      host_wr_addr = '{address, address, address, address};
      host_wr_data[0] = d0;
      host_wr_data[1] = d1;
      host_wr_data[2] = d2;
      host_wr_data[3] = d3;
      host_wr_valid = 1'b1;
      while (!host_wr_ready) @(negedge clk);
      @(posedge clk);
      @(negedge clk);
      host_wr_valid = 1'b0;
      if (!host_wr_commit || host_wr_error)
        $fatal(1, "host write failed buffer=%0d address=%0d", buffer, address);
      host_mode = 1'b0;
      @(negedge clk);
    end
  endtask

  task automatic host_expect4(
    input abi2_buffer_e buffer,
    input logic [12:0] address,
    input logic signed [7:0] e0,
    input logic signed [7:0] e1,
    input logic signed [7:0] e2,
    input logic signed [7:0] e3,
    input string name
  );
    begin
      if (!quiescent) $fatal(1, "%s read while fabric not quiescent", name);
      host_mode = 1'b1;
      host_role = 1'b0;
      @(negedge clk);
      host_rd_buffer = buffer;
      host_rd_lanes = 4'hf;
      host_rd_addr = '{address, address, address, address};
      host_rd_valid = 1'b1;
      while (!host_rd_ready) @(negedge clk);
      @(posedge clk);
      @(negedge clk);
      host_rd_valid = 1'b0;
      host_rsp_ready = 1'b1;
      while (!host_rsp_valid) @(negedge clk);
      if (host_rsp_error || (host_rsp_lanes != 4'hf) ||
          ($signed(host_rsp_data[0]) !== e0) ||
          ($signed(host_rsp_data[1]) !== e1) ||
          ($signed(host_rsp_data[2]) !== e2) ||
          ($signed(host_rsp_data[3]) !== e3)) begin
        $fatal(1, "%s data=%h lanes=%h error=%0b", name, host_rsp_data,
               host_rsp_lanes, host_rsp_error);
      end
      @(posedge clk);
      @(negedge clk);
      host_rsp_ready = 1'b0;
      host_mode = 1'b0;
      @(negedge clk);
    end
  endtask

  task automatic issue_command(input abi2_op_command_t value);
    begin
      while (!cmd_ready) @(negedge clk);
      cmd = value;
      cmd_valid = 1'b1;
      @(posedge clk);
      @(negedge clk);
      cmd_valid = 1'b0;
      command_active = 1'b1;
      arithmetic_commits = 0;
      last_arithmetic_commit_cycle = -1;
    end
  endtask

  task automatic expect_retire(
    input logic [15:0] job_id,
    input logic [6:0] tag,
    input abi2_runtime_error_class_e error_class,
    input logic [16:0] produced_count,
    input logic require_commit,
    input string name
  );
    abi2_engine_completion_t held;
    integer guard;
    begin
      guard = 0;
      retire_ready = 1'b0;
      while (!retire_valid && (guard < 5000)) begin
        @(negedge clk);
        guard = guard + 1;
      end
      if (!retire_valid) $fatal(1, "%s retire watchdog", name);
      if ((retire.job_id != job_id) || (retire.op_tag != tag) ||
          (retire.descriptor_index != tag) ||
          (retire.error_class != error_class) ||
          (retire.produced_count != produced_count)) begin
        $fatal(1, "%s retire=%h", name, retire);
      end
      if (require_commit && ((arithmetic_commits != 1) ||
          (last_arithmetic_commit_cycle < 0) ||
          (int'(cycle_count) <= last_arithmetic_commit_cycle))) begin
        $fatal(1, "%s retired before one explicit SPAD commit", name);
      end
      held = retire;
      repeat (3) begin
        @(negedge clk);
        if (!retire_valid || (retire !== held))
          $fatal(1, "%s retire changed under backpressure", name);
      end
      retire_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      retire_ready = 1'b0;
      command_active = 1'b0;
      if (!quiescent || fabric_busy)
        $fatal(1, "%s fabric did not return quiescent", name);
    end
  endtask

  task automatic wait_for_weight_accept;
    integer guard;
    begin
      guard = 0;
      while (guard < 1000) begin
        @(posedge clk);
        if (f_weight_req_valid && f_weight_req_ready)
          return;
        guard = guard + 1;
      end
      $fatal(1, "weight-accept watchdog");
    end
  endtask

  task automatic expect_cancelled_quiescent(input string name);
    integer guard;
    begin
      guard = 0;
      while (!quiescent && (guard < 1000)) begin
        @(negedge clk);
        if (retire_valid) $fatal(1, "%s generated a retire", name);
        guard = guard + 1;
      end
      if (!quiescent || fabric_busy)
        $fatal(1, "%s did not recover quiescent", name);
      repeat (3) begin
        @(negedge clk);
        if (retire_valid) $fatal(1, "%s late retire", name);
      end
      command_active = 1'b0;
    end
  endtask

  function automatic abi2_op_command_t common_command(
    input abi2_opcode_e opcode,
    input abi2_engine_e engine,
    input logic [6:0] tag
  );
    abi2_op_command_t value;
    begin
      value = '0;
      value.job_id = 16'h6201;
      value.op_tag = tag;
      value.descriptor_index = tag;
      value.src_role_is_b = 1'b0;
      value.descriptor.opcode = opcode;
      value.descriptor.engine = engine;
      value.descriptor.kernel_h_code = ABI2_KERNEL_CODE_K1;
      value.descriptor.kernel_w_code = ABI2_KERNEL_CODE_K1;
      value.descriptor.kernel_h = 1;
      value.descriptor.kernel_w = 1;
      value.descriptor.pad_mode = ABI2_PAD_MODE_VALID;
      value.descriptor.cin = 4;
      value.descriptor.cout = 4;
      value.descriptor.hin = 1;
      value.descriptor.hout = 1;
      value.descriptor.width = 1;
      value.descriptor.src_sel = ABI2_BUFFER_ACT_SRC;
      value.descriptor.dst_sel = ABI2_BUFFER_ACT_DST;
      value.descriptor.aux_sel = ABI2_BUFFER_F1_P0;
      value.descriptor.expected_output_count = 4;
      common_command = value;
    end
  endfunction

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      cycle_count <= '0;
      nfu_launches <= 0;
      cim_launches <= 0;
      copy_launches <= 0;
      arithmetic_commits <= 0;
      last_arithmetic_commit_cycle <= -1;
    end else begin
      cycle_count <= cycle_count + 1'b1;
      if (dut.nfu_cmd_valid && dut.nfu_cmd_ready) nfu_launches <= nfu_launches + 1;
      if (dut.cim_cmd_valid && dut.cim_cmd_ready) cim_launches <= cim_launches + 1;
      if (dut.copy_cmd_valid && dut.copy_cmd_ready) copy_launches <= copy_launches + 1;
      if (command_active && f_spad_wr_commit) begin
        arithmetic_commits <= arithmetic_commits + 1;
        last_arithmetic_commit_cycle <= cycle_count;
      end
      if (retire_valid && !retire_ready &&
          (f_spad_wr_valid || f_spad_rd_req_valid || f_weight_req_valid ||
           f_parameter_req_valid || f_lut_req_valid || macro_cim_en ||
           macro_global_en)) begin
        $fatal(1, "side effect while retire was backpressured");
      end
    end
  end

  initial begin : p_watchdog
    #20000;
    $fatal(1, "abi2_execute_fabric_tb global watchdog");
  end

  initial begin : p_test
    abi2_op_command_t pw;
    abi2_op_command_t resadd;
    abi2_op_command_t bad_dense;
    abi2_op_command_t cancelled;

    cmd_valid = 1'b0;
    cmd = '0;
    retire_ready = 1'b0;
    load_locked = 1'b0;
    weight_load_valid = 1'b0;
    weight_load_bank = '0;
    weight_load_row = '0;
    weight_load_data = '0;
    weight_load_strb = '0;
    parameter_load_valid = 1'b0;
    parameter_load_bank = '0;
    parameter_load_row = '0;
    parameter_load_data = '0;
    lut_load_valid = 1'b0;
    lut_load_addr = '0;
    lut_load_data = '0;
    host_mode = 1'b0;
    host_role = 1'b0;
    host_rd_valid = 1'b0;
    host_rd_buffer = ABI2_BUFFER_ACT_SRC;
    host_rd_lanes = '0;
    host_rd_addr = '0;
    host_rsp_ready = 1'b0;
    host_wr_valid = 1'b0;
    host_wr_buffer = ABI2_BUFFER_ACT_SRC;
    host_wr_lanes = '0;
    host_wr_addr = '0;
    host_wr_data = '0;
    command_active = 1'b0;

    repeat (5) @(posedge clk);
    rst_n = 1'b1;
    @(negedge clk);
    if (!quiescent || !cmd_ready) $fatal(1, "fabric not ready after reset");

    // Logical W[oc][ic] is a 4x4 identity matrix.  The four physical words
    // form one 16-byte logical line in bank order.
    $display("execute_fabric phase: load model");
    load_weight_word(0, 32'h0000_0001);
    load_weight_word(1, 32'h0000_0100);
    load_weight_word(2, 32'h0001_0000);
    load_weight_word(3, 32'h0100_0000);
    load_parameter(1, affine_record());
    load_parameter(2, affine_record());
    load_parameter(3, affine_record());
    load_parameter(4, affine_record());
    load_parameter(101, scale_record(0));
    load_parameter(102, scale_record(1));
    load_locked = 1'b1;

    $display("execute_fabric phase: PW-CIM");
    host_write4(ABI2_BUFFER_ACT_SRC, 13'd0, 8'sd3, -8'sd4, 8'sd5, 8'sd6);
    pw = common_command(ABI2_OPCODE_PWCONV, ABI2_ENGINE_CIM, 7'd1);
    pw.descriptor.src_base = 0;
    pw.descriptor.dst_base = 10;
    pw.descriptor.weight_base = 0;
    pw.descriptor.weight_end = 16;
    pw.descriptor.param_base = 0;
    issue_command(pw);
    expect_retire(16'h6201, 7'd1, ABI2_RUNTIME_ERROR_NONE, 17'd4,
                  1'b1, "PW-CIM");
    if ((cim_launches != 1) || (nfu_launches != 0) ||
        (copy_launches != 0) || (macro_compute_count != 1) ||
        (macro_program_count != 32)) begin
      $fatal(1, "PW route/program counts cim=%0d nfu=%0d copy=%0d prog=%0d compute=%0d",
             cim_launches, nfu_launches, copy_launches,
             macro_program_count, macro_compute_count);
    end
    host_expect4(ABI2_BUFFER_ACT_DST, 13'd10,
                 8'sd3, -8'sd4, 8'sd5, 8'sd6, "PW-CIM output");

    $display("execute_fabric phase: RESADD-NFU");
    host_write4(ABI2_BUFFER_F1_P0, 13'd20,
                8'sd1, 8'sd2, 8'sd3, 8'sd4);
    host_write4(ABI2_BUFFER_ACT_SRC, 13'd20,
                8'sd5, 8'sd6, 8'sd7, 8'sd8);
    resadd = common_command(ABI2_OPCODE_RESADD, ABI2_ENGINE_NFU, 7'd2);
    resadd.descriptor.src_base = 20;
    resadd.descriptor.dst_base = 30;
    resadd.descriptor.param_base = 100;
    issue_command(resadd);
    expect_retire(16'h6201, 7'd2, ABI2_RUNTIME_ERROR_NONE, 17'd4,
                  1'b1, "RESADD-NFU");
    if ((cim_launches != 1) || (nfu_launches != 1) ||
        (copy_launches != 0)) begin
      $fatal(1, "RESADD route counts cim=%0d nfu=%0d copy=%0d",
             cim_launches, nfu_launches, copy_launches);
    end
    host_expect4(ABI2_BUFFER_ACT_DST, 13'd30,
                 8'sd6, 8'sd8, 8'sd10, 8'sd12, "RESADD-NFU output");

    // A dense descriptor tagged NFU is consumed as a dispatch error.  It may
    // never be silently redirected to the NFU or create a memory side effect.
    $display("execute_fabric phase: reject dense-NFU");
    bad_dense = common_command(ABI2_OPCODE_PWCONV, ABI2_ENGINE_NFU, 7'd3);
    bad_dense.descriptor.src_base = 0;
    bad_dense.descriptor.dst_base = 40;
    bad_dense.descriptor.weight_base = 0;
    bad_dense.descriptor.weight_end = 16;
    issue_command(bad_dense);
    expect_retire(16'h6201, 7'd3, ABI2_RUNTIME_ERROR_DISPATCH, 17'd0,
                  1'b0, "dense-NFU rejection");
    if ((cim_launches != 1) || (nfu_launches != 1) ||
        (copy_launches != 0) || (arithmetic_commits != 0)) begin
      $fatal(1, "dense NFU fallback occurred cim=%0d nfu=%0d copy=%0d commits=%0d",
             cim_launches, nfu_launches, copy_launches, arithmetic_commits);
    end

    // A soft abort does not flush the SRAM services.  Trigger it with a W8
    // response already outstanding and prove that the retained CIM owner
    // drains that response before command-ready/quiescent returns.
    $display("execute_fabric phase: soft abort drain");
    cancelled = pw;
    cancelled.op_tag = 7'd4;
    cancelled.descriptor_index = 7'd4;
    cancelled.descriptor.dst_base = 50;
    issue_command(cancelled);
    wait_for_weight_accept();
    @(negedge clk);
    if (!f_weight_rsp_valid)
      $fatal(1, "soft abort did not catch an outstanding W8 response");
    abort = 1'b1;
    @(posedge clk);
    @(negedge clk);
    abort = 1'b0;
    expect_cancelled_quiescent("soft abort");

    // Hard flush shares a cancellation domain with model_mem and SPAD.  A
    // held response is intentionally discarded rather than retained as a
    // drain dependency, so recovery cannot deadlock.
    $display("execute_fabric phase: hard flush recovery");
    cancelled.op_tag = 7'd5;
    cancelled.descriptor_index = 7'd5;
    cancelled.descriptor.dst_base = 60;
    issue_command(cancelled);
    wait_for_weight_accept();
    @(negedge clk);
    if (!f_weight_rsp_valid)
      $fatal(1, "hard flush did not catch an outstanding W8 response");
    flush = 1'b1;
    @(posedge clk);
    @(negedge clk);
    flush = 1'b0;
    expect_cancelled_quiescent("hard flush");

    $display("abi2_execute_fabric_tb PASS");
    $finish;
  end
endmodule
