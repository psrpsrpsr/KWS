`timescale 1ns/1ps

// Single-command ABI2 COPY engine.
//
// Descriptor validation is performed before this block.  A command therefore
// carries COPY-compatible H/C geometry and bank-local footprints.  This engine
// still guards zero-sized commands, address-width overflow, SPAD bounds errors
// and response-lane corruption before allowing any following side effect.
// One C4 word is read, captured, and atomically written before the next word is
// issued; this intentionally simple ordering is the first A8 vertical slice.
module abi2_copy_engine (
  input  logic                                   clk_i,
  input  logic                                   rst_ni,
  input  logic                                   flush_i,

  input  logic                                   cmd_valid_i,
  output logic                                   cmd_ready_o,
  input  logic                                   cmd_src_role_is_b_i,
  input  kws_npu_abi2_pkg::abi2_buffer_e         cmd_src_sel_i,
  input  kws_npu_abi2_pkg::abi2_buffer_e         cmd_dst_sel_i,
  input  logic [12:0]                            cmd_src_base_i,
  input  logic [12:0]                            cmd_dst_base_i,
  input  logic [6:0]                             cmd_width_i,
  input  logic [5:0]                             cmd_height_i,
  input  logic [5:0]                             cmd_channels_i,

  output logic                                   done_valid_o,
  input  logic                                   done_ready_i,
  output logic                                   done_error_o,
  output logic                                   done_bounds_error_o,

  output logic                                   spad_src_role_is_b_o,

  output logic                                   spad_rd_req_valid_o,
  input  logic                                   spad_rd_req_ready_i,
  output kws_npu_abi2_pkg::abi2_buffer_e         spad_rd_buffer_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0]
                                                   spad_rd_lane_valid_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][12:0]
                                                   spad_rd_addr_o,

  input  logic                                   spad_rd_rsp_valid_i,
  output logic                                   spad_rd_rsp_ready_o,
  input  logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0]
                                                   spad_rd_rsp_lane_valid_i,
  input  logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][7:0]
                                                   spad_rd_rsp_data_i,
  input  logic                                   spad_rd_rsp_bounds_error_i,

  output logic                                   spad_wr_valid_o,
  input  logic                                   spad_wr_ready_i,
  output kws_npu_abi2_pkg::abi2_buffer_e         spad_wr_buffer_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0]
                                                   spad_wr_lane_valid_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][12:0]
                                                   spad_wr_addr_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][7:0]
                                                   spad_wr_data_o,
  input  logic                                   spad_wr_commit_i,
  input  logic                                   spad_wr_bounds_error_i
);

  import kws_npu_abi2_pkg::*;

  typedef enum logic [2:0] {
    ST_IDLE,
    ST_READ_REQ,
    ST_READ_RSP,
    ST_WRITE_REQ,
    ST_WRITE_WAIT,
    ST_DONE
  } state_e;

  state_e       state_q;
  abi2_buffer_e src_sel_q;
  abi2_buffer_e dst_sel_q;
  logic         src_role_is_b_q;
  logic         reverse_q;
  logic [12:0]  src_base_q;
  logic [12:0]  dst_base_q;
  logic [5:0]   channels_q;
  logic [12:0]  position_q;
  logic [12:0]  position_count_q;
  logic [3:0]   group_q;
  logic [3:0]   group_count_q;
  logic [SPAD_BANK_COUNT-1:0][7:0] read_data_q;
  logic         error_q;
  logic         bounds_error_q;

  logic [SPAD_BANK_COUNT-1:0] lane_valid_c;
  logic [31:0]                 cmd_position_count_c;
  logic [31:0]                 cmd_group_count_c;
  logic [31:0]                 cmd_total_entry_count_c;
  logic [32:0]                 cmd_src_end_c;
  logic [32:0]                 cmd_dst_end_c;
  logic                        cmd_ranges_overlap_c;
  logic                        cmd_reverse_c;
  int unsigned                 src_entry_c;
  int unsigned                 dst_entry_c;
  logic                        src_entry_overflow_c;
  logic                        dst_entry_overflow_c;
  logic                        final_item_c;

  always_comb begin
    // Keep the complete command footprint wider than any encoded address.
    // The largest raw command is far below 2^32 entries, and the extra end
    // bit ensures that adding a 13-bit base cannot wrap the overlap test.
    cmd_position_count_c = int'(cmd_width_i) * int'(cmd_height_i);
    cmd_group_count_c =
        (int'(cmd_channels_i) + (SPAD_BANK_COUNT - 1)) /
        SPAD_BANK_COUNT;
    cmd_total_entry_count_c = cmd_position_count_c * cmd_group_count_c;
    cmd_src_end_c = {1'b0, cmd_total_entry_count_c} + cmd_src_base_i;
    cmd_dst_end_c = {1'b0, cmd_total_entry_count_c} + cmd_dst_base_i;
    cmd_ranges_overlap_c =
        (cmd_src_base_i < cmd_dst_end_c) &&
        (cmd_dst_base_i < cmd_src_end_c);
    cmd_reverse_c = (cmd_src_sel_i == cmd_dst_sel_i) &&
                    (cmd_dst_base_i > cmd_src_base_i) &&
                    cmd_ranges_overlap_c;

    lane_valid_c = '0;
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      lane_valid_c[lane] =
          ((int'(group_q) * SPAD_BANK_COUNT) + lane) < int'(channels_q);
    end

    src_entry_c = int'(src_base_q) +
                  int'(position_q) * int'(group_count_q) + int'(group_q);
    dst_entry_c = int'(dst_base_q) +
                  int'(position_q) * int'(group_count_q) + int'(group_q);
    src_entry_overflow_c =
        (src_entry_c >> $bits(spad_rd_addr_o[0])) != 0;
    dst_entry_overflow_c =
        (dst_entry_c >> $bits(spad_wr_addr_o[0])) != 0;
    final_item_c = reverse_q ?
                   ((group_q == '0) && (position_q == '0)) :
                   ((group_q == (group_count_q - 1'b1)) &&
                    (position_q == (position_count_q - 1'b1)));

    cmd_ready_o = rst_ni && !flush_i && (state_q == ST_IDLE);
    done_valid_o = rst_ni && !flush_i && (state_q == ST_DONE);
    done_error_o = error_q;
    done_bounds_error_o = bounds_error_q;
    spad_src_role_is_b_o = (rst_ni && !flush_i) ?
                           src_role_is_b_q : 1'b0;

    spad_rd_req_valid_o = rst_ni && !flush_i &&
                          (state_q == ST_READ_REQ) &&
                          !src_entry_overflow_c;
    spad_rd_buffer_o = src_sel_q;
    spad_rd_lane_valid_o = lane_valid_c;
    spad_rd_addr_o = '0;
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      spad_rd_addr_o[lane] = src_entry_c[12:0];
    end

    spad_rd_rsp_ready_o = rst_ni && !flush_i &&
                          (state_q == ST_READ_RSP);

    spad_wr_valid_o = rst_ni && !flush_i &&
                      (state_q == ST_WRITE_REQ) &&
                      !dst_entry_overflow_c;
    spad_wr_buffer_o = dst_sel_q;
    spad_wr_lane_valid_o = lane_valid_c;
    spad_wr_addr_o = '0;
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      spad_wr_addr_o[lane] = dst_entry_c[12:0];
    end
    spad_wr_data_o = read_data_q;
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q          <= ST_IDLE;
      src_sel_q        <= ABI2_BUFFER_ACT_SRC;
      dst_sel_q        <= ABI2_BUFFER_ACT_DST;
      src_role_is_b_q  <= 1'b0;
      reverse_q        <= 1'b0;
      src_base_q       <= '0;
      dst_base_q       <= '0;
      channels_q       <= '0;
      position_q       <= '0;
      position_count_q <= '0;
      group_q          <= '0;
      group_count_q    <= '0;
      read_data_q      <= '0;
      error_q          <= 1'b0;
      bounds_error_q   <= 1'b0;
    end else if (flush_i) begin
      state_q          <= ST_IDLE;
      src_sel_q        <= ABI2_BUFFER_ACT_SRC;
      dst_sel_q        <= ABI2_BUFFER_ACT_DST;
      src_role_is_b_q  <= 1'b0;
      reverse_q        <= 1'b0;
      src_base_q       <= '0;
      dst_base_q       <= '0;
      channels_q       <= '0;
      position_q       <= '0;
      position_count_q <= '0;
      group_q          <= '0;
      group_count_q    <= '0;
      read_data_q      <= '0;
      error_q          <= 1'b0;
      bounds_error_q   <= 1'b0;
    end else begin
      unique case (state_q)
        ST_IDLE: begin
          if (cmd_valid_i && cmd_ready_o) begin
            src_sel_q        <= cmd_src_sel_i;
            dst_sel_q        <= cmd_dst_sel_i;
            src_role_is_b_q  <= cmd_src_role_is_b_i;
            reverse_q        <= cmd_reverse_c;
            src_base_q       <= cmd_src_base_i;
            dst_base_q       <= cmd_dst_base_i;
            channels_q       <= cmd_channels_i;
            position_count_q <=
                cmd_position_count_c[$bits(position_count_q)-1:0];
            group_count_q <=
                cmd_group_count_c[$bits(group_count_q)-1:0];
            if (cmd_reverse_c) begin
              position_q <=
                  cmd_position_count_c[$bits(position_q)-1:0] - 1'b1;
              group_q <= cmd_group_count_c[$bits(group_q)-1:0] - 1'b1;
            end else begin
              position_q <= '0;
              group_q    <= '0;
            end
            read_data_q      <= '0;
            error_q          <= 1'b0;
            bounds_error_q   <= 1'b0;
            if ((cmd_width_i < DESC_WIDTH_MIN) ||
                (cmd_width_i > DESC_WIDTH_MAX) ||
                (cmd_height_i < DESC_HIN_MIN) ||
                (cmd_height_i > DESC_HIN_MAX) ||
                (cmd_channels_i < DESC_CIN_MIN) ||
                (cmd_channels_i > DESC_CIN_MAX)) begin
              error_q <= 1'b1;
              state_q <= ST_DONE;
            end else begin
              state_q <= ST_READ_REQ;
            end
          end
        end

        ST_READ_REQ: begin
          if (src_entry_overflow_c) begin
            error_q        <= 1'b1;
            bounds_error_q <= 1'b1;
            state_q        <= ST_DONE;
          end else if (spad_rd_req_valid_o && spad_rd_req_ready_i) begin
            state_q <= ST_READ_RSP;
          end
        end

        ST_READ_RSP: begin
          if (spad_rd_rsp_valid_i && spad_rd_rsp_ready_o) begin
            if (spad_rd_rsp_bounds_error_i) begin
              error_q        <= 1'b1;
              bounds_error_q <= 1'b1;
              state_q        <= ST_DONE;
            end else if (spad_rd_rsp_lane_valid_i != lane_valid_c) begin
              error_q        <= 1'b1;
              bounds_error_q <= 1'b0;
              state_q        <= ST_DONE;
            end else begin
              read_data_q <= spad_rd_rsp_data_i;
              state_q     <= ST_WRITE_REQ;
            end
          end
        end

        ST_WRITE_REQ: begin
          if (dst_entry_overflow_c) begin
            error_q        <= 1'b1;
            bounds_error_q <= 1'b1;
            state_q        <= ST_DONE;
          end else if (spad_wr_valid_o && spad_wr_ready_i) begin
            state_q <= ST_WRITE_WAIT;
          end
        end

        ST_WRITE_WAIT: begin
          if (spad_wr_bounds_error_i) begin
            error_q        <= 1'b1;
            bounds_error_q <= 1'b1;
            state_q        <= ST_DONE;
          end else if (spad_wr_commit_i) begin
            if (final_item_c) begin
              state_q <= ST_DONE;
            end else if (reverse_q) begin
              if (group_q == '0) begin
                group_q    <= group_count_q - 1'b1;
                position_q <= position_q - 1'b1;
              end else begin
                group_q <= group_q - 1'b1;
              end
              state_q <= ST_READ_REQ;
            end else if (group_q == (group_count_q - 1'b1)) begin
              group_q    <= '0;
              position_q <= position_q + 1'b1;
              state_q    <= ST_READ_REQ;
            end else begin
              group_q <= group_q + 1'b1;
              state_q <= ST_READ_REQ;
            end
          end
        end

        ST_DONE: begin
          if (done_valid_o && done_ready_i) begin
            state_q        <= ST_IDLE;
            error_q        <= 1'b0;
            bounds_error_q <= 1'b0;
          end
        end

        default: begin
          state_q        <= ST_IDLE;
          error_q        <= 1'b1;
          bounds_error_q <= 1'b0;
        end
      endcase
    end
  end

endmodule
