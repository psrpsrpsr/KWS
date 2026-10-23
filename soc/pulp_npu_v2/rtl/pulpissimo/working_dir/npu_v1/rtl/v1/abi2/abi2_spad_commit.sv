`timescale 1ns/1ps

// One-entry transactional adapter from shared post-op packets to the packed
// A8 SPAD write port.  The upstream packet is buffered before the write; a
// packet-completion event is not released until the SPAD explicitly reports
// atomic commit or bounds failure on the following response phase.
module abi2_spad_commit (
  input  logic                                      clk_i,
  input  logic                                      rst_ni,
  input  logic                                      flush_i,
  input  kws_npu_abi2_pkg::abi2_buffer_e            destination_buffer_i,

  input  logic                                      packet_valid_i,
  output logic                                      packet_ready_o,
  input  abi2_runtime_pkg::abi2_a8_commit_packet_t  packet_i,

  output logic                                      spad_wr_valid_o,
  input  logic                                      spad_wr_ready_i,
  output kws_npu_abi2_pkg::abi2_buffer_e            spad_wr_buffer_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0]
                                                     spad_wr_lane_valid_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][12:0]
                                                     spad_wr_addr_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][7:0]
                                                     spad_wr_data_o,
  input  logic                                      spad_wr_commit_i,
  input  logic                                      spad_wr_bounds_error_i,

  output logic                                      done_valid_o,
  input  logic                                      done_ready_i,
  output logic                                      done_error_o,
  output logic                                      done_last_o,
  output abi2_runtime_pkg::abi2_job_id_t            done_job_id_o,
  output abi2_runtime_pkg::abi2_desc_index_t        done_op_tag_o,
  output abi2_runtime_pkg::abi2_desc_index_t        done_descriptor_index_o,
  output logic [2:0]                                done_lane_count_o,
  output logic                                      busy_o
);
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  typedef enum logic [1:0] {
    ST_IDLE,
    ST_WRITE,
    ST_WAIT,
    ST_DONE
  } state_e;

  state_e state_q;
  abi2_a8_commit_packet_t packet_q;
  abi2_buffer_e destination_q;
  logic done_error_q;
  logic [2:0] lane_count_c;

  always_comb begin
    lane_count_c = '0;
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1)
      lane_count_c = lane_count_c + packet_q.lane_valid[lane];
  end

  assign packet_ready_o = rst_ni && !flush_i && (state_q == ST_IDLE);
  assign spad_wr_valid_o = rst_ni && !flush_i && (state_q == ST_WRITE);
  assign spad_wr_buffer_o = destination_q;
  assign spad_wr_lane_valid_o = packet_q.lane_valid;
  assign spad_wr_addr_o = packet_q.dst_addr;
  assign spad_wr_data_o = packet_q.lane_data;
  assign done_valid_o = rst_ni && !flush_i && (state_q == ST_DONE);
  assign done_error_o = done_error_q;
  assign done_last_o = packet_q.last_elem;
  assign done_job_id_o = packet_q.job_id;
  assign done_op_tag_o = packet_q.op_tag;
  assign done_descriptor_index_o = packet_q.descriptor_index;
  assign done_lane_count_o = lane_count_c;
  assign busy_o = state_q != ST_IDLE;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q       <= ST_IDLE;
      packet_q      <= '0;
      destination_q <= ABI2_BUFFER_ACT_DST;
      done_error_q  <= 1'b0;
    end else if (flush_i) begin
      state_q      <= ST_IDLE;
      packet_q     <= '0;
      done_error_q <= 1'b0;
    end else begin
      unique case (state_q)
        ST_IDLE: begin
          if (packet_valid_i && packet_ready_o) begin
            packet_q      <= packet_i;
            destination_q <= destination_buffer_i;
            done_error_q  <= !(|packet_i.lane_valid);
            state_q       <= (|packet_i.lane_valid) ? ST_WRITE : ST_DONE;
          end
        end
        ST_WRITE: begin
          if (spad_wr_valid_o && spad_wr_ready_i)
            state_q <= ST_WAIT;
        end
        ST_WAIT: begin
          if (spad_wr_bounds_error_i) begin
            done_error_q <= 1'b1;
            state_q      <= ST_DONE;
          end else if (spad_wr_commit_i) begin
            done_error_q <= 1'b0;
            state_q      <= ST_DONE;
          end
        end
        ST_DONE: begin
          if (done_valid_o && done_ready_i)
            state_q <= ST_IDLE;
        end
        default: begin
          done_error_q <= 1'b1;
          state_q      <= ST_DONE;
        end
      endcase
    end
  end
endmodule
