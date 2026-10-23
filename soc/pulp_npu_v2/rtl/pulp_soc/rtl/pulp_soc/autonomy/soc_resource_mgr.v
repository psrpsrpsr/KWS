// SOC_CHANGE BEGIN F022_B001 | source lines 1-144 | annotated lines 3-146 | base insertion anchor after line 0
// SOC_CHANGE NOTE F022_B001 | Commit resource ownership handovers only after the full requested set has drained.
`timescale 1ns / 1ps
// Resource owner authority / 资源所有权唯一状态。整集合移交与排空原子提交。
module soc_resource_mgr #(parameter TIMEOUT_CYCLES = 65535) (
  input wire clk_i,
  input wire rst_ni,
  input wire [15:0] present_i,
  input wire [15:0] supported_i,
  input wire [15:0] periph_idle_i,
  input wire [15:0] periph_fault_i,
  input wire [15:0] clock_ready_i,
  input wire [15:0] guard_busy_i,
  input wire [15:0] event_pending_i,
  input wire task_active_i,
  input wire task_stop_ack_i,
  input wire cpu_cmd_valid_i,
  output wire cpu_cmd_ready_o,
  input wire [1:0] cpu_cmd_op_i,
  input wire [15:0] cpu_cmd_mask_i,
  input wire npu_cmd_valid_i,
  output wire npu_cmd_ready_o,
  input wire npu_cmd_op_i,
  input wire [15:0] npu_cmd_mask_i,
  output wire [31:0] cpu_seq_o,
  output wire [3:0] cpu_result_o,
  output wire [31:0] npu_seq_o,
  output wire [3:0] npu_result_o,
  output wire [15:0] authorized_o,
  output wire [15:0] cpu_owned_o,
  output wire [15:0] npu_owned_o,
  output wire [15:0] reserved_o,
  output wire [15:0] freeze_o,
  output wire [15:0] stop_req_o,
  output wire [15:0] fault_mask_o,
  output wire npu_stop_req_o,
  output wire fault_irq_o
);
  localparam ST_READY = 1'b0, ST_DRAIN = 1'b1;
  reg state_current, state_next;
  reg initialized;
  reg [15:0] authorized_o_reg, cpu_owned_o_reg, npu_owned_o_reg, reserved_o_reg, freeze_o_reg, fault_mask_o_reg;
  reg [31:0] cpu_seq_o_reg, npu_seq_o_reg, wait_count;
  reg [3:0] cpu_result_o_reg, npu_result_o_reg;
  reg command_npu, command_reclaim;
  reg [15:0] command_mask;
  reg drain_done, timed_out, start_drain, valid_mask;
  reg [15:0] selected_mask;
  reg [3:0] selected_result;
  reg selected_npu, selected_reclaim, selected_offer;
  assign cpu_cmd_ready_o = initialized && state_current == ST_READY;
  assign npu_cmd_ready_o = initialized && state_current == ST_READY && !cpu_cmd_valid_i;
  assign cpu_seq_o = cpu_seq_o_reg; assign cpu_result_o = cpu_result_o_reg;
  assign npu_seq_o = npu_seq_o_reg; assign npu_result_o = npu_result_o_reg;
  assign authorized_o = authorized_o_reg;
  assign cpu_owned_o = cpu_owned_o_reg; assign npu_owned_o = npu_owned_o_reg;
  assign reserved_o = reserved_o_reg; assign freeze_o = freeze_o_reg;
  assign stop_req_o = freeze_o_reg;
  assign fault_mask_o = fault_mask_o_reg;
  assign fault_irq_o = |fault_mask_o_reg;
  assign npu_stop_req_o = state_current == ST_DRAIN && command_reclaim && task_active_i;
  always @(*) begin
    selected_npu = !cpu_cmd_valid_i;
    selected_mask = selected_npu ? npu_cmd_mask_i : cpu_cmd_mask_i;
    selected_reclaim = !selected_npu && cpu_cmd_op_i == 2;
    selected_offer = !selected_npu && cpu_cmd_op_i == 1;
    valid_mask = selected_mask != 0 && (selected_mask & ~supported_i) == 0 &&
      (selected_mask & ~present_i) == 0 && (selected_mask & (fault_mask_o_reg | periph_fault_i)) == 0;
    selected_result = 0; start_drain = 1'b0;
    if (selected_npu) begin
      if (!valid_mask) selected_result = 2;
      else if (!npu_cmd_op_i) begin
        if ((selected_mask & ~authorized_o_reg) != 0) selected_result = 3;
        else if ((selected_mask & ~reserved_o_reg) != 0 ||
          (selected_mask & (cpu_owned_o_reg | npu_owned_o_reg | freeze_o_reg | guard_busy_i | event_pending_i)) != 0 ||
          (selected_mask & ~(periph_idle_i & clock_ready_i)) != 0) selected_result = 4;
      end else if ((selected_mask & ~npu_owned_o_reg) != 0) selected_result = 5;
      else begin start_drain = 1'b1; selected_result = 1; end
    end else begin
      if (cpu_cmd_op_i == 0) begin
        if ((selected_mask & ~supported_i) != 0) selected_result = 2;
        else if (task_active_i || npu_owned_o_reg != 0 || freeze_o_reg != 0) selected_result = 4;
      end else if (!valid_mask) selected_result = 2;
      else if (selected_offer) begin
        if ((selected_mask & ~cpu_owned_o_reg) != 0) selected_result = 5;
        else if ((selected_mask & ~authorized_o_reg) != 0) selected_result = 3;
        else begin start_drain = 1'b1; selected_result = 1; end
      end else if (selected_reclaim) begin start_drain = 1'b1; selected_result = 1; end
      else selected_result = 2;
    end
    drain_done = (command_mask & ~(periph_idle_i & clock_ready_i)) == 0 &&
      (command_mask & (guard_busy_i | event_pending_i | periph_fault_i | fault_mask_o_reg)) == 0 &&
      !(command_reclaim && task_active_i && !task_stop_ack_i);
    timed_out = wait_count == TIMEOUT_CYCLES-1;
  end
  always @(*) begin
    state_next = state_current;
    case (state_current)
      ST_READY: if (initialized && (cpu_cmd_valid_i || npu_cmd_valid_i) && start_drain) state_next = ST_DRAIN;
      ST_DRAIN: if (drain_done || timed_out) state_next = ST_READY;
      default: state_next = ST_READY;
    endcase
  end
  always @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) state_current <= ST_READY;
    else state_current <= state_next;
  end
  always @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      initialized <= 0;
      authorized_o_reg <= 0; cpu_owned_o_reg <= 0; npu_owned_o_reg <= 0;
      reserved_o_reg <= 0; freeze_o_reg <= 0; fault_mask_o_reg <= 0;
      cpu_seq_o_reg <= 0; npu_seq_o_reg <= 0; cpu_result_o_reg <= 0; npu_result_o_reg <= 0;
      command_npu <= 0; command_reclaim <= 0; command_mask <= 0; wait_count <= 0;
    end else begin
      if (!initialized) begin initialized <= 1'b1; cpu_owned_o_reg <= present_i; end
      fault_mask_o_reg <= fault_mask_o_reg | periph_fault_i;
      if (initialized && state_current == ST_READY && (cpu_cmd_valid_i || npu_cmd_valid_i)) begin
        if (selected_npu) begin npu_seq_o_reg <= npu_seq_o_reg + 1'b1; npu_result_o_reg <= selected_result; end
        else begin cpu_seq_o_reg <= cpu_seq_o_reg + 1'b1; cpu_result_o_reg <= selected_result; end
        if (selected_result == 0) begin
          if (selected_npu) begin
            npu_owned_o_reg <= npu_owned_o_reg | selected_mask;
            reserved_o_reg <= reserved_o_reg & ~selected_mask;
          end else if (cpu_cmd_op_i == 0) authorized_o_reg <= selected_mask;
        end
        if (start_drain) begin
          command_npu <= selected_npu; command_reclaim <= selected_reclaim; command_mask <= selected_mask;
          freeze_o_reg <= freeze_o_reg | selected_mask; wait_count <= 0;
        end
      end
      if (state_current == ST_DRAIN) begin
        if (drain_done) begin
          cpu_owned_o_reg <= command_reclaim ? cpu_owned_o_reg | command_mask : cpu_owned_o_reg & ~command_mask;
          npu_owned_o_reg <= npu_owned_o_reg & ~command_mask;
          reserved_o_reg <= (!command_npu && !command_reclaim) ? reserved_o_reg | command_mask : reserved_o_reg & ~command_mask;
          freeze_o_reg <= freeze_o_reg & ~command_mask;
          if (command_npu) npu_result_o_reg <= 0; else cpu_result_o_reg <= 0;
        end else if (timed_out) begin
          fault_mask_o_reg <= fault_mask_o_reg | periph_fault_i | command_mask;
          if (command_npu) npu_result_o_reg <= 6; else cpu_result_o_reg <= 6;
        end else wait_count <= wait_count + 1'b1;
      end
    end
  end
endmodule
// SOC_CHANGE END F022_B001 | annotated lines 3-146
