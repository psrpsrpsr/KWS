`timescale 1ns/1ps

// Spatial activation gather for dense CONV2D on Macro-CIM.
//
// A line request names up to sixty-four consecutive elements of the flattened
// reduction dimension
//
//   k = (tap_h * kernel_w + tap_w) * Cin + ic.
//
// SAME_ZERO elements outside the image are returned as zero without a physical
// SPAD request. Real elements are conservatively fetched one at a time, which
// makes bank collisions and all ready/valid behaviour deterministic. The WHC
// bank-local mapping is
//
//   bank = ic % 4
//   row  = src_base + (w * Hin + h) * ceil(Cin/4) + floor(ic/4).
//
// The initial flattened-k seek takes at most 24 cycles and uses subtraction
// and counters rather than a variable divider. Every request and response is
// stable under backpressure. flush_i cancels an in-flight transaction.
module cim_spatial_line_fetch (
  input  logic                              clk_i,
  input  logic                              rst_ni,
  input  logic                              flush_i,

  input  logic                              line_req_valid_i,
  output logic                              line_req_ready_o,
  input  kws_npu_pkg::op_cmd_t              line_cmd_i,
  input  logic [6:0]                        line_output_w_i,
  input  logic [5:0]                        line_output_h_i,
  input  logic [10:0]                       line_k_base_i,
  input  logic [6:0]                        line_valid_count_i,

  output logic                              line_rsp_valid_o,
  input  logic                              line_rsp_ready_i,
  output logic [kws_npu_pkg::CIM_N-1:0][23:0] line_rsp_data_o,
  output logic [kws_npu_pkg::CIM_N-1:0]       line_rsp_padding_zero_o,
  output logic                              line_rsp_error_o,
  output kws_npu_pkg::npu_error_event_t     line_rsp_error_event_o,

  output logic                              spad_rd_req_valid_o,
  input  logic                              spad_rd_req_ready_i,
  output kws_npu_pkg::npu_buffer_e          spad_rd_buffer_o,
  output logic [3:0]                        spad_rd_lane_valid_o,
  output logic [3:0][12:0]                  spad_rd_addr_o,
  input  logic                              spad_rd_rsp_valid_i,
  output logic                              spad_rd_rsp_ready_o,
  input  logic [3:0]                        spad_rd_rsp_lane_valid_i,
  input  logic [3:0][23:0]                  spad_rd_rsp_data_i,
  input  logic                              spad_rd_rsp_bounds_error_i,

  output logic                              busy_o
);
  import kws_npu_pkg::*;

  localparam logic [7:0] DETAIL_BAD_COMMAND   = 8'h40;
  localparam logic [7:0] DETAIL_K_RANGE       = 8'h41;
  localparam logic [7:0] DETAIL_SPAD_BOUNDS   = 8'h42;
  localparam logic [7:0] DETAIL_SPAD_RESPONSE = 8'h43;

  typedef enum logic [2:0] {
    ST_IDLE,
    ST_SEEK,
    ST_SELECT,
    ST_SPAD_REQ,
    ST_SPAD_RSP,
    ST_OUT
  } state_e;

  state_e state_q;
  op_cmd_t cmd_q;
  logic [6:0] output_w_q;
  logic [5:0] output_h_q;
  logic [6:0] valid_count_q;
  logic [5:0] element_q;
  logic [12:0] seek_remaining_q;
  logic [5:0] current_ic_q;
  logic [2:0] current_tap_h_q;
  logic [2:0] current_tap_w_q;
  logic [1:0] physical_bank_q;
  logic [12:0] physical_row_q;
  logic [CIM_N-1:0][23:0] data_q;
  logic [CIM_N-1:0] padding_zero_q;
  logic error_q;
  npu_error_event_t error_event_q;
  integer output_bank;

  function automatic integer unsigned mul_shift_add14 (
    input integer unsigned multiplicand,
    input integer unsigned multiplier
  );
    integer unsigned result;
    integer bit_number;
    begin
      result = 0;
      for (bit_number = 0; bit_number < 14; bit_number = bit_number + 1) begin
        if ((multiplier >> bit_number) & 1) begin
          result = result + (multiplicand << bit_number);
        end
      end
      return result;
    end
  endfunction

  always_comb begin
    line_req_ready_o = rst_ni && !flush_i && (state_q == ST_IDLE);
    line_rsp_valid_o = rst_ni && !flush_i && (state_q == ST_OUT);
    line_rsp_data_o = data_q;
    line_rsp_padding_zero_o = padding_zero_q;
    line_rsp_error_o = error_q;
    line_rsp_error_event_o = error_event_q;

    spad_rd_req_valid_o = rst_ni && !flush_i &&
                          (state_q == ST_SPAD_REQ);
    spad_rd_buffer_o = cmd_q.desc.src_sel;
    spad_rd_lane_valid_o = '0;
    spad_rd_addr_o = '0;
    if (state_q == ST_SPAD_REQ) begin
      spad_rd_lane_valid_o[physical_bank_q] = 1'b1;
      spad_rd_addr_o[physical_bank_q] = physical_row_q;
    end
    spad_rd_rsp_ready_o = rst_ni && !flush_i &&
                          (state_q == ST_SPAD_RSP);
    busy_o = rst_ni && !flush_i && (state_q != ST_IDLE);
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin : state_registers
    integer effective_h;
    integer effective_w;
    integer pad_h;
    integer pad_w;
    integer calc_hout;
    integer calc_wout;
    integer k_total;
    integer cin_groups;
    integer src_depth;
    integer src_end;
    integer input_h;
    integer input_w;
    integer position;
    integer source_row;
    logic kernel_ok;
    logic k_bad;
    logic bounds_bad;
    logic request_bad;
    logic spatial_outside;
    logic current_last;

    if (!rst_ni) begin
      state_q            <= ST_IDLE;
      cmd_q              <= '0;
      output_w_q         <= '0;
      output_h_q         <= '0;
      valid_count_q      <= '0;
      element_q          <= '0;
      seek_remaining_q   <= '0;
      current_ic_q       <= '0;
      current_tap_h_q    <= '0;
      current_tap_w_q    <= '0;
      physical_bank_q    <= '0;
      physical_row_q     <= '0;
      data_q             <= '0;
      padding_zero_q     <= '0;
      error_q            <= 1'b0;
      error_event_q      <= '0;
    end else if (flush_i) begin
      state_q            <= ST_IDLE;
      cmd_q              <= '0;
      output_w_q         <= '0;
      output_h_q         <= '0;
      valid_count_q      <= '0;
      element_q          <= '0;
      seek_remaining_q   <= '0;
      current_ic_q       <= '0;
      current_tap_h_q    <= '0;
      current_tap_w_q    <= '0;
      physical_bank_q    <= '0;
      physical_row_q     <= '0;
      data_q             <= '0;
      padding_zero_q     <= '0;
      error_q            <= 1'b0;
      error_event_q      <= '0;
    end else begin
      unique case (state_q)
        ST_IDLE: begin
          if (line_req_valid_i && line_req_ready_o) begin
            effective_h = ((int'(line_cmd_i.desc.kernel_h) - 1) <<
                           line_cmd_i.desc.dilation_log2) + 1;
            effective_w = ((int'(line_cmd_i.desc.kernel_w) - 1) <<
                           line_cmd_i.desc.dilation_log2) + 1;
            pad_h = (line_cmd_i.desc.pad_mode == PAD_SAME_ZERO) ?
                    ((effective_h - 1) >> 1) : 0;
            pad_w = (line_cmd_i.desc.pad_mode == PAD_SAME_ZERO) ?
                    ((effective_w - 1) >> 1) : 0;
            calc_hout = int'(line_cmd_i.desc.hin) + (pad_h << 1) -
                        effective_h;
            calc_hout = (calc_hout >= 0) ?
                ((calc_hout >> line_cmd_i.desc.stride_h_2) + 1) : 0;
            calc_wout = int'(line_cmd_i.desc.width) + (pad_w << 1) -
                        effective_w;
            calc_wout = (calc_wout >= 0) ?
                ((calc_wout >> line_cmd_i.desc.stride_w_2) + 1) : 0;
            k_total = int'(line_cmd_i.desc.kernel_h) *
                      int'(line_cmd_i.desc.kernel_w) *
                      int'(line_cmd_i.desc.cin);
            cin_groups = (int'(line_cmd_i.desc.cin) + 3) >> 2;
            src_depth = int'(buffer_depth(line_cmd_i.desc.src_sel));
            src_end = int'(line_cmd_i.desc.src_base) +
                mul_shift_add14(
                    mul_shift_add14(int'(line_cmd_i.desc.width),
                                    int'(line_cmd_i.desc.hin)),
                    cin_groups);
            kernel_ok =
                (line_cmd_i.desc.kernel_h inside {3'd1, 3'd3, 3'd5}) &&
                (line_cmd_i.desc.kernel_w inside {3'd1, 3'd3, 3'd5});
            k_bad = (line_valid_count_i == 0) ||
                    (line_valid_count_i > CIM_N) ||
                    (line_k_base_i[5:0] != 0) ||
                    ((int'(line_k_base_i) + int'(line_valid_count_i)) >
                     k_total);
            bounds_bad = (src_depth != 0) && (src_end > src_depth);
            request_bad =
                (line_cmd_i.desc.opcode != OP_CONV2D) ||
                (line_cmd_i.desc.engine != ENG_CIM) || !kernel_ok ||
                !(line_cmd_i.desc.pad_mode inside {PAD_VALID, PAD_SAME_ZERO}) ||
                (line_cmd_i.desc.cin == 0) ||
                (line_cmd_i.desc.cout == 0) ||
                (line_cmd_i.desc.hin == 0) ||
                (line_cmd_i.desc.hin > 40) ||
                (line_cmd_i.desc.hout == 0) ||
                (line_cmd_i.desc.hout > 40) ||
                (line_cmd_i.desc.width == 0) ||
                (line_cmd_i.desc.width > 101) ||
                (calc_hout != int'(line_cmd_i.desc.hout)) ||
                (calc_wout == 0) ||
                (int'(line_output_h_i) >= calc_hout) ||
                (int'(line_output_w_i) >= calc_wout) ||
                (src_depth == 0) || k_bad || bounds_bad;

            cmd_q             <= line_cmd_i;
            output_w_q        <= line_output_w_i;
            output_h_q        <= line_output_h_i;
            valid_count_q     <= line_valid_count_i;
            element_q         <= '0;
            seek_remaining_q  <= line_k_base_i;
            current_ic_q      <= '0;
            current_tap_h_q   <= '0;
            current_tap_w_q   <= '0;
            physical_bank_q   <= '0;
            physical_row_q    <= '0;
            data_q            <= '0;
            padding_zero_q    <= '0;
            error_q           <= request_bad;
            error_event_q     <= '0;
            if (request_bad) begin
              error_event_q.code <= bounds_bad ? NPU_ERR_SPAD_BOUNDS :
                                                  NPU_ERR_CIM;
              error_event_q.desc_index <= line_cmd_i.desc_index;
              error_event_q.controller_state <= CTRL_RUN;
              error_event_q.detail <= k_bad ? DETAIL_K_RANGE :
                                            bounds_bad ? DETAIL_SPAD_BOUNDS :
                                                         DETAIL_BAD_COMMAND;
              error_event_q.address <= bounds_bad ? $unsigned(src_end) :
                  {30'd0, line_k_base_i, line_valid_count_i,
                   line_output_h_i, line_output_w_i};
              state_q <= ST_OUT;
            end else begin
              state_q <= ST_SEEK;
            end
          end
        end

        ST_SEEK: begin
          if (seek_remaining_q >= {7'd0, cmd_q.desc.cin}) begin
            seek_remaining_q <= seek_remaining_q -
                                {7'd0, cmd_q.desc.cin};
            if ((current_tap_w_q + 1'b1) >= cmd_q.desc.kernel_w) begin
              current_tap_w_q <= '0;
              current_tap_h_q <= current_tap_h_q + 1'b1;
            end else begin
              current_tap_w_q <= current_tap_w_q + 1'b1;
            end
          end else begin
            current_ic_q <= seek_remaining_q[5:0];
            state_q      <= ST_SELECT;
          end
        end

        ST_SELECT: begin
          effective_h = ((int'(cmd_q.desc.kernel_h) - 1) <<
                         cmd_q.desc.dilation_log2) + 1;
          effective_w = ((int'(cmd_q.desc.kernel_w) - 1) <<
                         cmd_q.desc.dilation_log2) + 1;
          pad_h = (cmd_q.desc.pad_mode == PAD_SAME_ZERO) ?
                  ((effective_h - 1) >> 1) : 0;
          pad_w = (cmd_q.desc.pad_mode == PAD_SAME_ZERO) ?
                  ((effective_w - 1) >> 1) : 0;
          input_h = (int'(output_h_q) << cmd_q.desc.stride_h_2) +
                    (int'(current_tap_h_q) <<
                     cmd_q.desc.dilation_log2) - pad_h;
          input_w = (int'(output_w_q) << cmd_q.desc.stride_w_2) +
                    (int'(current_tap_w_q) <<
                     cmd_q.desc.dilation_log2) - pad_w;
          spatial_outside = (input_h < 0) ||
                            (input_h >= int'(cmd_q.desc.hin)) ||
                            (input_w < 0) ||
                            (input_w >= int'(cmd_q.desc.width));
          current_last = ({1'b0, element_q} + 1'b1) >= valid_count_q;

          if (spatial_outside && (cmd_q.desc.pad_mode != PAD_SAME_ZERO)) begin
            error_q                        <= 1'b1;
            error_event_q.code             <= NPU_ERR_CIM;
            error_event_q.desc_index       <= cmd_q.desc_index;
            error_event_q.controller_state <= CTRL_RUN;
            error_event_q.detail           <= DETAIL_BAD_COMMAND;
            error_event_q.address          <= {32'd0, input_h[15:0],
                                                input_w[15:0]};
            state_q                        <= ST_OUT;
          end else if (spatial_outside) begin
            data_q[element_q]         <= '0;
            padding_zero_q[element_q] <= 1'b1;
            if (current_last) begin
              state_q <= ST_OUT;
            end else begin
              element_q <= element_q + 1'b1;
              if ((current_ic_q + 1'b1) < cmd_q.desc.cin) begin
                current_ic_q <= current_ic_q + 1'b1;
              end else begin
                current_ic_q <= '0;
                if ((current_tap_w_q + 1'b1) >=
                    cmd_q.desc.kernel_w) begin
                  current_tap_w_q <= '0;
                  current_tap_h_q <= current_tap_h_q + 1'b1;
                end else begin
                  current_tap_w_q <= current_tap_w_q + 1'b1;
                end
              end
            end
          end else begin
            cin_groups = (int'(cmd_q.desc.cin) + 3) >> 2;
            position = mul_shift_add14(input_w, int'(cmd_q.desc.hin)) +
                       input_h;
            source_row = int'(cmd_q.desc.src_base) +
                         mul_shift_add14(position, cin_groups) +
                         (int'(current_ic_q) >> 2);
            src_depth = int'(buffer_depth(cmd_q.desc.src_sel));
            if ((source_row < 0) || (source_row >= src_depth)) begin
              error_q                        <= 1'b1;
              error_event_q.code             <= NPU_ERR_SPAD_BOUNDS;
              error_event_q.desc_index       <= cmd_q.desc_index;
              error_event_q.controller_state <= CTRL_RUN;
              error_event_q.detail           <= DETAIL_SPAD_BOUNDS;
              error_event_q.address          <= $unsigned(source_row);
              state_q                        <= ST_OUT;
            end else begin
              physical_bank_q <= current_ic_q[1:0];
              physical_row_q  <= source_row[12:0];
              state_q         <= ST_SPAD_REQ;
            end
          end
        end

        ST_SPAD_REQ: begin
          if (spad_rd_req_valid_o && spad_rd_req_ready_i) begin
            state_q <= ST_SPAD_RSP;
          end
        end

        ST_SPAD_RSP: begin
          if (spad_rd_rsp_valid_i && spad_rd_rsp_ready_o) begin
            if (spad_rd_rsp_bounds_error_i ||
                (spad_rd_rsp_lane_valid_i !=
                 (4'b0001 << physical_bank_q))) begin
              error_q                        <= 1'b1;
              error_event_q.code             <=
                  spad_rd_rsp_bounds_error_i ? NPU_ERR_SPAD_BOUNDS :
                                               NPU_ERR_CIM;
              error_event_q.desc_index       <= cmd_q.desc_index;
              error_event_q.controller_state <= CTRL_RUN;
              error_event_q.detail           <= DETAIL_SPAD_RESPONSE;
              error_event_q.address          <= physical_row_q;
              state_q                        <= ST_OUT;
            end else begin
              for (output_bank = 0; output_bank < 4;
                   output_bank = output_bank + 1) begin
                if (physical_bank_q == output_bank[1:0]) begin
                  data_q[element_q] <= spad_rd_rsp_data_i[output_bank];
                end
              end
              current_last = ({1'b0, element_q} + 1'b1) >= valid_count_q;
              if (current_last) begin
                state_q <= ST_OUT;
              end else begin
                element_q <= element_q + 1'b1;
                if ((current_ic_q + 1'b1) < cmd_q.desc.cin) begin
                  current_ic_q <= current_ic_q + 1'b1;
                end else begin
                  current_ic_q <= '0;
                  if ((current_tap_w_q + 1'b1) >=
                      cmd_q.desc.kernel_w) begin
                    current_tap_w_q <= '0;
                    current_tap_h_q <= current_tap_h_q + 1'b1;
                  end else begin
                    current_tap_w_q <= current_tap_w_q + 1'b1;
                  end
                end
                state_q <= ST_SELECT;
              end
            end
          end
        end

        ST_OUT: begin
          if (line_rsp_valid_o && line_rsp_ready_i) begin
            state_q <= ST_IDLE;
          end
        end

        default: begin
          error_q                        <= 1'b1;
          error_event_q.code             <= NPU_ERR_INTERNAL;
          error_event_q.desc_index       <= cmd_q.desc_index;
          error_event_q.controller_state <= CTRL_RUN;
          error_event_q.detail           <= DETAIL_BAD_COMMAND;
          error_event_q.address          <= '0;
          state_q                        <= ST_OUT;
        end
      endcase
    end
  end

endmodule
