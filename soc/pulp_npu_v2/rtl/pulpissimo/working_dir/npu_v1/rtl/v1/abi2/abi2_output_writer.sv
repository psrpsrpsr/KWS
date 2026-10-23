`timescale 1ns/1ps

// Packed-A8 classifier output reader and fixed 16-byte DMA stream formatter.
// Twelve logits occupy three C4 SPAD entries.  The external ABI is two full
// 64-bit beats: logits[0:7], then logits[8:11] plus four zero pad bytes.
module abi2_output_writer (
  input  logic                                      clk_i,
  input  logic                                      rst_ni,
  input  logic                                      flush_i,

  input  logic                                      cmd_valid_i,
  output logic                                      cmd_ready_o,
  input  abi2_runtime_pkg::abi2_job_id_t            cmd_job_id_i,
  input  abi2_runtime_pkg::abi2_desc_index_t        cmd_op_tag_i,
  input  abi2_runtime_pkg::abi2_desc_index_t        cmd_descriptor_index_i,
  input  logic                                      cmd_src_role_is_b_i,
  input  kws_npu_abi2_pkg::abi2_buffer_e            cmd_source_sel_i,
  input  abi2_runtime_pkg::abi2_spad_addr_t         cmd_base_i,

  output logic                                      spad_src_role_is_b_o,
  output logic                                      spad_rd_req_valid_o,
  input  logic                                      spad_rd_req_ready_i,
  output kws_npu_abi2_pkg::abi2_buffer_e            spad_rd_buffer_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0]
                                                     spad_rd_lane_valid_o,
  output abi2_runtime_pkg::abi2_spad_addr_t
             [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0] spad_rd_addr_o,
  input  logic                                      spad_rd_rsp_valid_i,
  output logic                                      spad_rd_rsp_ready_o,
  input  logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0]
                                                     spad_rd_rsp_lane_valid_i,
  input  logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][7:0]
                                                     spad_rd_rsp_data_i,
  input  logic                                      spad_rd_rsp_bounds_error_i,

  output logic                                      stream_valid_o,
  input  logic                                      stream_ready_i,
  output logic [63:0]                               stream_data_o,
  output logic [7:0]                                stream_keep_o,
  output logic                                      stream_last_o,

  output logic                                      done_valid_o,
  input  logic                                      done_ready_i,
  output abi2_runtime_pkg::abi2_engine_completion_t done_o
);
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  localparam int unsigned OUTPUT_GROUPS =
      (OUTPUT_ELEMENTS + SPAD_BANK_COUNT - 1) / SPAD_BANK_COUNT;
  localparam int unsigned OUTPUT_GROUP_WIDTH =
      (OUTPUT_GROUPS <= 1) ? 1 : $clog2(OUTPUT_GROUPS);
  localparam int unsigned STREAM_BYTES = $bits(stream_keep_o);
  localparam logic [ABI2_ERROR_DETAIL_WIDTH-1:0] DETAIL_BAD_PROFILE = 8'h11;
  localparam logic [ABI2_ERROR_DETAIL_WIDTH-1:0] DETAIL_SPAD_BOUNDS = 8'h12;
  localparam logic [ABI2_ERROR_DETAIL_WIDTH-1:0] DETAIL_SPAD_PROTOCOL = 8'h13;
  localparam logic [ABI2_ERROR_DETAIL_WIDTH-1:0] DETAIL_INTERNAL = 8'h14;

  typedef enum logic [2:0] {
    ST_IDLE,
    ST_READ_REQ,
    ST_READ_RSP,
    ST_SEND_FIRST,
    ST_SEND_SECOND,
    ST_DONE
  } state_e;

  state_e                    state_q;
  abi2_job_id_t              job_id_q;
  abi2_desc_index_t          op_tag_q;
  abi2_desc_index_t          descriptor_index_q;
  logic                      src_role_is_b_q;
  abi2_buffer_e              source_sel_q;
  abi2_spad_addr_t           base_q;
  logic [OUTPUT_GROUP_WIDTH-1:0] group_q;
  act8_t                     logits_q [0:OUTPUT_ELEMENTS-1];
  abi2_runtime_error_class_e error_class_q;
  logic [ABI2_ERROR_DETAIL_WIDTH-1:0] error_detail_q;
  abi2_output_count_t        produced_count_q;
  logic [31:0]               cmd_end_c;
  logic                      cmd_bounds_valid_c;
  logic [ABI2_SPAD_ADDR_WIDTH:0] read_addr_c;
  logic                      read_addr_valid_c;

  always_comb begin
    cmd_end_c = int'(cmd_base_i) + OUTPUT_GROUPS;
    if ((cmd_source_sel_i == ABI2_BUFFER_ACT_SRC) ||
        (cmd_source_sel_i == ABI2_BUFFER_ACT_DST))
      cmd_bounds_valid_c = cmd_end_c <= ACTIVATION_ENTRIES_PER_BANK;
    else
      cmd_bounds_valid_c = cmd_end_c <= F1_ENTRIES_PER_BANK;

    read_addr_c = {1'b0, base_q} + group_q;
    read_addr_valid_c =
        (read_addr_c >> ABI2_SPAD_ADDR_WIDTH) == 0;
    if ((source_sel_q == ABI2_BUFFER_ACT_SRC) ||
        (source_sel_q == ABI2_BUFFER_ACT_DST))
      read_addr_valid_c = read_addr_valid_c &&
                          (read_addr_c < ACTIVATION_ENTRIES_PER_BANK);
    else
      read_addr_valid_c = read_addr_valid_c &&
                          (read_addr_c < F1_ENTRIES_PER_BANK);

    cmd_ready_o = rst_ni && !flush_i && (state_q == ST_IDLE);
    spad_src_role_is_b_o = src_role_is_b_q;
    spad_rd_req_valid_o = rst_ni && !flush_i &&
                          (state_q == ST_READ_REQ) && read_addr_valid_c;
    spad_rd_buffer_o = source_sel_q;
    spad_rd_lane_valid_o = {SPAD_BANK_COUNT{1'b1}};
    for (int unsigned lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1)
      spad_rd_addr_o[lane] = read_addr_c[ABI2_SPAD_ADDR_WIDTH-1:0];
    spad_rd_rsp_ready_o = rst_ni && !flush_i && (state_q == ST_READ_RSP);

    stream_valid_o = rst_ni && !flush_i &&
                     ((state_q == ST_SEND_FIRST) ||
                      (state_q == ST_SEND_SECOND));
    stream_data_o = '0;
    if (state_q == ST_SEND_FIRST) begin
      for (int unsigned byte_index = 0; byte_index < STREAM_BYTES;
           byte_index = byte_index + 1)
        stream_data_o[byte_index*8 +: 8] = logits_q[byte_index];
    end else if (state_q == ST_SEND_SECOND) begin
      for (int unsigned byte_index = 0;
           byte_index < (OUTPUT_ELEMENTS - STREAM_BYTES);
           byte_index = byte_index + 1)
        stream_data_o[byte_index*8 +: 8] =
            logits_q[STREAM_BYTES + byte_index];
    end
    stream_keep_o = {STREAM_BYTES{1'b1}};
    stream_last_o = state_q == ST_SEND_SECOND;

    done_valid_o = rst_ni && !flush_i && (state_q == ST_DONE);
    done_o = '0;
    done_o.job_id = job_id_q;
    done_o.op_tag = op_tag_q;
    done_o.descriptor_index = descriptor_index_q;
    done_o.error_class = error_class_q;
    done_o.error_detail = error_detail_q;
    done_o.produced_count = produced_count_q;
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q            <= ST_IDLE;
      job_id_q           <= '0;
      op_tag_q           <= '0;
      descriptor_index_q <= '0;
      src_role_is_b_q    <= 1'b0;
      source_sel_q       <= ABI2_BUFFER_ACT_SRC;
      base_q             <= '0;
      group_q            <= '0;
      error_class_q      <= ABI2_RUNTIME_ERROR_NONE;
      error_detail_q     <= '0;
      produced_count_q   <= '0;
      for (int unsigned index = 0; index < OUTPUT_ELEMENTS; index = index + 1)
        logits_q[index] <= '0;
    end else if (flush_i) begin
      state_q          <= ST_IDLE;
      group_q          <= '0;
      error_class_q    <= ABI2_RUNTIME_ERROR_NONE;
      error_detail_q   <= '0;
      produced_count_q <= '0;
      for (int unsigned index = 0; index < OUTPUT_ELEMENTS; index = index + 1)
        logits_q[index] <= '0;
    end else begin
      unique case (state_q)
        ST_IDLE: begin
          if (cmd_valid_i && cmd_ready_o) begin
            job_id_q           <= cmd_job_id_i;
            op_tag_q           <= cmd_op_tag_i;
            descriptor_index_q <= cmd_descriptor_index_i;
            src_role_is_b_q    <= cmd_src_role_is_b_i;
            source_sel_q       <= cmd_source_sel_i;
            base_q             <= cmd_base_i;
            group_q            <= '0;
            error_class_q      <= ABI2_RUNTIME_ERROR_NONE;
            error_detail_q     <= '0;
            produced_count_q   <= '0;
            if ((OUTPUT_ELEMENTS != 12) || (OUTPUT_GROUPS != 3)) begin
              error_class_q  <= ABI2_RUNTIME_ERROR_BAD_JOB;
              error_detail_q <= DETAIL_BAD_PROFILE;
              state_q        <= ST_DONE;
            end else if (!cmd_bounds_valid_c) begin
              error_class_q  <= ABI2_RUNTIME_ERROR_SPAD_BOUNDS;
              error_detail_q <= DETAIL_SPAD_BOUNDS;
              state_q        <= ST_DONE;
            end else begin
              state_q <= ST_READ_REQ;
            end
          end
        end

        ST_READ_REQ: begin
          if (!read_addr_valid_c) begin
            error_class_q  <= ABI2_RUNTIME_ERROR_SPAD_BOUNDS;
            error_detail_q <= DETAIL_SPAD_BOUNDS;
            state_q        <= ST_DONE;
          end else if (spad_rd_req_valid_o && spad_rd_req_ready_i) begin
            state_q <= ST_READ_RSP;
          end
        end

        ST_READ_RSP: begin
          if (spad_rd_rsp_valid_i && spad_rd_rsp_ready_o) begin
            if (spad_rd_rsp_bounds_error_i) begin
              error_class_q  <= ABI2_RUNTIME_ERROR_SPAD_BOUNDS;
              error_detail_q <= DETAIL_SPAD_BOUNDS;
              state_q        <= ST_DONE;
            end else if (spad_rd_rsp_lane_valid_i !=
                         {SPAD_BANK_COUNT{1'b1}}) begin
              error_class_q  <= ABI2_RUNTIME_ERROR_PROTOCOL;
              error_detail_q <= DETAIL_SPAD_PROTOCOL;
              state_q        <= ST_DONE;
            end else begin
              for (int unsigned lane = 0; lane < SPAD_BANK_COUNT;
                   lane = lane + 1)
                logits_q[(int'(group_q) * SPAD_BANK_COUNT) + lane] <=
                    spad_rd_rsp_data_i[lane];
              if (group_q == (OUTPUT_GROUPS - 1)) begin
                state_q <= ST_SEND_FIRST;
              end else begin
                group_q <= group_q + 1'b1;
                state_q <= ST_READ_REQ;
              end
            end
          end
        end

        ST_SEND_FIRST: begin
          if (stream_valid_o && stream_ready_i)
            state_q <= ST_SEND_SECOND;
        end

        ST_SEND_SECOND: begin
          if (stream_valid_o && stream_ready_i) begin
            produced_count_q <= abi2_output_count_t'(OUTPUT_ELEMENTS);
            state_q          <= ST_DONE;
          end
        end

        ST_DONE: begin
          if (done_valid_o && done_ready_i) begin
            error_class_q    <= ABI2_RUNTIME_ERROR_NONE;
            error_detail_q   <= '0;
            produced_count_q <= '0;
            state_q          <= ST_IDLE;
          end
        end

        default: begin
          error_class_q  <= ABI2_RUNTIME_ERROR_INTERNAL;
          error_detail_q <= DETAIL_INTERNAL;
          state_q        <= ST_DONE;
        end
      endcase
    end
  end

endmodule
