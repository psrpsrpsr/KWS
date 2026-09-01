`timescale 1ns/1ps

// Lossless descriptor launch broadcaster.
//
// The sequencer retires its DISPATCH handshake when the command is captured
// here.  Engine, shared-postop and commit consumers may then accept that same
// frozen command on different cycles.  This avoids a fragile combinational
// all-ready chain and guarantees that no consumer observes a duplicate.
module op_issue_fanout (
  input  logic                         clk_i,
  input  logic                         rst_ni,
  input  logic                         flush_i,

  input  logic                         cmd_valid_i,
  output logic                         cmd_ready_o,
  input  kws_npu_pkg::op_cmd_t         cmd_i,

  output logic                         engine_cmd_valid_o,
  input  logic                         engine_cmd_ready_i,
  output kws_npu_pkg::op_cmd_t         engine_cmd_o,

  output logic                         postop_cfg_valid_o,
  input  logic                         postop_cfg_ready_i,
  output kws_npu_pkg::op_cmd_t         postop_cfg_o,

  output logic                         commit_cfg_valid_o,
  input  logic                         commit_cfg_ready_i,
  output kws_npu_pkg::op_cmd_t         commit_cfg_o,

  output logic                         busy_o
);
  import kws_npu_pkg::*;

  op_cmd_t cmd_q;
  logic    active_q;
  logic    engine_pending_q;
  logic    postop_pending_q;
  logic    commit_pending_q;

  wire engine_fire = engine_cmd_valid_o && engine_cmd_ready_i;
  wire postop_fire = postop_cfg_valid_o && postop_cfg_ready_i;
  wire commit_fire = commit_cfg_valid_o && commit_cfg_ready_i;

  assign cmd_ready_o        = rst_ni && !flush_i && !active_q;
  // Configure both result consumers before the engine can launch.  Therefore
  // any accepted engine is guaranteed to have a live post-op/commit sink,
  // even if an abort arrives immediately after launch.
  assign engine_cmd_valid_o = rst_ni && !flush_i && active_q &&
                              engine_pending_q && !postop_pending_q &&
                              !commit_pending_q;
  assign postop_cfg_valid_o = rst_ni && !flush_i && active_q &&
                              postop_pending_q;
  assign commit_cfg_valid_o = rst_ni && !flush_i && active_q &&
                              commit_pending_q;
  assign engine_cmd_o       = cmd_q;
  assign postop_cfg_o       = cmd_q;
  assign commit_cfg_o       = cmd_q;
  assign busy_o             = active_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      cmd_q             <= '0;
      active_q          <= 1'b0;
      engine_pending_q  <= 1'b0;
      postop_pending_q  <= 1'b0;
      commit_pending_q  <= 1'b0;
    end else if (flush_i) begin
      active_q          <= 1'b0;
      engine_pending_q  <= 1'b0;
      postop_pending_q  <= 1'b0;
      commit_pending_q  <= 1'b0;
    end else begin
      if (cmd_valid_i && cmd_ready_o) begin
        cmd_q            <= cmd_i;
        active_q         <= 1'b1;
        engine_pending_q <= 1'b1;
        // CTRL/NOP has no architectural result and therefore must not leave
        // post-op or commit configured waiting for a packet that cannot come.
        postop_pending_q <= cmd_i.expected_output_count != 0;
        commit_pending_q <= cmd_i.expected_output_count != 0;
      end else if (active_q) begin
        if (engine_fire) begin
          engine_pending_q <= 1'b0;
        end
        if (postop_fire) begin
          postop_pending_q <= 1'b0;
        end
        if (commit_fire) begin
          commit_pending_q <= 1'b0;
        end

        if ((!engine_pending_q || engine_fire) &&
            (!postop_pending_q || postop_fire) &&
            (!commit_pending_q || commit_fire)) begin
          active_q <= 1'b0;
        end
      end
    end
  end

endmodule
