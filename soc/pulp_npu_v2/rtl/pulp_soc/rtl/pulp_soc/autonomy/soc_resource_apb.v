// SOC_CHANGE BEGIN F021_B001 | source lines 1-214 | annotated lines 3-216 | base insertion anchor after line 0
// SOC_CHANGE NOTE F021_B001 | Expose resource commands and separately readable completion status through APB.
`timescale 1ns / 1ps
// APB resource view / APB资源视图。及时返回命令接收，执行结果独立可读。
module soc_resource_apb #(
  parameter PULP_N_I2C = 0,
  parameter PULP_N_I2S = 1,
  parameter [15:0] PER_RESOURCE_MASK = 16'b0,
  parameter [31:0] PER_CG_MASK = 32'b0
) (
  input wire clk_i,
  input wire rst_ni,
  input wire per_clk_ready_i,
  output wire per_wake_req_o,
  input wire psel_i,
  input wire penable_i,
  input wire pwrite_i,
  input wire [11:0] paddr_i,
  input wire [31:0] pwdata_i,
  input wire [3:0] pstrb_i,
  output wire [31:0] prdata_o,
  output wire pready_o,
  output wire pslverr_o,
  output wire cpu_cmd_valid_o,
  input wire cpu_cmd_ready_i,
  output wire [1:0] cpu_cmd_op_o,
  output wire [15:0] cpu_cmd_mask_o,
  output wire npu_cmd_valid_o,
  input wire npu_cmd_ready_i,
  input wire npu_reclaim_i,
  output wire npu_cmd_op_o,
  output wire [15:0] npu_cmd_mask_o,
  input wire [31:0] cpu_seq_i,
  input wire [3:0] cpu_result_i,
  input wire [31:0] npu_seq_i,
  input wire [3:0] npu_result_i,
  input wire [15:0] present_i,
  input wire [15:0] supported_i,
  input wire [15:0] authorized_i,
  input wire [15:0] cpu_owned_i,
  input wire [15:0] npu_owned_i,
  input wire [15:0] reserved_i,
  input wire [15:0] freeze_i,
  input wire [15:0] periph_idle_i,
  input wire [15:0] guard_busy_i,
  input wire [15:0] event_pending_i,
  input wire [15:0] fault_mask_i,
  input wire fault_i,
  input wire [31:0] fault_addr_i,
  input wire [3:0] fault_source_i,
  input wire [3:0] fault_reason_i,
  output wire fault_irq_o,
  output wire [7:0] event_index_o,
  output wire [7:0] cpu_event_index_o,
  input wire [31:0] event_status_i,
  input wire [31:0] cpu_event_status_i,
  output wire event_cmd_valid_o,
  output wire [7:0] event_cmd_id_o,
  output wire [2:0] event_cmd_op_o,
  input wire event_cmd_error_i,
  output wire cg_set_valid_o,
  output wire cg_clr_valid_o,
  output wire [31:0] cg_set_mask_o,
  output wire [31:0] cg_clr_mask_o,
  input wire [31:0] cg_value_i,
  input wire [31:0] cg_ack_i,
  output wire cfg_valid_o,
  output wire cfg_write_o,
  output wire [7:0] cfg_addr_o,
  output wire [31:0] cfg_wdata_o,
  output wire [3:0] cfg_wstrb_o,
  input wire cfg_ready_i,
  input wire [31:0] cfg_rdata_i,
  input wire cfg_error_i
);
  reg [31:0] read_data;
  reg decode_error, command_error, write_allowed;
  reg [1:0] cpu_operation;
  reg cpu_command, npu_command;
  reg fault_enable, fault_pending;
  reg [31:0] first_fault_addr;
  reg [3:0] first_fault_source, first_fault_reason;
  reg [7:0] npu_index, cpu_index;
  reg event_command_result;
  reg [31:0] cpu_clock_mask, npu_clock_mask, frozen_clock_mask, stopped_clock_mask;
  reg [31:0] selected_clock_mask;
  reg clock_set_word, clock_clr_word, clock_error;
  integer clock_resource, clock_bit;
  wire access, write_access, mailbox_access, malformed_write, fault_arrival;
  wire reclaim_release_noop, reclaim_claim_noop;
  wire [3:0] resource_id;
  wire per_wait, per_resource_command, per_clock_command;
  // Wake from upstream setup, independently of the clock-qualified access.
  assign per_resource_command = (paddr_i == 12'h044 || paddr_i == 12'h048 ||
                                 paddr_i == 12'h080 || paddr_i == 12'h084) &&
                                pwdata_i[31:16] == 0 &&
                                (|(pwdata_i[15:0] & PER_RESOURCE_MASK));
  assign per_clock_command = (clock_set_word || clock_clr_word) && (|(pwdata_i & PER_CG_MASK));
  assign per_wake_req_o = psel_i && pwrite_i && !malformed_write &&
                         (per_resource_command || per_clock_command);
  assign per_wait = per_wake_req_o && !per_clk_ready_i;
  assign access = psel_i && penable_i && !per_wait;
  assign mailbox_access = paddr_i[11:8] == 4'h8;
  assign pready_o = !per_wait && (mailbox_access ? cfg_ready_i : 1'b1);
  assign write_access = access && pwrite_i;
  assign malformed_write = paddr_i[1:0] != 0 || (pwrite_i && pstrb_i != 4'hf);
  assign pslverr_o = mailbox_access ? cfg_error_i : decode_error || command_error || malformed_write;
  assign prdata_o = mailbox_access ? cfg_rdata_i : read_data;
  assign cpu_cmd_valid_o = write_access && cpu_command && !malformed_write && pwdata_i[31:16] == 0;
  assign cpu_cmd_op_o = cpu_operation; assign cpu_cmd_mask_o = pwdata_i[15:0];
  // A RELEASE already presented by the NPU can race with CPU RECLAIM. The CPU
  // manager now owns the handover; retire only this redundant, owned frozen set.
  // Explicit reclaim provenance prevents hiding unrelated busy/error responses.
  assign reclaim_release_noop = write_access && paddr_i == 12'h084 &&
    npu_reclaim_i && !npu_cmd_ready_i && !malformed_write &&
    pwdata_i[31:16] == 0 && pwdata_i[15:0] != 0 &&
    (pwdata_i[15:0] & ~(npu_owned_i & freeze_i)) == 0 &&
    (pwdata_i[15:0] & (fault_mask_i | ~supported_i | ~present_i)) == 0;
  // A CLAIM held on the bus before RECLAIM may retire without acquiring an
  // offered resource. Its unchanged command sequence and absent grant let the
  // backend distinguish it from a CLAIM completed before CPU reclamation.
  assign reclaim_claim_noop = write_access && paddr_i == 12'h080 &&
    npu_reclaim_i && !npu_cmd_ready_i && !malformed_write &&
    pwdata_i[31:16] == 0 && pwdata_i[15:0] != 0 &&
    (pwdata_i[15:0] & ~(reserved_i & freeze_i)) == 0 &&
    (pwdata_i[15:0] & npu_owned_i) == 0 &&
    (pwdata_i[15:0] & (fault_mask_i | ~supported_i | ~present_i)) == 0;
  assign npu_cmd_valid_o = write_access && npu_command && !malformed_write &&
    pwdata_i[31:16] == 0 && !reclaim_release_noop && !reclaim_claim_noop;
  assign npu_cmd_op_o = paddr_i == 12'h084; assign npu_cmd_mask_o = pwdata_i[15:0];
  assign event_index_o = npu_index; assign cpu_event_index_o = cpu_index;
  assign event_cmd_valid_o = write_access && paddr_i == 12'h208 && !malformed_write && pwdata_i[31:3] == 0;
  assign event_cmd_id_o = npu_index; assign event_cmd_op_o = pwdata_i[2:0];
  assign cfg_valid_o = access && mailbox_access;
  assign cfg_write_o = pwrite_i; assign cfg_addr_o = paddr_i[7:0];
  assign cfg_wdata_o = pwdata_i; assign cfg_wstrb_o = pstrb_i;
  assign fault_irq_o = fault_pending && fault_enable;
  // fault_i由集成层提供事件脉冲；连续两拍不同来源不得再次边沿过滤。
  assign fault_arrival = fault_i;
  assign resource_id = paddr_i[7:4];
  assign cg_set_valid_o = frozen_clock_mask != 0 || (write_access && clock_set_word && !pslverr_o);
  assign cg_clr_valid_o = write_access && clock_clr_word && !pslverr_o;
  assign cg_set_mask_o = frozen_clock_mask | ((write_access && clock_set_word && !pslverr_o) ? pwdata_i : 32'h0);
  assign cg_clr_mask_o = pwdata_i;
  // Map populated uDMA resources to their existing CG bits.
  always @(*) begin
    cpu_clock_mask = 0; npu_clock_mask = 0; frozen_clock_mask = 0; stopped_clock_mask = 0;
    clock_bit = 0;
    for (clock_resource = 0; clock_resource < 8; clock_resource = clock_resource + 1) begin
      case (clock_resource)
        0: clock_bit = 0;
        1: clock_bit = 1;
        2: clock_bit = 2;
        4: clock_bit = 3 + PULP_N_I2C;
        default: clock_bit = 0;
      endcase
      if (present_i[clock_resource] && (clock_resource < 3 || clock_resource == 4)) begin
        if (cpu_owned_i[clock_resource] && !reserved_i[clock_resource]) cpu_clock_mask[clock_bit] = 1'b1;
        if (npu_owned_i[clock_resource] && supported_i[clock_resource]) npu_clock_mask[clock_bit] = 1'b1;
        if (freeze_i[clock_resource]) frozen_clock_mask[clock_bit] = 1'b1;
        if (periph_idle_i[clock_resource] && !guard_busy_i[clock_resource] && !freeze_i[clock_resource]) stopped_clock_mask[clock_bit] = 1'b1;
      end
    end
    clock_set_word = paddr_i == 12'h400 || paddr_i == 12'h420;
    clock_clr_word = paddr_i == 12'h404 || paddr_i == 12'h424;
    selected_clock_mask = paddr_i[5] ? npu_clock_mask : cpu_clock_mask;
    clock_error = (pwdata_i & ~selected_clock_mask) != 0 || (clock_clr_word && (pwdata_i & ~stopped_clock_mask) != 0);
  end
  always @(*) begin
    read_data = 0; decode_error = 1'b0; write_allowed = 1'b0;
    cpu_command = 1'b0; npu_command = 1'b0; cpu_operation = 0; command_error = 1'b0;
    case (paddr_i)
      12'h000: read_data = 32'h00020000;
      12'h004: read_data = {16'h0, present_i};
      12'h008: read_data = {16'h0, supported_i};
      12'h00c: read_data = 32'h00000001;
      12'h010: begin read_data = {31'h0, fault_enable}; write_allowed = 1'b1; end
      12'h014: begin read_data = {31'h0, fault_pending}; write_allowed = 1'b1; end
      12'h040: begin read_data = {16'h0, authorized_i}; write_allowed = 1'b1; cpu_command = 1'b1; cpu_operation = 0; end
      12'h044: begin write_allowed = 1'b1; cpu_command = 1'b1; cpu_operation = 1; end
      12'h048: begin write_allowed = 1'b1; cpu_command = 1'b1; cpu_operation = 2; end
      12'h04c: read_data = cpu_seq_i;
      12'h050: read_data = {28'h0, cpu_result_i};
      12'h080, 12'h084: begin write_allowed = 1'b1; npu_command = 1'b1; end
      12'h088: read_data = {16'h0, npu_owned_i};
      12'h08c: read_data = {28'h0, npu_result_i};
      12'h090: read_data = npu_seq_i;
      12'h200: begin read_data = {24'h0, npu_index}; write_allowed = 1'b1; end
      12'h204: read_data = event_status_i;
      12'h208: write_allowed = 1'b1;
      12'h20c: read_data = {31'h0, event_command_result};
      12'h220: begin read_data = {24'h0, cpu_index}; write_allowed = 1'b1; end
      12'h224: read_data = cpu_event_status_i;
      12'h300: read_data = {24'h0, first_fault_source, first_fault_reason};
      12'h304: read_data = first_fault_addr;
      12'h308: read_data = {16'h0, fault_mask_i};
      12'h400, 12'h404, 12'h420, 12'h424: write_allowed = 1'b1;
      12'h408, 12'h428: read_data = cg_value_i;
      12'h40c, 12'h42c: read_data = cg_ack_i;
      default: begin
        if (paddr_i[11:8] == 4'h1 && paddr_i[1:0] == 0) begin
          case (paddr_i[3:0])
            4'h0: read_data = npu_owned_i[resource_id] ? 32'd2 : (cpu_owned_i[resource_id] ? 32'd1 : 0);
            4'h4: read_data = {28'h0, reserved_i[resource_id], fault_mask_i[resource_id], periph_idle_i[resource_id], freeze_i[resource_id]};
            4'h8: read_data = {31'h0, guard_busy_i[resource_id]};
            4'hc: read_data = {31'h0, event_pending_i[resource_id]};
            default: decode_error = 1'b1;
          endcase
        end else decode_error = 1'b1;
      end
    endcase
    if (pwrite_i && !write_allowed) decode_error = 1'b1;
    if (cpu_command && (!cpu_cmd_ready_i || pwdata_i[31:16] != 0)) command_error = pwrite_i;
    if (npu_command && ((!npu_cmd_ready_i && !reclaim_release_noop && !reclaim_claim_noop) || pwdata_i[31:16] != 0))
      command_error = pwrite_i;
    if ((paddr_i == 12'h200 || paddr_i == 12'h220) && pwdata_i > 159) command_error = pwrite_i;
    if (paddr_i == 12'h208 && (pwdata_i[31:3] != 0 || event_cmd_error_i)) command_error = pwrite_i;
    if ((clock_set_word || clock_clr_word) && clock_error) command_error = pwrite_i;
  end
  always @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      fault_enable <= 1'b1; fault_pending <= 0;
      first_fault_addr <= 0; first_fault_source <= 0; first_fault_reason <= 0;
      npu_index <= 0; cpu_index <= 0; event_command_result <= 0;
    end else begin
      if (write_access && !pslverr_o && !mailbox_access) begin
        if (paddr_i == 12'h010) fault_enable <= pwdata_i[0];
        if (paddr_i == 12'h014 && pwdata_i[0]) fault_pending <= 0;
        if (paddr_i == 12'h200) npu_index <= pwdata_i[7:0];
        if (paddr_i == 12'h220) cpu_index <= pwdata_i[7:0];
      end
      if (event_cmd_valid_o) event_command_result <= event_cmd_error_i;
      if (fault_arrival) begin
        fault_pending <= 1'b1;
        if (!fault_pending || (write_access && !pslverr_o && paddr_i == 12'h014 && pwdata_i[0])) begin
          first_fault_addr <= fault_addr_i; first_fault_source <= fault_source_i; first_fault_reason <= fault_reason_i;
        end
      end
    end
  end
endmodule
// SOC_CHANGE END F021_B001 | annotated lines 3-216
