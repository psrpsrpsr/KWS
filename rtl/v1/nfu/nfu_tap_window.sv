`timescale 1ns/1ps

// Spatial tap address generator shared by the NFU dense-CONV and DW-CONV
// front ends.
//
// channel_group_i has deliberately different, but compatible, meanings:
//   * CONV2D: input-channel group.  The window is replayed for each output
//     channel group by the DOT scheduler.
//   * DWCONV: input/output-channel group (cin == cout).
//
// tap_index_i is spatial-only and uses kernel-row, then kernel-column order.
// For dense CONV, weight_byte_index_o is k within one W[oc][k] row.  For DW,
// it is the offset within the tap-major W[tap][channel] array.  In both cases
// the consumer adds desc.weight_base; dense CONV additionally adds oc*K.
//
// A padding lane remains architecturally valid, but padding_zero_o is set and
// spad_read_mask_o is clear.  Consequently, SAME_ZERO never issues a negative
// or out-of-image SPAD access.  Tail channels instead clear lane_valid_o.
//
// The response/error slot is one-entry elastic storage.  All payload and error
// metadata remain stable under backpressure, and flush_i discards the slot.
module nfu_tap_window (
  input  logic                            clk_i,
  input  logic                            rst_ni,
  input  logic                            flush_i,

  input  logic                            req_valid_i,
  output logic                            req_ready_o,
  input  kws_npu_pkg::op_cmd_t            cmd_i,
  input  logic [6:0]                      output_w_i,
  input  logic [5:0]                      output_h_i,
  input  logic [3:0]                      channel_group_i,
  input  logic [4:0]                      tap_index_i,

  output logic                            rsp_valid_o,
  input  logic                            rsp_ready_i,
  output logic [15:0]                     rsp_job_id_o,
  output logic [6:0]                      rsp_op_tag_o,
  output logic [6:0]                      rsp_desc_index_o,
  output kws_npu_pkg::npu_buffer_e        src_buffer_o,
  output logic [3:0]                      lane_valid_o,
  output logic [3:0]                      padding_zero_o,
  output logic [3:0]                      spad_read_mask_o,
  output logic [3:0][1:0]                 src_bank_o,
  output logic [3:0][12:0]                src_addr_o,
  output logic [3:0][12:0]                weight_byte_index_o,
  output logic [2:0]                      tap_h_o,
  output logic [2:0]                      tap_w_o,
  output logic signed [9:0]               input_h_o,
  output logic signed [9:0]               input_w_o,
  output logic                            tap_last_o,

  output logic                            err_valid_o,
  input  logic                            err_ready_i,
  output kws_npu_pkg::npu_error_event_t   err_o
);

  import kws_npu_pkg::*;

  localparam logic [7:0] DETAIL_GEOMETRY = 8'h01;
  localparam logic [7:0] DETAIL_COORD    = 8'h02;
  localparam logic [7:0] DETAIL_TAP      = 8'h03;
  localparam logic [7:0] DETAIL_GROUP    = 8'h04;
  localparam logic [7:0] DETAIL_BOUNDS   = 8'h05;

  logic entry_valid_q;
  logic entry_error_q;

  logic [15:0] rsp_job_id_q;
  logic [6:0]  rsp_op_tag_q;
  logic [6:0]  rsp_desc_index_q;
  npu_buffer_e src_buffer_q;
  logic [3:0] lane_valid_q;
  logic [3:0] padding_zero_q;
  logic [3:0][1:0] src_bank_q;
  logic [3:0][12:0] src_addr_q;
  logic [3:0][12:0] weight_byte_index_q;
  logic [2:0] tap_h_q;
  logic [2:0] tap_w_q;
  logic signed [9:0] input_h_q;
  logic signed [9:0] input_w_q;
  logic tap_last_q;
  npu_error_event_t err_q;

  logic calc_error_c;
  npu_error_event_t calc_err_c;
  logic [3:0] calc_lane_valid_c;
  logic [3:0] calc_padding_zero_c;
  logic [3:0][1:0] calc_src_bank_c;
  logic [3:0][12:0] calc_src_addr_c;
  logic [3:0][12:0] calc_weight_byte_index_c;
  logic [3:0][5:0] calc_channel_index_c;
  logic [2:0] calc_tap_h_c;
  logic [2:0] calc_tap_w_c;
  logic signed [9:0] calc_input_h_c;
  logic signed [9:0] calc_input_w_c;
  logic calc_tap_last_c;

  logic entry_ready_c;

  integer dilation_value;
  integer effective_h;
  integer effective_w;
  integer pad_h;
  integer pad_w;
  integer calc_hout;
  integer calc_wout;
  integer numerator_h;
  integer numerator_w;
  integer tap_count;
  integer cin_groups;
  integer input_h_value;
  integer input_w_value;
  integer position_value;
  integer source_addr_value;
  integer weight_index_value;
  integer source_depth;

  logic kernel_shape_supported_c;
  logic opcode_supported_c;
  logic geometry_invalid_c;
  logic coordinate_invalid_c;
  logic tap_invalid_c;
  logic group_invalid_c;
  logic source_bounds_c;
  logic spatial_padding_c;
  logic source_is_p_c;

  // Only shifts/adds occur in the address path.  This helper is intentionally
  // not written with a variable '*' so synthesis does not infer a DSP for the
  // WHC bank-local row calculation.
  function automatic integer unsigned mul_shift_add(
    input integer unsigned multiplicand,
    input integer unsigned multiplier
  );
    integer unsigned result;
    integer bit_index;
    begin
      result = 0;
      for (bit_index = 0; bit_index < 7; bit_index = bit_index + 1) begin
        if ((multiplier >> bit_index) & 1) begin
          result = result + (multiplicand << bit_index);
        end
      end
      return result;
    end
  endfunction

  always_comb begin
    dilation_value = 1 << cmd_i.desc.dilation_log2;
    effective_h = ((int'(cmd_i.desc.kernel_h) - 1) <<
                   cmd_i.desc.dilation_log2) + 1;
    effective_w = ((int'(cmd_i.desc.kernel_w) - 1) <<
                   cmd_i.desc.dilation_log2) + 1;
    pad_h = (cmd_i.desc.pad_mode == PAD_SAME_ZERO) ?
            ((effective_h - 1) >> 1) : 0;
    pad_w = ((cmd_i.desc.pad_mode == PAD_SAME_ZERO) ||
             (cmd_i.desc.pad_mode == PAD_VALID_H_SAME_W)) ?
            ((effective_w - 1) >> 1) : 0;

    numerator_h = int'(cmd_i.desc.hin) + (pad_h << 1) - effective_h;
    numerator_w = int'(cmd_i.desc.width) + (pad_w << 1) - effective_w;
    calc_hout = (numerator_h >= 0) ?
                ((numerator_h >> cmd_i.desc.stride_h_2) + 1) : 0;
    calc_wout = (numerator_w >= 0) ?
                ((numerator_w >> cmd_i.desc.stride_w_2) + 1) : 0;

    opcode_supported_c = ((cmd_i.desc.opcode == OP_CONV2D) ||
                          (cmd_i.desc.opcode == OP_DWCONV)) &&
                         (cmd_i.desc.engine == ENG_NFU);

    tap_count = 0;
    calc_tap_h_c = '0;
    calc_tap_w_c = '0;
    unique case ({cmd_i.desc.kernel_h, cmd_i.desc.kernel_w})
      6'b001_001: begin
        tap_count = 1;
      end
      6'b011_001,
      6'b101_001: begin
        tap_count = (cmd_i.desc.kernel_h == 3'd3) ? 3 : 5;
        calc_tap_h_c = tap_index_i[2:0];
      end
      6'b001_011,
      6'b011_011,
      6'b101_011: begin
        tap_count = (cmd_i.desc.kernel_h == 3'd1) ? 3 :
                    (cmd_i.desc.kernel_h == 3'd3) ? 9 : 15;
        if (tap_index_i < 3) begin
          calc_tap_h_c = 0;
          calc_tap_w_c = tap_index_i[2:0];
        end else if (tap_index_i < 6) begin
          calc_tap_h_c = 1;
          calc_tap_w_c = tap_index_i - 3;
        end else if (tap_index_i < 9) begin
          calc_tap_h_c = 2;
          calc_tap_w_c = tap_index_i - 6;
        end else if (tap_index_i < 12) begin
          calc_tap_h_c = 3;
          calc_tap_w_c = tap_index_i - 9;
        end else begin
          calc_tap_h_c = 4;
          calc_tap_w_c = tap_index_i - 12;
        end
      end
      6'b001_101,
      6'b011_101,
      6'b101_101: begin
        tap_count = (cmd_i.desc.kernel_h == 3'd1) ? 5 :
                    (cmd_i.desc.kernel_h == 3'd3) ? 15 : 25;
        if (tap_index_i < 5) begin
          calc_tap_h_c = 0;
          calc_tap_w_c = tap_index_i[2:0];
        end else if (tap_index_i < 10) begin
          calc_tap_h_c = 1;
          calc_tap_w_c = tap_index_i - 5;
        end else if (tap_index_i < 15) begin
          calc_tap_h_c = 2;
          calc_tap_w_c = tap_index_i - 10;
        end else if (tap_index_i < 20) begin
          calc_tap_h_c = 3;
          calc_tap_w_c = tap_index_i - 15;
        end else begin
          calc_tap_h_c = 4;
          calc_tap_w_c = tap_index_i - 20;
        end
      end
      default: begin
        tap_count = 0;
      end
    endcase
    kernel_shape_supported_c = (tap_count != 0);

    cin_groups = (int'(cmd_i.desc.cin) + 3) >> 2;
    input_h_value = (int'(output_h_i) << cmd_i.desc.stride_h_2) +
                    (int'(calc_tap_h_c) << cmd_i.desc.dilation_log2) - pad_h;
    input_w_value = (int'(output_w_i) << cmd_i.desc.stride_w_2) +
                    (int'(calc_tap_w_c) << cmd_i.desc.dilation_log2) - pad_w;
    calc_input_h_c = input_h_value;
    calc_input_w_c = input_w_value;
    spatial_padding_c = (input_h_value < 0) ||
                        (input_h_value >= int'(cmd_i.desc.hin)) ||
                        (input_w_value < 0) ||
                        (input_w_value >= int'(cmd_i.desc.width));

    source_is_p_c = (cmd_i.desc.src_sel == BUF_F1_P0) ||
                    (cmd_i.desc.src_sel == BUF_F1_P1);
    position_value = 0;
    source_addr_value = int'(cmd_i.desc.src_base);
    if (!spatial_padding_c) begin
      // P0/P1 store CxW with H fixed to one. ACT buffers use full WHC.
      position_value = source_is_p_c ? input_w_value :
          (mul_shift_add(input_w_value, int'(cmd_i.desc.hin)) +
           input_h_value);
      source_addr_value = int'(cmd_i.desc.src_base) +
                          mul_shift_add(position_value, cin_groups) +
                          int'(channel_group_i);
    end
    source_depth = int'(buffer_depth(cmd_i.desc.src_sel));

    geometry_invalid_c = !opcode_supported_c ||
                         !kernel_shape_supported_c ||
                         !(cmd_i.desc.pad_mode inside {
                             PAD_VALID, PAD_SAME_ZERO,
                             PAD_VALID_H_SAME_W}) ||
                         (cmd_i.desc.cin == 0) ||
                         (cmd_i.desc.cin > 32) ||
                         (cmd_i.desc.cout == 0) ||
                         (cmd_i.desc.cout > 32) ||
                         (cmd_i.desc.hin == 0) ||
                         (cmd_i.desc.hin > 40) ||
                         (cmd_i.desc.hout == 0) ||
                         (cmd_i.desc.hout > 40) ||
                         (cmd_i.desc.width == 0) ||
                         (cmd_i.desc.width > 101) ||
                         (calc_hout != int'(cmd_i.desc.hout)) ||
                         (calc_wout == 0) ||
                         ((cmd_i.desc.opcode == OP_DWCONV) &&
                          (cmd_i.desc.cin != cmd_i.desc.cout)) ||
                         (source_is_p_c &&
                          ((cmd_i.desc.hin != 1) ||
                           (cmd_i.desc.hout != 1)));
    coordinate_invalid_c = (int'(output_h_i) >= calc_hout) ||
                           (int'(output_w_i) >= calc_wout);
    tap_invalid_c = (int'(tap_index_i) >= tap_count);
    group_invalid_c = (int'(channel_group_i) >= cin_groups);
    source_bounds_c = !spatial_padding_c &&
                      ((source_addr_value < 0) ||
                       (source_addr_value >= source_depth));

    calc_lane_valid_c = '0;
    calc_padding_zero_c = '0;
    calc_src_bank_c = '0;
    calc_src_addr_c = '0;
    calc_weight_byte_index_c = '0;
    calc_channel_index_c = '0;
    calc_channel_index_c[0] = {channel_group_i, 2'b00};
    calc_channel_index_c[1] = {channel_group_i, 2'b00} + 1'b1;
    calc_channel_index_c[2] = {channel_group_i, 2'b00} + 2'd2;
    calc_channel_index_c[3] = {channel_group_i, 2'b00} + 2'd3;
    calc_lane_valid_c[0] = (calc_channel_index_c[0] < cmd_i.desc.cin);
    calc_lane_valid_c[1] = (calc_channel_index_c[1] < cmd_i.desc.cin);
    calc_lane_valid_c[2] = (calc_channel_index_c[2] < cmd_i.desc.cin);
    calc_lane_valid_c[3] = (calc_channel_index_c[3] < cmd_i.desc.cin);
    if (cmd_i.desc.opcode == OP_DWCONV) begin
      calc_lane_valid_c[0] = calc_lane_valid_c[0] &&
                             (calc_channel_index_c[0] < cmd_i.desc.cout);
      calc_lane_valid_c[1] = calc_lane_valid_c[1] &&
                             (calc_channel_index_c[1] < cmd_i.desc.cout);
      calc_lane_valid_c[2] = calc_lane_valid_c[2] &&
                             (calc_channel_index_c[2] < cmd_i.desc.cout);
      calc_lane_valid_c[3] = calc_lane_valid_c[3] &&
                             (calc_channel_index_c[3] < cmd_i.desc.cout);
    end
    calc_padding_zero_c = calc_lane_valid_c & {4{spatial_padding_c}};
    calc_src_bank_c[0] = 2'd0;
    calc_src_bank_c[1] = 2'd1;
    calc_src_bank_c[2] = 2'd2;
    calc_src_bank_c[3] = 2'd3;
    if (!spatial_padding_c) begin
      if (calc_lane_valid_c[0]) calc_src_addr_c[0] = source_addr_value[12:0];
      if (calc_lane_valid_c[1]) calc_src_addr_c[1] = source_addr_value[12:0];
      if (calc_lane_valid_c[2]) calc_src_addr_c[2] = source_addr_value[12:0];
      if (calc_lane_valid_c[3]) calc_src_addr_c[3] = source_addr_value[12:0];
    end

    // Both supported layouts use tap-major channel ordering at this stage.
    // Dense CONV treats this value as k inside one output-channel row.
    weight_index_value = mul_shift_add(int'(tap_index_i),
                                       int'(cmd_i.desc.cin)) +
                         (int'(channel_group_i) << 2);
    if (calc_lane_valid_c[0])
      calc_weight_byte_index_c[0] = weight_index_value[12:0];
    if (calc_lane_valid_c[1])
      calc_weight_byte_index_c[1] = weight_index_value + 1;
    if (calc_lane_valid_c[2])
      calc_weight_byte_index_c[2] = weight_index_value + 2;
    if (calc_lane_valid_c[3])
      calc_weight_byte_index_c[3] = weight_index_value + 3;

    calc_tap_last_c = (tap_count != 0) &&
                      (int'(tap_index_i) == (tap_count - 1));

    calc_error_c = geometry_invalid_c || coordinate_invalid_c ||
                   tap_invalid_c || group_invalid_c || source_bounds_c;
    calc_err_c = '0;
    calc_err_c.code = (!geometry_invalid_c && !coordinate_invalid_c &&
                       !tap_invalid_c && !group_invalid_c &&
                       source_bounds_c) ? NPU_ERR_SPAD_BOUNDS : NPU_ERR_NFU;
    calc_err_c.desc_index = cmd_i.desc_index;
    calc_err_c.controller_state = CTRL_RUN;
    calc_err_c.detail = geometry_invalid_c ? DETAIL_GEOMETRY :
                        coordinate_invalid_c ? DETAIL_COORD :
                        tap_invalid_c ? DETAIL_TAP :
                        group_invalid_c ? DETAIL_GROUP : DETAIL_BOUNDS;
    calc_err_c.address = source_bounds_c ?
                         $unsigned(source_addr_value) :
                         {42'd0, channel_group_i, tap_index_i,
                          output_h_i, output_w_i};
  end

  assign entry_ready_c = entry_error_q ? err_ready_i : rsp_ready_i;
  assign req_ready_o = rst_ni && !flush_i &&
                       (!entry_valid_q || entry_ready_c);

  assign rsp_valid_o = rst_ni && !flush_i && entry_valid_q && !entry_error_q;
  assign err_valid_o = rst_ni && !flush_i && entry_valid_q && entry_error_q;

  assign rsp_job_id_o = rsp_job_id_q;
  assign rsp_op_tag_o = rsp_op_tag_q;
  assign rsp_desc_index_o = rsp_desc_index_q;
  assign src_buffer_o = src_buffer_q;
  assign lane_valid_o = lane_valid_q;
  assign padding_zero_o = padding_zero_q;
  assign spad_read_mask_o = lane_valid_q & ~padding_zero_q;
  assign src_bank_o = src_bank_q;
  assign src_addr_o = src_addr_q;
  assign weight_byte_index_o = weight_byte_index_q;
  assign tap_h_o = tap_h_q;
  assign tap_w_o = tap_w_q;
  assign input_h_o = input_h_q;
  assign input_w_o = input_w_q;
  assign tap_last_o = tap_last_q;
  assign err_o = err_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      entry_valid_q          <= 1'b0;
      entry_error_q          <= 1'b0;
      rsp_job_id_q           <= '0;
      rsp_op_tag_q           <= '0;
      rsp_desc_index_q       <= '0;
      src_buffer_q           <= BUF_ACT_SRC;
      lane_valid_q           <= '0;
      padding_zero_q         <= '0;
      src_bank_q             <= '0;
      src_addr_q             <= '0;
      weight_byte_index_q    <= '0;
      tap_h_q                <= '0;
      tap_w_q                <= '0;
      input_h_q              <= '0;
      input_w_q              <= '0;
      tap_last_q             <= 1'b0;
      err_q                  <= '0;
    end else if (flush_i) begin
      entry_valid_q          <= 1'b0;
      entry_error_q          <= 1'b0;
      rsp_job_id_q           <= '0;
      rsp_op_tag_q           <= '0;
      rsp_desc_index_q       <= '0;
      src_buffer_q           <= BUF_ACT_SRC;
      lane_valid_q           <= '0;
      padding_zero_q         <= '0;
      src_bank_q             <= '0;
      src_addr_q             <= '0;
      weight_byte_index_q    <= '0;
      tap_h_q                <= '0;
      tap_w_q                <= '0;
      input_h_q              <= '0;
      input_w_q              <= '0;
      tap_last_q             <= 1'b0;
      err_q                  <= '0;
    end else if (req_ready_o) begin
      if (req_valid_i) begin
        entry_valid_q          <= 1'b1;
        entry_error_q          <= calc_error_c;
        rsp_job_id_q           <= cmd_i.job_id;
        rsp_op_tag_q           <= cmd_i.op_tag;
        rsp_desc_index_q       <= cmd_i.desc_index;
        src_buffer_q           <= cmd_i.desc.src_sel;
        lane_valid_q           <= calc_lane_valid_c;
        padding_zero_q         <= calc_padding_zero_c;
        src_bank_q             <= calc_src_bank_c;
        src_addr_q             <= calc_src_addr_c;
        weight_byte_index_q    <= calc_weight_byte_index_c;
        tap_h_q                <= calc_tap_h_c;
        tap_w_q                <= calc_tap_w_c;
        input_h_q              <= calc_input_h_c;
        input_w_q              <= calc_input_w_c;
        tap_last_q             <= calc_tap_last_c;
        err_q                  <= calc_err_c;
      end else begin
        entry_valid_q <= 1'b0;
        entry_error_q <= 1'b0;
      end
    end
  end

endmodule
