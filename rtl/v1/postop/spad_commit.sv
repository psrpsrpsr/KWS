`timescale 1ns/1ps

module spad_commit (
  input  logic                              clk_i,
  input  logic                              rst_ni,
  input  logic                              flush_i,

  input  logic                              op_cfg_valid_i,
  output logic                              op_cfg_ready_o,
  input  kws_npu_pkg::op_cmd_t              op_cfg_i,

  input  logic                              post_valid_i,
  output logic                              post_ready_o,
  input  kws_npu_pkg::post_result_t         post_result_i,

  // Atomic four-bank write request to activation_spad.
  output logic                              spad_wr_valid_o,
  input  logic                              spad_wr_ready_i,
  output kws_npu_pkg::npu_buffer_e          spad_wr_buffer_o,
  output logic [3:0]                        spad_wr_lane_valid_o,
  output logic [3:0][12:0]                  spad_wr_addr_o,
  output logic [3:0][23:0]                  spad_wr_data_o,
  // Registered one-cycle outcomes returned by activation_spad.
  input  logic                              spad_wr_commit_i,
  input  logic                              spad_bounds_error_i,

  output logic                              commit_rsp_valid_o,
  input  logic                              commit_rsp_ready_i,
  output kws_npu_pkg::commit_rsp_t          commit_rsp_o,
  output logic                              busy_o
);
  import kws_npu_pkg::*;

  logic        cfg_active_q;
  logic [15:0] cfg_job_id_q;
  logic [6:0]  cfg_op_tag_q;
  logic [6:0]  cfg_desc_index_q;
  npu_buffer_e cfg_dst_buffer_q;
  logic [31:0] expected_count_q;
  logic [31:0] committed_count_q;

  logic        write_pending_q;
  logic [2:0]  pending_increment_q;
  logic        pending_last_q;

  logic        commit_rsp_valid_q;
  commit_rsp_t commit_rsp_q;

  logic [31:0] candidate_count;
  logic        packet_error;

  always_comb begin : p_packet_check
    candidate_count = committed_count_q +
                      {{29{1'b0}}, popcount4(post_result_i.lane_valid)};
    packet_error = 1'b0;
    if (post_valid_i && cfg_active_q) begin
      if ((post_result_i.job_id != cfg_job_id_q) ||
          (post_result_i.op_tag != cfg_op_tag_q) ||
          (post_result_i.desc_index != cfg_desc_index_q)) begin
        packet_error = 1'b1;
      end
      if (post_result_i.lane_valid == 4'b0000) begin
        packet_error = 1'b1;
      end
      if (candidate_count > expected_count_q) begin
        packet_error = 1'b1;
      end
      // The packet that reaches the exact expected count must be last, and a
      // last packet is legal only if it reaches that count exactly.
      if (post_result_i.last_elem) begin
        if (candidate_count != expected_count_q) begin
          packet_error = 1'b1;
        end
      end else if (candidate_count >= expected_count_q) begin
        packet_error = 1'b1;
      end
    end
  end

  assign op_cfg_ready_o = rst_ni && !flush_i && !cfg_active_q &&
                          !write_pending_q && !commit_rsp_valid_q;

  // A protocol/count error is consumed without touching SPAD.  A valid packet
  // handshakes only when the single atomic SPAD vector write can handshake.
  assign post_ready_o = rst_ni && !flush_i && cfg_active_q &&
                        !write_pending_q && !commit_rsp_valid_q &&
                        (packet_error || spad_wr_ready_i);

  assign spad_wr_valid_o      = rst_ni && !flush_i && cfg_active_q &&
                                post_valid_i && !write_pending_q &&
                                !commit_rsp_valid_q && !packet_error;
  assign spad_wr_buffer_o     = cfg_dst_buffer_q;
  assign spad_wr_lane_valid_o = post_result_i.lane_valid;
  assign spad_wr_addr_o       = post_result_i.dst_addr;
  assign spad_wr_data_o       = post_result_i.lane_data;

  assign commit_rsp_valid_o = commit_rsp_valid_q;
  assign commit_rsp_o       = commit_rsp_q;
  assign busy_o             = cfg_active_q || write_pending_q ||
                              commit_rsp_valid_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin : p_commit
    logic [31:0] committed_after_write;
    if (!rst_ni) begin
      cfg_active_q       <= 1'b0;
      cfg_job_id_q       <= '0;
      cfg_op_tag_q       <= '0;
      cfg_desc_index_q   <= '0;
      cfg_dst_buffer_q   <= BUF_ACT_DST;
      expected_count_q   <= '0;
      committed_count_q  <= '0;
      write_pending_q    <= 1'b0;
      pending_increment_q <= '0;
      pending_last_q     <= 1'b0;
      commit_rsp_valid_q <= 1'b0;
      commit_rsp_q       <= '0;
    end else if (flush_i) begin
      cfg_active_q       <= 1'b0;
      write_pending_q    <= 1'b0;
      commit_rsp_valid_q <= 1'b0;
      committed_count_q  <= '0;
    end else begin
      if (commit_rsp_valid_q && commit_rsp_ready_i) begin
        commit_rsp_valid_q <= 1'b0;
      end

      if (op_cfg_valid_i && op_cfg_ready_o) begin
        cfg_active_q       <= 1'b1;
        cfg_job_id_q       <= op_cfg_i.job_id;
        cfg_op_tag_q       <= op_cfg_i.op_tag;
        cfg_desc_index_q   <= op_cfg_i.desc_index;
        cfg_dst_buffer_q   <= op_cfg_i.desc.dst_sel;
        expected_count_q   <= {{15{1'b0}},
                               op_cfg_i.expected_output_count};
        committed_count_q  <= '0;
      end

      if (post_valid_i && post_ready_o) begin
        if (packet_error) begin
          // Count/last/tag failures have no SPAD side effect.
          commit_rsp_q.job_id          <= cfg_job_id_q;
          commit_rsp_q.op_tag          <= cfg_op_tag_q;
          commit_rsp_q.desc_index      <= cfg_desc_index_q;
          commit_rsp_q.status          <= NPU_ERR_POSTOP;
          commit_rsp_q.committed_count <= committed_count_q;
          commit_rsp_valid_q           <= 1'b1;
          cfg_active_q                 <= 1'b0;
        end else begin
          write_pending_q     <= 1'b1;
          pending_increment_q <= popcount4(post_result_i.lane_valid);
          pending_last_q      <= post_result_i.last_elem;
        end
      end

      if (write_pending_q) begin
        if (spad_wr_commit_i && spad_bounds_error_i) begin
          commit_rsp_q.job_id          <= cfg_job_id_q;
          commit_rsp_q.op_tag          <= cfg_op_tag_q;
          commit_rsp_q.desc_index      <= cfg_desc_index_q;
          commit_rsp_q.status          <= NPU_ERR_INTERNAL;
          commit_rsp_q.committed_count <= committed_count_q;
          commit_rsp_valid_q           <= 1'b1;
          write_pending_q              <= 1'b0;
          cfg_active_q                 <= 1'b0;
        end else if (spad_bounds_error_i) begin
          commit_rsp_q.job_id          <= cfg_job_id_q;
          commit_rsp_q.op_tag          <= cfg_op_tag_q;
          commit_rsp_q.desc_index      <= cfg_desc_index_q;
          commit_rsp_q.status          <= NPU_ERR_SPAD_BOUNDS;
          commit_rsp_q.committed_count <= committed_count_q;
          commit_rsp_valid_q           <= 1'b1;
          write_pending_q              <= 1'b0;
          cfg_active_q                 <= 1'b0;
        end else if (spad_wr_commit_i) begin
          committed_after_write = committed_count_q +
                                  {{29{1'b0}}, pending_increment_q};
          committed_count_q <= committed_after_write;
          write_pending_q   <= 1'b0;
          if (pending_last_q) begin
            commit_rsp_q.job_id          <= cfg_job_id_q;
            commit_rsp_q.op_tag          <= cfg_op_tag_q;
            commit_rsp_q.desc_index      <= cfg_desc_index_q;
            commit_rsp_q.status          <= NPU_ERR_NONE;
            commit_rsp_q.committed_count <= committed_after_write;
            commit_rsp_valid_q           <= 1'b1;
            cfg_active_q                 <= 1'b0;
          end
        end
      end
    end
  end

endmodule
