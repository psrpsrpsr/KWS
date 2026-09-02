`timescale 1ns/1ps

// Output-group address generator for the NFU front end.
//
// This primitive emits architectural WHC commit groups (c changes fastest,
// four channels per group).  For dense CONV/PW, src_* describes the first
// input-channel group at the first kernel tap.  For DW, src_* describes the
// current output-channel group at the first kernel tap.  tap_origin/kernel/
// dilation are the frozen hand-off to the future tap/window staging block;
// this module intentionally does not enumerate all 3/5/25 taps.
module nfu_agu (
  input  logic                          clk_i,
  input  logic                          rst_ni,
  input  logic                          flush_i,

  input  logic                          cmd_valid_i,
  output logic                          cmd_ready_o,
  input  kws_npu_pkg::op_cmd_t          cmd_i,

  output logic                          meta_valid_o,
  input  logic                          meta_ready_i,
  output logic [15:0]                   meta_job_id_o,
  output logic [6:0]                    meta_op_tag_o,
  output logic [6:0]                    meta_desc_index_o,
  output logic [6:0]                    meta_w_o,
  output logic [5:0]                    meta_h_o,
  output logic [5:0]                    meta_c_base_o,
  output logic [3:0]                    lane_valid_o,
  output logic                          group_start_o,
  output logic                          group_last_o,

  // Buffer codes remain architectural/logical.  activation_spad is the sole
  // A/B role decoder, which prevents a role=1 command from being swapped
  // twice as metadata crosses the NFU/SPAD boundary.
  output logic [3:0][1:0]               src_buffer_o,
  output logic [3:0][1:0]               src_bank_o,
  output logic [3:0][12:0]              src_addr_o,
  output logic [3:0]                    src_in_bounds_o,
  output logic [3:0][1:0]               dst_buffer_o,
  output logic [3:0][1:0]               dst_bank_o,
  output logic [3:0][12:0]              dst_addr_o,
  output logic [3:0][1:0]               aux_buffer_o,
  output logic [3:0][1:0]               aux_bank_o,
  output logic [3:0][12:0]              aux_addr_o,

  // Signed coordinate of kernel tap (0,0), before padding suppression.
  output logic signed [9:0]              tap_origin_h_o,
  output logic signed [9:0]              tap_origin_w_o,
  output logic [2:0]                     tap_kernel_h_o,
  output logic [2:0]                     tap_kernel_w_o,
  output logic [1:0]                     tap_dilation_log2_o,

  output logic                          err_valid_o,
  input  logic                          err_ready_i,
  output kws_npu_pkg::npu_error_event_t err_o
);

  import kws_npu_pkg::*;

  localparam logic [7:0] DETAIL_UNSUPPORTED = 8'h01;
  localparam logic [7:0] DETAIL_SRC_BOUNDS  = 8'h02;
  localparam logic [7:0] DETAIL_DST_BOUNDS  = 8'h03;
  localparam logic [7:0] DETAIL_AUX_BOUNDS  = 8'h04;

  op_cmd_t cmd_q;
  logic    running_q;

  logic [6:0] w_q;
  logic [5:0] h_q;
  logic [3:0] channel_group_q;
  logic [3:0] cin_groups_q;
  logic [3:0] cout_groups_q;

  logic [13:0] dst_group_addr_q;
  logic [13:0] vector_src_addr_q;
  logic [13:0] vector_src_row_base_q;
  logic [13:0] aux_group_addr_q;
  logic [13:0] aux_row_base_q;

  logic signed [31:0] spatial_src_addr_q;
  logic signed [15:0] spatial_h_step_q;
  logic signed [15:0] spatial_w_step_q;
  logic signed [9:0]  origin_h_q;
  logic signed [9:0]  origin_w_q;
  logic signed [9:0]  origin_h_reset_q;
  logic signed [9:0]  origin_stride_h_q;
  logic signed [9:0]  origin_stride_w_q;

  logic [3:0] cmd_cin_groups_c;
  logic [3:0] cmd_cout_groups_c;
  logic signed [9:0] cmd_pad_h_c;
  logic signed [9:0] cmd_pad_w_c;
  logic signed [9:0] cmd_origin_h_c;
  logic signed [9:0] cmd_origin_w_c;
  logic signed [15:0] cmd_h_step_c;
  logic signed [15:0] cmd_w_step_c;
  logic signed [31:0] cmd_spatial_addr_c;

  logic supported_opcode_c;
  logic command_invalid_c;
  logic source_bounds_c;
  logic destination_bounds_c;
  logic auxiliary_bounds_c;
  logic runtime_error_c;
  logic spatial_source_c;
  logic dense_source_c;
  logic vector_source_c;
  logic source_is_p_c;
  logic destination_is_p_c;
  logic spatial_in_bounds_c;
  logic [7:0] runtime_detail_c;
  npu_error_e runtime_code_c;
  logic [63:0] runtime_address_c;
  logic signed [31:0] source_fault_addr_c;

  integer lane;
  integer c_index;
  integer source_c_index;
  integer signed source_addr_value;
  integer unsigned expected_count;

  always_comb begin
    cmd_cin_groups_c  = (cmd_i.desc.cin + 3) >> 2;
    cmd_cout_groups_c = (cmd_i.desc.cout + 3) >> 2;
    cmd_pad_h_c = (cmd_i.desc.pad_mode == PAD_SAME_ZERO) ?
                  $signed({1'b0, (1 << cmd_i.desc.dilation_log2)}) *
                  $signed({1'b0, (cmd_i.desc.kernel_h - 1'b1)}) / 2 : 0;
    cmd_pad_w_c = ((cmd_i.desc.pad_mode == PAD_SAME_ZERO) ||
                   (cmd_i.desc.pad_mode == PAD_VALID_H_SAME_W)) ?
                  $signed({1'b0, (1 << cmd_i.desc.dilation_log2)}) *
                  $signed({1'b0, (cmd_i.desc.kernel_w - 1'b1)}) / 2 : 0;
    cmd_origin_h_c = -cmd_pad_h_c;
    cmd_origin_w_c = -cmd_pad_w_c;
    cmd_h_step_c = (cmd_i.desc.stride_h_2 ? 2 : 1) *
                   $signed({1'b0, cmd_cin_groups_c});
    cmd_w_step_c = (((cmd_i.desc.stride_w_2 ? 2 : 1) *
                     $signed({1'b0, cmd_i.desc.hin})) -
                    ((cmd_i.desc.hout - 1'b1) *
                     (cmd_i.desc.stride_h_2 ? 2 : 1))) *
                   $signed({1'b0, cmd_cin_groups_c});
    cmd_spatial_addr_c = $signed({1'b0, cmd_i.desc.src_base}) +
                         (((cmd_origin_w_c * $signed({1'b0, cmd_i.desc.hin})) +
                           cmd_origin_h_c) *
                          $signed({1'b0, cmd_cin_groups_c}));
  end

  always_comb begin
    supported_opcode_c = (cmd_q.desc.opcode == OP_CONV2D) ||
                         (cmd_q.desc.opcode == OP_PWCONV) ||
                         (cmd_q.desc.opcode == OP_DWCONV) ||
                         (cmd_q.desc.opcode == OP_COPY) ||
                         (cmd_q.desc.opcode == OP_RESADD);
    spatial_source_c = (cmd_q.desc.opcode == OP_CONV2D) ||
                       (cmd_q.desc.opcode == OP_PWCONV) ||
                       (cmd_q.desc.opcode == OP_DWCONV);
    dense_source_c = (cmd_q.desc.opcode == OP_CONV2D) ||
                     (cmd_q.desc.opcode == OP_PWCONV);
    vector_source_c = (cmd_q.desc.opcode == OP_COPY) ||
                      (cmd_q.desc.opcode == OP_RESADD);
    source_is_p_c = (cmd_q.desc.src_sel == BUF_F1_P0) ||
                    (cmd_q.desc.src_sel == BUF_F1_P1);
    destination_is_p_c = (cmd_q.desc.dst_sel == BUF_F1_P0) ||
                         (cmd_q.desc.dst_sel == BUF_F1_P1);

    expected_count = int'(cmd_q.desc.width) * int'(cmd_q.desc.hout) *
                     int'(cmd_q.desc.cout);
    command_invalid_c = !supported_opcode_c ||
                         !(cmd_q.desc.pad_mode inside {
                             PAD_VALID, PAD_SAME_ZERO,
                             PAD_VALID_H_SAME_W}) ||
                         ((cmd_q.desc.pad_mode == PAD_VALID_H_SAME_W) &&
                          ((cmd_q.desc.engine != ENG_NFU) ||
                           ((cmd_q.desc.opcode != OP_CONV2D) &&
                            (cmd_q.desc.opcode != OP_DWCONV)))) ||
                         (cmd_q.desc.cin == 0) ||
                        (cmd_q.desc.cin > 32) ||
                        (cmd_q.desc.cout == 0) ||
                        (cmd_q.desc.cout > 32) ||
                        (cmd_q.desc.hin == 0) ||
                        (cmd_q.desc.hin > 40) ||
                        (cmd_q.desc.hout == 0) ||
                        (cmd_q.desc.hout > 40) ||
                        (cmd_q.desc.width == 0) ||
                        (cmd_q.desc.width > 101) ||
                        (cin_groups_q == 0) || (cout_groups_q == 0) ||
                        (expected_count > 17'h1ffff) ||
                        (cmd_q.expected_output_count != expected_count[16:0]) ||
                        // P0/P1 are legal spatial sources only for their
                        // architectural H=1 tensor.  Engine-specific checks
                        // additionally constrain the output height.
                        (spatial_source_c && source_is_p_c &&
                         (cmd_q.desc.hin != 1)) ||
                        (vector_source_c && source_is_p_c &&
                         (cmd_q.desc.hin != 1)) ||
                        (destination_is_p_c && (cmd_q.desc.hout != 1));

    spatial_in_bounds_c = (origin_h_q >= 0) &&
                          (origin_h_q < $signed({1'b0, cmd_q.desc.hin})) &&
                          (origin_w_q >= 0) &&
                          (origin_w_q < $signed({1'b0, cmd_q.desc.width}));

    meta_job_id_o       = cmd_q.job_id;
    meta_op_tag_o       = cmd_q.op_tag;
    meta_desc_index_o   = cmd_q.desc_index;
    meta_w_o            = w_q;
    meta_h_o            = h_q;
    meta_c_base_o       = {channel_group_q, 2'b00};
    group_start_o       = (w_q == 0) && (h_q == 0) &&
                          (channel_group_q == 0);
    group_last_o        = (w_q == (cmd_q.desc.width - 1'b1)) &&
                          (h_q == (cmd_q.desc.hout - 1'b1)) &&
                          (channel_group_q == (cout_groups_q - 1'b1));
    tap_origin_h_o      = origin_h_q;
    tap_origin_w_o      = origin_w_q;
    tap_kernel_h_o      = cmd_q.desc.kernel_h;
    tap_kernel_w_o      = cmd_q.desc.kernel_w;
    tap_dilation_log2_o = cmd_q.desc.dilation_log2;

    lane_valid_o          = '0;
    src_buffer_o          = '0;
    src_bank_o            = '0;
    src_addr_o            = '0;
    src_in_bounds_o       = '0;
    dst_buffer_o          = '0;
    dst_bank_o            = '0;
    dst_addr_o            = '0;
    aux_buffer_o          = '0;
    aux_bank_o            = '0;
    aux_addr_o            = '0;
    source_bounds_c       = 1'b0;
    destination_bounds_c  = 1'b0;
    auxiliary_bounds_c    = 1'b0;
    source_fault_addr_c   = '0;

    for (lane = 0; lane < 4; lane = lane + 1) begin
      c_index = (int'(channel_group_q) << 2) + lane;
      lane_valid_o[lane] = (c_index < int'(cmd_q.desc.cout));

      src_buffer_o[lane] = cmd_q.desc.src_sel;
      dst_buffer_o[lane] = cmd_q.desc.dst_sel;
      aux_buffer_o[lane] = cmd_q.desc.aux_sel;
      dst_bank_o[lane] = c_index[1:0];
      aux_bank_o[lane] = c_index[1:0];
      dst_addr_o[lane] = dst_group_addr_q[12:0];
      aux_addr_o[lane] = aux_group_addr_q[12:0];

      if (dense_source_c) begin
        source_c_index = lane;
        source_addr_value = spatial_src_addr_q;
        src_in_bounds_o[lane] = spatial_in_bounds_c &&
                                (source_c_index < int'(cmd_q.desc.cin));
      end else if (cmd_q.desc.opcode == OP_DWCONV) begin
        source_c_index = c_index;
        source_addr_value = spatial_src_addr_q + int'(channel_group_q);
        src_in_bounds_o[lane] = spatial_in_bounds_c && lane_valid_o[lane] &&
                                (source_c_index < int'(cmd_q.desc.cin));
      end else begin
        source_c_index = c_index;
        source_addr_value = vector_src_addr_q;
        src_in_bounds_o[lane] = lane_valid_o[lane] &&
                                (source_c_index < int'(cmd_q.desc.cin));
      end
      src_bank_o[lane] = source_c_index[1:0];
      if (source_addr_value >= 0) begin
        src_addr_o[lane] = source_addr_value[12:0];
      end

      if (lane_valid_o[lane] &&
          (int'(dst_group_addr_q) >= int'(buffer_depth(cmd_q.desc.dst_sel)))) begin
        destination_bounds_c = 1'b1;
      end
      if (src_in_bounds_o[lane] &&
          ((source_addr_value < 0) ||
           (source_addr_value >= int'(buffer_depth(cmd_q.desc.src_sel))))) begin
        if (!source_bounds_c) begin
          source_fault_addr_c = source_addr_value;
        end
        source_bounds_c = 1'b1;
      end
      if ((cmd_q.desc.opcode == OP_RESADD) && lane_valid_o[lane] &&
          (int'(aux_group_addr_q) >= int'(buffer_depth(cmd_q.desc.aux_sel)))) begin
        auxiliary_bounds_c = 1'b1;
      end
    end

    runtime_error_c   = command_invalid_c || source_bounds_c ||
                        destination_bounds_c || auxiliary_bounds_c;
    runtime_code_c    = command_invalid_c ? NPU_ERR_NFU : NPU_ERR_SPAD_BOUNDS;
    runtime_detail_c  = command_invalid_c ? DETAIL_UNSUPPORTED :
                        source_bounds_c ? DETAIL_SRC_BOUNDS :
                        destination_bounds_c ? DETAIL_DST_BOUNDS :
                        DETAIL_AUX_BOUNDS;
    runtime_address_c = source_bounds_c ? $unsigned(source_fault_addr_c) :
                        destination_bounds_c ? {50'd0, dst_group_addr_q} :
                        auxiliary_bounds_c ? {50'd0, aux_group_addr_q} : 64'd0;

    meta_valid_o = rst_ni && !flush_i && running_q && !runtime_error_c;
    err_valid_o  = rst_ni && !flush_i && running_q && runtime_error_c;
    err_o                  = '0;
    err_o.code             = runtime_code_c;
    err_o.desc_index       = cmd_q.desc_index;
    err_o.controller_state = CTRL_RUN;
    err_o.detail           = runtime_detail_c;
    err_o.address          = runtime_address_c;
  end

  assign cmd_ready_o = rst_ni && !flush_i && !running_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      cmd_q                   <= '0;
      running_q               <= 1'b0;
      w_q                     <= '0;
      h_q                     <= '0;
      channel_group_q         <= '0;
      cin_groups_q            <= '0;
      cout_groups_q           <= '0;
      dst_group_addr_q        <= '0;
      vector_src_addr_q       <= '0;
      vector_src_row_base_q   <= '0;
      aux_group_addr_q        <= '0;
      aux_row_base_q          <= '0;
      spatial_src_addr_q      <= '0;
      spatial_h_step_q        <= '0;
      spatial_w_step_q        <= '0;
      origin_h_q              <= '0;
      origin_w_q              <= '0;
      origin_h_reset_q        <= '0;
      origin_stride_h_q       <= '0;
      origin_stride_w_q       <= '0;
    end else if (flush_i) begin
      cmd_q                   <= '0;
      running_q               <= 1'b0;
      w_q                     <= '0;
      h_q                     <= '0;
      channel_group_q         <= '0;
      cin_groups_q            <= '0;
      cout_groups_q           <= '0;
      dst_group_addr_q        <= '0;
      vector_src_addr_q       <= '0;
      vector_src_row_base_q   <= '0;
      aux_group_addr_q        <= '0;
      aux_row_base_q          <= '0;
      spatial_src_addr_q      <= '0;
      spatial_h_step_q        <= '0;
      spatial_w_step_q        <= '0;
      origin_h_q              <= '0;
      origin_w_q              <= '0;
      origin_h_reset_q        <= '0;
      origin_stride_h_q       <= '0;
      origin_stride_w_q       <= '0;
    end else begin
      if (cmd_valid_i && cmd_ready_o) begin
        cmd_q                 <= cmd_i;
        running_q             <= 1'b1;
        w_q                   <= '0;
        h_q                   <= '0;
        channel_group_q       <= '0;
        cin_groups_q          <= cmd_cin_groups_c;
        cout_groups_q         <= cmd_cout_groups_c;
        dst_group_addr_q      <= {1'b0, cmd_i.desc.dst_base};
        vector_src_addr_q     <= {1'b0, cmd_i.desc.src_base};
        vector_src_row_base_q <= {1'b0, cmd_i.desc.src_base};
        aux_group_addr_q      <= {1'b0, cmd_i.desc.src_base};
        aux_row_base_q        <= {1'b0, cmd_i.desc.src_base};
        spatial_src_addr_q    <= cmd_spatial_addr_c;
        spatial_h_step_q      <= cmd_h_step_c;
        spatial_w_step_q      <= cmd_w_step_c;
        origin_h_q            <= cmd_origin_h_c;
        origin_w_q            <= cmd_origin_w_c;
        origin_h_reset_q      <= cmd_origin_h_c;
        origin_stride_h_q     <= cmd_i.desc.stride_h_2 ? 10'sd2 : 10'sd1;
        origin_stride_w_q     <= cmd_i.desc.stride_w_2 ? 10'sd2 : 10'sd1;
      end else if (err_valid_o && err_ready_i) begin
        running_q <= 1'b0;
      end else if (meta_valid_o && meta_ready_i) begin
        if (group_last_o) begin
          running_q <= 1'b0;
        end else begin
          dst_group_addr_q <= dst_group_addr_q + 1'b1;

          if (channel_group_q != (cout_groups_q - 1'b1)) begin
            channel_group_q <= channel_group_q + 1'b1;
            if (vector_source_c) begin
              vector_src_addr_q <= vector_src_addr_q + 1'b1;
            end
            aux_group_addr_q <= aux_group_addr_q + 1'b1;
          end else begin
            channel_group_q <= '0;

            if (h_q != (cmd_q.desc.hout - 1'b1)) begin
              h_q <= h_q + 1'b1;
              if (spatial_source_c) begin
                origin_h_q         <= origin_h_q + origin_stride_h_q;
                spatial_src_addr_q <= spatial_src_addr_q + spatial_h_step_q;
              end
              if (vector_source_c) begin
                if (source_is_p_c) begin
                  vector_src_addr_q <= vector_src_row_base_q;
                end else begin
                  vector_src_addr_q <= vector_src_addr_q + 1'b1;
                end
              end
              aux_group_addr_q <= aux_row_base_q;
            end else begin
              h_q <= '0;
              w_q <= w_q + 1'b1;
              if (spatial_source_c) begin
                origin_h_q         <= origin_h_reset_q;
                origin_w_q         <= origin_w_q + origin_stride_w_q;
                spatial_src_addr_q <= spatial_src_addr_q + spatial_w_step_q;
              end
              if (vector_source_c) begin
                if (source_is_p_c) begin
                  vector_src_row_base_q <= vector_src_row_base_q + cin_groups_q;
                  vector_src_addr_q <= vector_src_row_base_q + cin_groups_q;
                end else begin
                  vector_src_addr_q <= vector_src_addr_q + 1'b1;
                end
              end
              aux_row_base_q   <= aux_row_base_q + cout_groups_q;
              aux_group_addr_q <= aux_row_base_q + cout_groups_q;
            end
          end
        end
      end
    end
  end

endmodule
