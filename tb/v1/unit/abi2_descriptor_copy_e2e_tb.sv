`timescale 1ns/1ps

module abi2_descriptor_copy_e2e_tb;
  import kws_npu_abi2_pkg::*;

  logic clk;
  logic rst_n;
  logic flush;
  logic src_role_is_b;

  // Raw descriptor stream presented to the combinational ABI2 decoder.  An
  // invalid descriptor is consumed locally; only a legal decode participates
  // in the COPY command ready/valid handshake.
  logic [127:0] raw_descriptor;
  logic [6:0]   descriptor_index;
  logic [6:0]   descriptor_count;
  logic         descriptor_stream_valid;
  logic         descriptor_stream_ready;
  logic         descriptor_valid;
  logic [7:0]   descriptor_error_detail;

  abi2_opcode_e      decoded_opcode;
  abi2_engine_e      decoded_engine;
  logic              decoded_last;
  logic              decoded_phase_barrier;
  logic              decoded_swap_on_done;
  logic              decoded_has_shortcut;
  logic              decoded_fuse_bias;
  logic              decoded_fuse_bn;
  logic              decoded_fuse_ssn;
  logic              decoded_fuse_relu;
  logic              decoded_fuse_silu;
  logic [1:0]        decoded_dilation_log2;
  abi2_pad_e         decoded_pad_mode;
  logic              decoded_stride_h_2;
  logic              decoded_stride_w_2;
  abi2_kernel_code_e decoded_kernel_h_code;
  abi2_kernel_code_e decoded_kernel_w_code;
  logic [2:0]        decoded_kernel_h;
  logic [2:0]        decoded_kernel_w;
  logic [5:0]        decoded_cin;
  logic [5:0]        decoded_cout;
  logic [5:0]        decoded_hin;
  logic [5:0]        decoded_hout;
  logic [6:0]        decoded_width;
  logic [12:0]       decoded_src_base;
  logic [12:0]       decoded_dst_base;
  abi2_buffer_e      decoded_src_sel;
  abi2_buffer_e      decoded_dst_sel;
  abi2_buffer_e      decoded_aux_sel;
  logic [12:0]       decoded_weight_base;
  logic [10:0]       decoded_param_base;
  logic [13:0]       decoded_src_end;
  logic [13:0]       decoded_dst_end;
  logic [13:0]       decoded_aux_end;
  logic [13:0]       decoded_weight_end;
  logic [16:0]       decoded_output_count;

  logic cmd_valid;
  logic cmd_ready;
  logic done_valid;
  logic done_ready;
  logic done_error;
  logic done_bounds_error;

  logic                             copy_rd_req_valid;
  logic                             copy_rd_req_ready;
  logic                             copy_spad_src_role_is_b;
  abi2_buffer_e                     copy_rd_buffer;
  logic [SPAD_BANK_COUNT-1:0]       copy_rd_lane_valid;
  logic [SPAD_BANK_COUNT-1:0][12:0] copy_rd_addr;
  logic                             copy_rd_rsp_valid;
  logic                             copy_rd_rsp_ready;
  logic [SPAD_BANK_COUNT-1:0]       copy_rd_rsp_lane_valid;
  logic [SPAD_BANK_COUNT-1:0][7:0]  copy_rd_rsp_data;
  logic                             copy_rd_rsp_bounds_error;
  logic                             copy_wr_valid;
  logic                             copy_wr_ready;
  abi2_buffer_e                     copy_wr_buffer;
  logic [SPAD_BANK_COUNT-1:0]       copy_wr_lane_valid;
  logic [SPAD_BANK_COUNT-1:0][12:0] copy_wr_addr;
  logic [SPAD_BANK_COUNT-1:0][7:0]  copy_wr_data;
  logic                             copy_wr_commit;
  logic                             copy_wr_bounds_error;

  logic                             host_select;
  logic                             host_rd_req_valid;
  abi2_buffer_e                     host_rd_buffer;
  logic [SPAD_BANK_COUNT-1:0]       host_rd_lane_valid;
  logic [SPAD_BANK_COUNT-1:0][12:0] host_rd_addr;
  logic                             host_rd_rsp_ready;
  logic                             host_wr_valid;
  abi2_buffer_e                     host_wr_buffer;
  logic [SPAD_BANK_COUNT-1:0]       host_wr_lane_valid;
  logic [SPAD_BANK_COUNT-1:0][12:0] host_wr_addr;
  logic [SPAD_BANK_COUNT-1:0][7:0]  host_wr_data;

  logic                             spad_rd_req_valid;
  logic                             spad_rd_req_ready;
  logic                             spad_src_role_is_b;
  abi2_buffer_e                     spad_rd_buffer;
  logic [SPAD_BANK_COUNT-1:0]       spad_rd_lane_valid;
  logic [SPAD_BANK_COUNT-1:0][12:0] spad_rd_addr;
  logic                             spad_rd_rsp_valid;
  logic                             spad_rd_rsp_ready;
  logic [SPAD_BANK_COUNT-1:0]       spad_rd_rsp_lane_valid;
  logic [SPAD_BANK_COUNT-1:0][7:0]  spad_rd_rsp_data;
  logic                             spad_rd_rsp_bounds_error;
  logic                             spad_wr_valid;
  logic                             spad_wr_ready;
  abi2_buffer_e                     spad_wr_buffer;
  logic [SPAD_BANK_COUNT-1:0]       spad_wr_lane_valid;
  logic [SPAD_BANK_COUNT-1:0][12:0] spad_wr_addr;
  logic [SPAD_BANK_COUNT-1:0][7:0]  spad_wr_data;
  logic                             spad_wr_commit;
  logic                             spad_wr_bounds_error;
  logic                             spad_bounds_error;

  int unsigned command_accepts;
  int unsigned engine_read_accepts;
  int unsigned engine_write_accepts;

  abi2_desc_decode u_decode (
    .raw_i                   (raw_descriptor),
    .descriptor_index_i      (descriptor_index),
    .descriptor_count_i      (descriptor_count),
    .descriptor_valid_o      (descriptor_valid),
    .error_detail_o          (descriptor_error_detail),
    .opcode_o                (decoded_opcode),
    .engine_o                (decoded_engine),
    .last_o                  (decoded_last),
    .phase_barrier_o         (decoded_phase_barrier),
    .swap_on_done_o          (decoded_swap_on_done),
    .has_shortcut_o          (decoded_has_shortcut),
    .fuse_bias_o             (decoded_fuse_bias),
    .fuse_bn_o               (decoded_fuse_bn),
    .fuse_ssn_o              (decoded_fuse_ssn),
    .fuse_relu_o             (decoded_fuse_relu),
    .fuse_silu_o             (decoded_fuse_silu),
    .dilation_log2_o         (decoded_dilation_log2),
    .pad_mode_o              (decoded_pad_mode),
    .stride_h_2_o            (decoded_stride_h_2),
    .stride_w_2_o            (decoded_stride_w_2),
    .kernel_h_code_o         (decoded_kernel_h_code),
    .kernel_w_code_o         (decoded_kernel_w_code),
    .kernel_h_o              (decoded_kernel_h),
    .kernel_w_o              (decoded_kernel_w),
    .cin_o                   (decoded_cin),
    .cout_o                  (decoded_cout),
    .hin_o                   (decoded_hin),
    .hout_o                  (decoded_hout),
    .width_o                 (decoded_width),
    .src_base_o              (decoded_src_base),
    .dst_base_o              (decoded_dst_base),
    .src_sel_o               (decoded_src_sel),
    .dst_sel_o               (decoded_dst_sel),
    .aux_sel_o               (decoded_aux_sel),
    .weight_base_o           (decoded_weight_base),
    .param_base_o            (decoded_param_base),
    .src_end_o               (decoded_src_end),
    .dst_end_o               (decoded_dst_end),
    .aux_end_o               (decoded_aux_end),
    .weight_end_o            (decoded_weight_end),
    .expected_output_count_o (decoded_output_count)
  );

  // The decoder itself is combinational.  This small issue boundary models a
  // sequencer: bad descriptors are rejected locally, while good descriptors
  // remain subject to the engine's ready signal.
  assign cmd_valid = descriptor_stream_valid && descriptor_valid;
  assign descriptor_stream_ready = descriptor_valid ? cmd_ready : 1'b1;

  abi2_copy_engine u_copy (
    .clk_i                      (clk),
    .rst_ni                     (rst_n),
    .flush_i                    (flush),
    .cmd_valid_i                (cmd_valid),
    .cmd_ready_o                (cmd_ready),
    .cmd_src_role_is_b_i        (src_role_is_b),
    .cmd_src_sel_i              (decoded_src_sel),
    .cmd_dst_sel_i              (decoded_dst_sel),
    .cmd_src_base_i             (decoded_src_base),
    .cmd_dst_base_i             (decoded_dst_base),
    .cmd_width_i                (decoded_width),
    .cmd_height_i               (decoded_hin),
    .cmd_channels_i             (decoded_cin),
    .done_valid_o               (done_valid),
    .done_ready_i               (done_ready),
    .done_error_o               (done_error),
    .done_bounds_error_o        (done_bounds_error),
    .spad_src_role_is_b_o       (copy_spad_src_role_is_b),
    .spad_rd_req_valid_o        (copy_rd_req_valid),
    .spad_rd_req_ready_i        (copy_rd_req_ready),
    .spad_rd_buffer_o           (copy_rd_buffer),
    .spad_rd_lane_valid_o       (copy_rd_lane_valid),
    .spad_rd_addr_o             (copy_rd_addr),
    .spad_rd_rsp_valid_i        (copy_rd_rsp_valid),
    .spad_rd_rsp_ready_o        (copy_rd_rsp_ready),
    .spad_rd_rsp_lane_valid_i   (copy_rd_rsp_lane_valid),
    .spad_rd_rsp_data_i         (copy_rd_rsp_data),
    .spad_rd_rsp_bounds_error_i (copy_rd_rsp_bounds_error),
    .spad_wr_valid_o            (copy_wr_valid),
    .spad_wr_ready_i            (copy_wr_ready),
    .spad_wr_buffer_o           (copy_wr_buffer),
    .spad_wr_lane_valid_o       (copy_wr_lane_valid),
    .spad_wr_addr_o             (copy_wr_addr),
    .spad_wr_data_o             (copy_wr_data),
    .spad_wr_commit_i           (copy_wr_commit),
    .spad_wr_bounds_error_i     (copy_wr_bounds_error)
  );

  activation_spad_a8 u_spad (
    .clk_i                 (clk),
    .rst_ni                (rst_n),
    .flush_i               (flush),
    .src_role_is_b_i       (spad_src_role_is_b),
    .rd_req_valid_i        (spad_rd_req_valid),
    .rd_req_ready_o        (spad_rd_req_ready),
    .rd_buffer_i           (spad_rd_buffer),
    .rd_lane_valid_i       (spad_rd_lane_valid),
    .rd_addr_i             (spad_rd_addr),
    .rd_rsp_valid_o        (spad_rd_rsp_valid),
    .rd_rsp_ready_i        (spad_rd_rsp_ready),
    .rd_rsp_lane_valid_o   (spad_rd_rsp_lane_valid),
    .rd_rsp_data_o         (spad_rd_rsp_data),
    .rd_rsp_bounds_error_o (spad_rd_rsp_bounds_error),
    .wr_valid_i            (spad_wr_valid),
    .wr_ready_o            (spad_wr_ready),
    .wr_buffer_i           (spad_wr_buffer),
    .wr_lane_valid_i       (spad_wr_lane_valid),
    .wr_addr_i             (spad_wr_addr),
    .wr_data_i             (spad_wr_data),
    .wr_commit_o           (spad_wr_commit),
    .wr_bounds_error_o     (spad_wr_bounds_error),
    .bounds_error_o        (spad_bounds_error)
  );

  // Testbench host access owns the SPAD only while the engine is idle.  The
  // command task changes host_select before accepting a legal command.
  always_comb begin
    spad_src_role_is_b = host_select ? src_role_is_b :
                         copy_spad_src_role_is_b;
    spad_rd_req_valid = host_select ? host_rd_req_valid : copy_rd_req_valid;
    spad_rd_buffer = host_select ? host_rd_buffer : copy_rd_buffer;
    spad_rd_lane_valid = host_select ? host_rd_lane_valid :
                         copy_rd_lane_valid;
    spad_rd_addr = host_select ? host_rd_addr : copy_rd_addr;
    copy_rd_req_ready = !host_select && spad_rd_req_ready;

    spad_rd_rsp_ready = host_select ? host_rd_rsp_ready : copy_rd_rsp_ready;
    copy_rd_rsp_valid = !host_select && spad_rd_rsp_valid;
    copy_rd_rsp_lane_valid = spad_rd_rsp_lane_valid;
    copy_rd_rsp_data = spad_rd_rsp_data;
    copy_rd_rsp_bounds_error = spad_rd_rsp_bounds_error;

    spad_wr_valid = host_select ? host_wr_valid : copy_wr_valid;
    spad_wr_buffer = host_select ? host_wr_buffer : copy_wr_buffer;
    spad_wr_lane_valid = host_select ? host_wr_lane_valid :
                        copy_wr_lane_valid;
    spad_wr_addr = host_select ? host_wr_addr : copy_wr_addr;
    spad_wr_data = host_select ? host_wr_data : copy_wr_data;
    copy_wr_ready = !host_select && spad_wr_ready;
    copy_wr_commit = !host_select && spad_wr_commit;
    copy_wr_bounds_error = !host_select && spad_wr_bounds_error;
  end

  always #5 clk = ~clk;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      command_accepts     <= 0;
      engine_read_accepts <= 0;
      engine_write_accepts <= 0;
    end else begin
      if (cmd_valid && cmd_ready) begin
        command_accepts <= command_accepts + 1;
      end
      if (!host_select && spad_rd_req_valid && spad_rd_req_ready) begin
        engine_read_accepts <= engine_read_accepts + 1;
      end
      if (!host_select && spad_wr_valid && spad_wr_ready) begin
        engine_write_accepts <= engine_write_accepts + 1;
      end
      if (!host_select && spad_bounds_error) begin
        $fatal(1, "validated COPY caused a SPAD bounds error");
      end
      if (done_valid && !done_ready &&
          (copy_rd_req_valid || copy_wr_valid)) begin
        $fatal(1, "COPY produced a SPAD request while completion was pending");
      end
    end
  end

  function automatic logic [31:0] put_word_field(
    input logic [31:0] word,
    input logic [31:0] mask,
    input int unsigned shift,
    input logic [31:0] value
  );
    put_word_field = (word & ~mask) | ((value << shift) & mask);
  endfunction

  // This helper intentionally consumes the generated WORD/MASK/SHIFT triplets
  // rather than duplicating any ABI bit positions in the testbench.
  function automatic abi2_descriptor_raw_t put_descriptor_field(
    input abi2_descriptor_raw_t descriptor,
    input int unsigned          word_index,
    input logic [31:0]          mask,
    input int unsigned          shift,
    input logic [31:0]          value
  );
    abi2_descriptor_raw_t updated;
    begin
      updated = descriptor;
      case (word_index)
        0: updated.w0 = put_word_field(updated.w0, mask, shift, value);
        1: updated.w1 = put_word_field(updated.w1, mask, shift, value);
        2: updated.w2 = put_word_field(updated.w2, mask, shift, value);
        3: updated.w3 = put_word_field(updated.w3, mask, shift, value);
        default: updated = descriptor;
      endcase
      put_descriptor_field = updated;
    end
  endfunction

  function automatic logic [127:0] make_copy_descriptor(
    input logic              last_value,
    input abi2_buffer_e      source,
    input abi2_buffer_e      destination,
    input logic [12:0]       source_base,
    input logic [12:0]       destination_base,
    input logic [6:0]        width,
    input logic [5:0]        height,
    input logic [5:0]        channels
  );
    abi2_descriptor_raw_t descriptor;
    begin
      descriptor = '0;
      descriptor = put_descriptor_field(
          descriptor, DESC_OPCODE_WORD, DESC_OPCODE_MASK,
          DESC_OPCODE_SHIFT, ABI2_OPCODE_COPY);
      descriptor = put_descriptor_field(
          descriptor, DESC_ENGINE_WORD, DESC_ENGINE_MASK,
          DESC_ENGINE_SHIFT, ABI2_ENGINE_NFU);
      descriptor = put_descriptor_field(
          descriptor, DESC_LAST_WORD, DESC_LAST_MASK,
          DESC_LAST_SHIFT, last_value);
      descriptor = put_descriptor_field(
          descriptor, DESC_PAD_MODE_WORD, DESC_PAD_MODE_MASK,
          DESC_PAD_MODE_SHIFT, ABI2_PAD_MODE_VALID);
      descriptor = put_descriptor_field(
          descriptor, DESC_KERNEL_H_CODE_WORD, DESC_KERNEL_H_CODE_MASK,
          DESC_KERNEL_H_CODE_SHIFT, ABI2_KERNEL_CODE_K1);
      descriptor = put_descriptor_field(
          descriptor, DESC_KERNEL_W_CODE_WORD, DESC_KERNEL_W_CODE_MASK,
          DESC_KERNEL_W_CODE_SHIFT, ABI2_KERNEL_CODE_K1);

      descriptor = put_descriptor_field(
          descriptor, DESC_CIN_WORD, DESC_CIN_MASK,
          DESC_CIN_SHIFT, channels);
      descriptor = put_descriptor_field(
          descriptor, DESC_COUT_WORD, DESC_COUT_MASK,
          DESC_COUT_SHIFT, channels);
      descriptor = put_descriptor_field(
          descriptor, DESC_HIN_WORD, DESC_HIN_MASK,
          DESC_HIN_SHIFT, height);
      descriptor = put_descriptor_field(
          descriptor, DESC_HOUT_WORD, DESC_HOUT_MASK,
          DESC_HOUT_SHIFT, height);
      descriptor = put_descriptor_field(
          descriptor, DESC_WIDTH_WORD, DESC_WIDTH_MASK,
          DESC_WIDTH_SHIFT, width);

      descriptor = put_descriptor_field(
          descriptor, DESC_SRC_BASE_WORD, DESC_SRC_BASE_MASK,
          DESC_SRC_BASE_SHIFT, source_base);
      descriptor = put_descriptor_field(
          descriptor, DESC_DST_BASE_WORD, DESC_DST_BASE_MASK,
          DESC_DST_BASE_SHIFT, destination_base);
      descriptor = put_descriptor_field(
          descriptor, DESC_SRC_SEL_WORD, DESC_SRC_SEL_MASK,
          DESC_SRC_SEL_SHIFT, source);
      descriptor = put_descriptor_field(
          descriptor, DESC_DST_SEL_WORD, DESC_DST_SEL_MASK,
          DESC_DST_SEL_SHIFT, destination);
      descriptor = put_descriptor_field(
          descriptor, DESC_AUX_SEL_WORD, DESC_AUX_SEL_MASK,
          DESC_AUX_SEL_SHIFT, ABI2_BUFFER_ACT_SRC);

      descriptor = put_descriptor_field(
          descriptor, DESC_PARAM_BASE_WORD, DESC_PARAM_BASE_MASK,
          DESC_PARAM_BASE_SHIFT, OP_HEADER_INDEX_MOD4);
      make_copy_descriptor = descriptor;
    end
  endfunction

  function automatic logic [7:0] first_value(
    input int unsigned position,
    input int unsigned group,
    input int unsigned lane
  );
    first_value = 8'h10 + position * 9 + group * 4 + lane;
  endfunction

  function automatic logic [7:0] second_value(
    input int unsigned position,
    input int unsigned lane
  );
    second_value = 8'h70 + position * 8 + lane;
  endfunction

  task automatic host_write_word(
    input abi2_buffer_e                    buffer,
    input logic [12:0]                     entry,
    input logic [SPAD_BANK_COUNT-1:0]      lane_mask,
    input logic [SPAD_BANK_COUNT-1:0][7:0] data,
    input string                           case_name
  );
    begin
      if (!host_select) begin
        $fatal(1, "%s: host write attempted while engine owned SPAD", case_name);
      end
      @(negedge clk);
      host_wr_buffer = buffer;
      host_wr_lane_valid = lane_mask;
      host_wr_data = data;
      for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
        host_wr_addr[lane] = entry;
      end
      host_wr_valid = 1'b1;
      #1;
      if (!spad_wr_ready) begin
        $fatal(1, "%s: host write port was not ready", case_name);
      end
      @(posedge clk);
      @(negedge clk);
      host_wr_valid = 1'b0;
      if (!spad_wr_commit || spad_wr_bounds_error) begin
        $fatal(1, "%s: host write failed commit=%0b bounds=%0b",
               case_name, spad_wr_commit, spad_wr_bounds_error);
      end
      @(posedge clk);
      @(negedge clk);
      if (spad_wr_commit || spad_wr_bounds_error) begin
        $fatal(1, "%s: host write status did not clear", case_name);
      end
    end
  endtask

  task automatic host_read_word(
    input abi2_buffer_e                    buffer,
    input logic [12:0]                     entry,
    input logic [SPAD_BANK_COUNT-1:0]      lane_mask,
    input logic [SPAD_BANK_COUNT-1:0][7:0] expected,
    input string                           case_name
  );
    begin
      if (!host_select) begin
        $fatal(1, "%s: host read attempted while engine owned SPAD", case_name);
      end
      @(negedge clk);
      host_rd_buffer = buffer;
      host_rd_lane_valid = lane_mask;
      for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
        host_rd_addr[lane] = entry;
      end
      host_rd_req_valid = 1'b1;
      host_rd_rsp_ready = 1'b0;
      #1;
      if (!spad_rd_req_ready) begin
        $fatal(1, "%s: host read request was not ready", case_name);
      end
      @(posedge clk);
      @(negedge clk);
      host_rd_req_valid = 1'b0;
      if (!spad_rd_rsp_valid || spad_rd_rsp_bounds_error ||
          (spad_rd_rsp_lane_valid !== lane_mask) ||
          (spad_rd_rsp_data !== expected)) begin
        $fatal(1,
               "%s: host read mismatch valid=%0b bounds=%0b lanes=%h/%h data=%h/%h",
               case_name, spad_rd_rsp_valid, spad_rd_rsp_bounds_error,
               spad_rd_rsp_lane_valid, lane_mask, spad_rd_rsp_data, expected);
      end
      host_rd_rsp_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      host_rd_rsp_ready = 1'b0;
      if (spad_rd_rsp_valid) begin
        $fatal(1, "%s: host read response did not retire", case_name);
      end
    end
  endtask

  task automatic submit_legal_descriptor(
    input logic [127:0] descriptor,
    input logic [6:0]   index_value,
    input logic [6:0]   count_value,
    input logic         expected_last,
    input logic [12:0]  expected_src_base,
    input logic [12:0]  expected_dst_base,
    input logic [6:0]   expected_width,
    input logic [5:0]   expected_height,
    input logic [5:0]   expected_channels,
    input string        case_name
  );
    int unsigned accepts_before;
    int unsigned groups;
    int unsigned footprint;
    begin
      if (!host_select || !cmd_ready) begin
        $fatal(1, "%s: legal issue did not start from idle", case_name);
      end
      accepts_before = command_accepts;
      groups = (int'(expected_channels) + (SPAD_BANK_COUNT - 1)) /
               SPAD_BANK_COUNT;
      footprint = int'(expected_width) * int'(expected_height) * groups;

      @(negedge clk);
      raw_descriptor = descriptor;
      descriptor_index = index_value;
      descriptor_count = count_value;
      descriptor_stream_valid = 1'b1;
      host_select = 1'b0;
      #1;
      if (!descriptor_valid ||
          (descriptor_error_detail != u_decode.DETAIL_NONE) ||
          !descriptor_stream_ready || !cmd_valid || !cmd_ready) begin
        $fatal(1,
               "%s: descriptor did not reach ready engine valid=%0b detail=%h stream_ready=%0b cmd=%0b/%0b",
               case_name, descriptor_valid, descriptor_error_detail,
               descriptor_stream_ready, cmd_valid, cmd_ready);
      end
      if ((decoded_opcode != ABI2_OPCODE_COPY) ||
          (decoded_engine != ABI2_ENGINE_NFU) ||
          (decoded_last != expected_last) ||
          (decoded_src_sel != ABI2_BUFFER_ACT_SRC) ||
          (decoded_dst_sel != ABI2_BUFFER_ACT_DST) ||
          (decoded_src_base != expected_src_base) ||
          (decoded_dst_base != expected_dst_base) ||
          (decoded_width != expected_width) ||
          (decoded_hin != expected_height) ||
          (decoded_hout != expected_height) ||
          (decoded_cin != expected_channels) ||
          (decoded_cout != expected_channels) ||
          (decoded_src_end != (int'(expected_src_base) + footprint)) ||
          (decoded_dst_end != (int'(expected_dst_base) + footprint)) ||
          (decoded_output_count !=
           (int'(expected_width) * int'(expected_height) *
            int'(expected_channels)))) begin
        $fatal(1, "%s: decoded COPY fields/derived footprint mismatch", case_name);
      end
      @(posedge clk);
      @(negedge clk);
      descriptor_stream_valid = 1'b0;
      if (command_accepts != (accepts_before + 1)) begin
        $fatal(1, "%s: legal descriptor was not accepted exactly once", case_name);
      end
    end
  endtask

  task automatic wait_for_done(input string case_name);
    int unsigned cycles;
    begin
      cycles = 0;
      while (!done_valid && (cycles < 4000)) begin
        @(posedge clk);
        @(negedge clk);
        cycles = cycles + 1;
      end
      if (!done_valid || done_error || done_bounds_error || cmd_ready) begin
        $fatal(1,
               "%s: bad completion valid=%0b error=%0b bounds=%0b cmd_ready=%0b",
               case_name, done_valid, done_error, done_bounds_error, cmd_ready);
      end
      repeat (2) begin
        if (!done_valid || done_error || done_bounds_error ||
            copy_rd_req_valid || copy_wr_valid) begin
          $fatal(1, "%s: completion changed under backpressure", case_name);
        end
        @(posedge clk);
        @(negedge clk);
      end
      done_ready = 1'b1;
      @(posedge clk);
      @(negedge clk);
      done_ready = 1'b0;
      host_select = 1'b1;
      #1;
      if (done_valid || !cmd_ready) begin
        $fatal(1, "%s: completion did not return engine to idle", case_name);
      end
    end
  endtask

  task automatic reject_descriptor(
    input logic [127:0] descriptor,
    input logic [6:0]   index_value,
    input logic [6:0]   count_value,
    input logic [7:0]   expected_detail,
    input abi2_buffer_e guard_buffer,
    input logic [12:0]  guard_entry,
    input logic [SPAD_BANK_COUNT-1:0][7:0] guard_data,
    input string        case_name
  );
    int unsigned commands_before;
    int unsigned reads_before;
    int unsigned writes_before;
    begin
      if (!host_select || !cmd_ready) begin
        $fatal(1, "%s: rejection did not start from idle", case_name);
      end
      commands_before = command_accepts;
      reads_before = engine_read_accepts;
      writes_before = engine_write_accepts;

      // Grant the engine-side SPAD path while presenting the descriptor.  If
      // the decode gate were wrong, the command would be observable here.
      @(negedge clk);
      host_select = 1'b0;
      raw_descriptor = descriptor;
      descriptor_index = index_value;
      descriptor_count = count_value;
      descriptor_stream_valid = 1'b1;
      #1;
      if (descriptor_valid ||
          (descriptor_error_detail != expected_detail) ||
          !descriptor_stream_ready || cmd_valid) begin
        $fatal(1,
               "%s: bad rejection valid=%0b detail=%h/%h ready=%0b cmd_valid=%0b",
               case_name, descriptor_valid, descriptor_error_detail,
               expected_detail, descriptor_stream_ready, cmd_valid);
      end
      @(posedge clk);
      @(negedge clk);
      descriptor_stream_valid = 1'b0;

      repeat (8) begin
        @(posedge clk);
        @(negedge clk);
      end
      if ((command_accepts != commands_before) ||
          (engine_read_accepts != reads_before) ||
          (engine_write_accepts != writes_before) ||
          done_valid || !cmd_ready || copy_rd_req_valid || copy_wr_valid) begin
        $fatal(1,
               "%s: rejected descriptor reached engine cmd=%0d/%0d rd=%0d/%0d wr=%0d/%0d",
               case_name, command_accepts, commands_before,
               engine_read_accepts, reads_before,
               engine_write_accepts, writes_before);
      end
      host_select = 1'b1;
      #1;
      host_read_word(guard_buffer, guard_entry, {SPAD_BANK_COUNT{1'b1}},
                     guard_data, case_name);
    end
  endtask

  initial begin : p_watchdog
    #1000000;
    $fatal(1, "abi2_descriptor_copy_e2e_tb timeout");
  end

  initial begin : p_test
    logic [127:0] descriptor0;
    logic [127:0] descriptor1;
    logic [127:0] bad_descriptor;
    abi2_descriptor_raw_t descriptor_fields;
    logic [SPAD_BANK_COUNT-1:0][7:0] source_data;
    logic [SPAD_BANK_COUNT-1:0][7:0] destination_data;
    logic [SPAD_BANK_COUNT-1:0][7:0] expected_data;
    logic [SPAD_BANK_COUNT-1:0][7:0] guard_data;
    int unsigned reads_before;
    int unsigned writes_before;

    clk                     = 1'b0;
    rst_n                   = 1'b0;
    flush                   = 1'b0;
    src_role_is_b           = 1'b0;
    raw_descriptor          = '0;
    descriptor_index        = '0;
    descriptor_count        = '0;
    descriptor_stream_valid = 1'b0;
    done_ready              = 1'b0;
    host_select             = 1'b1;
    host_rd_req_valid       = 1'b0;
    host_rd_buffer          = ABI2_BUFFER_ACT_SRC;
    host_rd_lane_valid      = '0;
    host_rd_addr            = '0;
    host_rd_rsp_ready       = 1'b0;
    host_wr_valid           = 1'b0;
    host_wr_buffer          = ABI2_BUFFER_ACT_SRC;
    host_wr_lane_valid      = '0;
    host_wr_addr            = '0;
    host_wr_data            = '0;

    if ((SPAD_BANK_COUNT != 4) || (SPAD_WORD_BYTES != 4) ||
        (ACTIVATION_ENTRIES_PER_BANK != 8192)) begin
      $fatal(1, "ABI2 SPAD constants changed");
    end

    repeat (4) @(posedge clk);
    @(negedge clk);
    rst_n = 1'b1;
    #1;
    if (!cmd_ready || !spad_rd_req_ready || !spad_wr_ready) begin
      $fatal(1, "integrated endpoints did not leave reset");
    end

    // Descriptor 0 of a two-entry stream: 3x2 spatial positions and C=5
    // create twelve C4 transfers, with only lane 0 valid in every tail group.
    descriptor0 = make_copy_descriptor(
        1'b0, ABI2_BUFFER_ACT_SRC, ABI2_BUFFER_ACT_DST,
        13'd7, 13'd29, 7'd3, 6'd2, 6'd5);
    for (integer position = 0; position < 6; position = position + 1) begin
      for (integer group = 0; group < 2; group = group + 1) begin
        source_data = '0;
        destination_data = '0;
        for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
          if ((group * SPAD_BANK_COUNT + lane) < 5) begin
            source_data[lane] = first_value(position, group, lane);
          end
          destination_data[lane] = 8'he0 + lane;
        end
        host_write_word(
            ABI2_BUFFER_ACT_SRC, 13'(7 + position * 2 + group),
            (group == 0) ? 4'b1111 : 4'b0001,
            source_data, "seed descriptor0 source");
        host_write_word(
            ABI2_BUFFER_ACT_DST, 13'(29 + position * 2 + group),
            4'b1111, destination_data, "seed descriptor0 destination");
      end
    end

    reads_before = engine_read_accepts;
    writes_before = engine_write_accepts;
    submit_legal_descriptor(
        descriptor0, 7'd0, 7'd2, 1'b0,
        13'd7, 13'd29, 7'd3, 6'd2, 6'd5,
        "descriptor0 decode-to-copy");
    wait_for_done("descriptor0 completion");
    if (((engine_read_accepts - reads_before) != 12) ||
        ((engine_write_accepts - writes_before) != 12)) begin
      $fatal(1, "descriptor0 transaction count mismatch read=%0d write=%0d",
             engine_read_accepts - reads_before,
             engine_write_accepts - writes_before);
    end
    for (integer position = 0; position < 6; position = position + 1) begin
      for (integer group = 0; group < 2; group = group + 1) begin
        expected_data = '0;
        for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
          if ((group * SPAD_BANK_COUNT + lane) < 5) begin
            expected_data[lane] = first_value(position, group, lane);
          end else begin
            expected_data[lane] = 8'he0 + lane;
          end
        end
        host_read_word(
            ABI2_BUFFER_ACT_DST, 13'(29 + position * 2 + group),
            4'b1111, expected_data, "verify descriptor0 full destination");
      end
    end

    // Descriptor 1 is the unique LAST entry.  Different bases and a 2x1x3
    // shape prove that every accepted descriptor dynamically reloads the job.
    descriptor1 = make_copy_descriptor(
        1'b1, ABI2_BUFFER_ACT_SRC, ABI2_BUFFER_ACT_DST,
        13'd90, 13'd110, 7'd2, 6'd1, 6'd3);
    for (integer position = 0; position < 2; position = position + 1) begin
      source_data = '0;
      destination_data = '0;
      for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
        if (lane < 3) begin
          source_data[lane] = second_value(position, lane);
        end
        destination_data[lane] = 8'hc0 + lane;
      end
      host_write_word(ABI2_BUFFER_ACT_SRC, 13'(90 + position), 4'b0111,
                      source_data, "seed descriptor1 source");
      host_write_word(ABI2_BUFFER_ACT_DST, 13'(110 + position), 4'b1111,
                      destination_data, "seed descriptor1 destination");
    end

    reads_before = engine_read_accepts;
    writes_before = engine_write_accepts;
    submit_legal_descriptor(
        descriptor1, 7'd1, 7'd2, 1'b1,
        13'd90, 13'd110, 7'd2, 6'd1, 6'd3,
        "descriptor1 dynamic shape");
    wait_for_done("descriptor1 completion");
    if (((engine_read_accepts - reads_before) != 2) ||
        ((engine_write_accepts - writes_before) != 2)) begin
      $fatal(1, "descriptor1 transaction count mismatch read=%0d write=%0d",
             engine_read_accepts - reads_before,
             engine_write_accepts - writes_before);
    end
    for (integer position = 0; position < 2; position = position + 1) begin
      for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
        expected_data[lane] = (lane < 3) ?
                              second_value(position, lane) : (8'hc0 + lane);
      end
      host_read_word(ABI2_BUFFER_ACT_DST, 13'(110 + position), 4'b1111,
                     expected_data, "verify descriptor1 dynamic destination");
    end

    // Each invalid descriptor owns a preloaded target guard.  The issue gate
    // must reject it before command acceptance and preserve every guard byte.
    guard_data = '{8'ha4, 8'ha3, 8'ha2, 8'ha1};
    host_write_word(ABI2_BUFFER_ACT_DST, 13'd500, 4'b1111,
                    guard_data, "seed reserved guard");
    bad_descriptor = make_copy_descriptor(
        1'b1, ABI2_BUFFER_ACT_SRC, ABI2_BUFFER_ACT_DST,
        13'd400, 13'd500, 7'd1, 6'd1, 6'd4);
    descriptor_fields = abi2_descriptor_raw_t'(bad_descriptor);
    descriptor_fields = put_descriptor_field(
        descriptor_fields, DESC_RESERVED_W0_WORD, DESC_RESERVED_W0_MASK,
        DESC_RESERVED_W0_SHIFT, 1);
    bad_descriptor = descriptor_fields;
    reject_descriptor(
        bad_descriptor, 7'd0, 7'd1, u_decode.DETAIL_RESERVED,
        ABI2_BUFFER_ACT_DST, 13'd500, guard_data,
        "reserved descriptor rejection");

    guard_data = '{8'hb4, 8'hb3, 8'hb2, 8'hb1};
    host_write_word(ABI2_BUFFER_ACT_DST, 13'd520, 4'b1111,
                    guard_data, "seed geometry guard");
    bad_descriptor = make_copy_descriptor(
        1'b1, ABI2_BUFFER_ACT_SRC, ABI2_BUFFER_ACT_DST,
        13'd410, 13'd520, 7'd2, 6'd2, 6'd4);
    descriptor_fields = abi2_descriptor_raw_t'(bad_descriptor);
    descriptor_fields = put_descriptor_field(
        descriptor_fields, DESC_HOUT_WORD, DESC_HOUT_MASK,
        DESC_HOUT_SHIFT, 1);
    bad_descriptor = descriptor_fields;
    reject_descriptor(
        bad_descriptor, 7'd0, 7'd1, u_decode.DETAIL_GEOMETRY,
        ABI2_BUFFER_ACT_DST, 13'd520, guard_data,
        "geometry descriptor rejection");

    guard_data = '{8'hd4, 8'hd3, 8'hd2, 8'hd1};
    host_write_word(ABI2_BUFFER_ACT_DST, 13'd8190, 4'b1111,
                    guard_data, "seed footprint guard");
    bad_descriptor = make_copy_descriptor(
        1'b1, ABI2_BUFFER_ACT_SRC, ABI2_BUFFER_ACT_DST,
        13'd600, 13'd8190, 7'd3, 6'd2, 6'd5);
    reject_descriptor(
        bad_descriptor, 7'd0, 7'd1, u_decode.DETAIL_SPAD_RANGE,
        ABI2_BUFFER_ACT_DST, 13'd8190, guard_data,
        "SPAD footprint descriptor rejection");

    if ((command_accepts != 2) || done_valid || !cmd_ready) begin
      $fatal(1, "unexpected final command/completion state accepts=%0d",
             command_accepts);
    end
    $display("abi2_descriptor_copy_e2e_tb PASS");
    $finish;
  end

endmodule
