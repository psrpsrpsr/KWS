// SOC_CHANGE BEGIN F016_B001 | source lines 1-128 | annotated lines 3-130 | base insertion anchor after line 0
// SOC_CHANGE NOTE F016_B001 | Collect owned peripheral events independently of the FC event FIFO ready signal.
`timescale 1ns / 1ps
// Independent events / 独立事件收集。计数不依赖FC事件FIFO的ready。
module npu_event_collector #(
  parameter PULP_N_I2C = 0,
  parameter PULP_N_I2S = 1,
  parameter [159:0] EVENT_SUPPORTED = 160'h0,
  parameter [159:0] EVENT_LEVEL = 160'h0
) (
  input wire clk_i,
  input wire rst_ni,
  input wire [159:0] raw_events_i,
  input wire [15:0] npu_owned_i,
  input wire [15:0] reserved_i,
  input wire [15:0] freeze_i,
  input wire [15:0] source_idle_i,
  output wire event_valid_o,
  output wire [7:0] event_id_o,
  input wire event_ready_i,
  output wire [15:0] resource_pending_o,
  output wire [159:0] suppress_events_o,
  output wire overflow_o,
  output wire command_error_o,
  input wire [7:0] event_index_i,
  input wire [7:0] cpu_event_index_i,
  output wire [31:0] event_status_o,
  output wire [31:0] cpu_event_status_o,
  input wire event_cmd_valid_i,
  input wire [7:0] event_cmd_id_i,
  input wire [2:0] event_cmd_op_i
);
  localparam PER_SDIO = 2 + PULP_N_I2C;
  localparam PER_I2S = 3 + PULP_N_I2C;
  localparam PER_CPI = 3 + PULP_N_I2C + PULP_N_I2S;
  localparam PER_HYPER = 4 + PULP_N_I2C + PULP_N_I2S;
  localparam PER_FILTER = 6 + PULP_N_I2C + PULP_N_I2S;
  reg [7:0] event_count [0:159];
  reg [159:0] subscription, overflow_sticky, previous_level;
  reg output_valid_o_reg;
  reg [7:0] output_id_o_reg, cursor;
  reg [15:0] pending_mask;
  reg [159:0] suppress_mask, arrival;
  reg [3:0] resource_map [0:159];
  reg mapped [0:159];
  reg selected, command_error;
  reg [7:0] selected_id;
  reg [31:0] npu_status, cpu_status;
  integer event_number, scan_number, candidate, register_number;
  assign event_valid_o = output_valid_o_reg;
  assign event_id_o = output_id_o_reg;
  assign resource_pending_o = pending_mask;
  assign suppress_events_o = suppress_mask;
  assign overflow_o = |overflow_sticky;
  assign command_error_o = command_error;
  assign event_status_o = npu_status;
  assign cpu_event_status_o = cpu_status;
  always @(*) begin
    pending_mask = 0; suppress_mask = 0; arrival = 0;
    for (event_number = 0; event_number < 160; event_number = event_number + 1) begin
      mapped[event_number] = 1'b1; resource_map[event_number] = 0;
      if (event_number < 4) resource_map[event_number] = 0;
      else if (event_number < 8) resource_map[event_number] = 1;
      else if (PULP_N_I2C != 0 && event_number >= 8 && event_number < 12) resource_map[event_number] = 2;
      else if (event_number >= PER_SDIO*4 && event_number < (PER_SDIO+1)*4) resource_map[event_number] = 3;
      else if (PULP_N_I2S != 0 && event_number >= PER_I2S*4 && event_number < (PER_I2S+1)*4) resource_map[event_number] = 4;
      else if (event_number >= PER_CPI*4 && event_number < (PER_CPI+1)*4) resource_map[event_number] = 5;
      else if (event_number >= PER_HYPER*4 && event_number < (PER_HYPER+2)*4) resource_map[event_number] = 6;
      else if (event_number >= PER_FILTER*4 && event_number < (PER_FILTER+1)*4) resource_map[event_number] = 7;
      else if (event_number == 139) resource_map[event_number] = 8;
      else if (event_number >= 135 && event_number < 139) resource_map[event_number] = 10;
      else mapped[event_number] = 1'b0;
      if (mapped[event_number] && EVENT_SUPPORTED[event_number]) begin
        suppress_mask[event_number] = npu_owned_i[resource_map[event_number]] || reserved_i[resource_map[event_number]] || freeze_i[resource_map[event_number]];
        arrival[event_number] = raw_events_i[event_number] && (!EVENT_LEVEL[event_number] || !previous_level[event_number]) && npu_owned_i[resource_map[event_number]];
        if (event_count[event_number] != 0 || raw_events_i[event_number]) pending_mask[resource_map[event_number]] = 1'b1;
        if (output_valid_o_reg && output_id_o_reg == event_number) pending_mask[resource_map[event_number]] = 1'b1;
      end
    end
    selected = 1'b0; selected_id = 0;
    for (scan_number = 0; scan_number < 160; scan_number = scan_number + 1) begin
      candidate = cursor + scan_number;
      if (candidate >= 160) candidate = candidate - 160;
      if (!selected && subscription[candidate] && event_count[candidate] != 0 && npu_owned_i[resource_map[candidate]]) begin
        selected = 1'b1; selected_id = candidate;
      end
    end
    command_error = 1'b0;
    if (event_cmd_valid_i) begin
      if (event_cmd_id_i >= 160) command_error = 1'b1;
      else if (!mapped[event_cmd_id_i] || !EVENT_SUPPORTED[event_cmd_id_i] || !npu_owned_i[resource_map[event_cmd_id_i]]) command_error = 1'b1;
      else if (event_cmd_op_i == 0 || (event_cmd_op_i & (event_cmd_op_i - 1'b1)) != 0) command_error = 1'b1;
      else if (event_cmd_op_i[0] && freeze_i[resource_map[event_cmd_id_i]]) command_error = 1'b1;
      else if (event_cmd_op_i[2] && (!freeze_i[resource_map[event_cmd_id_i]] || !source_idle_i[resource_map[event_cmd_id_i]] ||
        (output_valid_o_reg && output_id_o_reg == event_cmd_id_i))) command_error = 1'b1;
    end
    npu_status = 0; cpu_status = 0;
    if (event_index_i < 160) npu_status = {21'h0, EVENT_SUPPORTED[event_index_i], subscription[event_index_i], overflow_sticky[event_index_i], event_count[event_index_i]};
    if (cpu_event_index_i < 160) cpu_status = {21'h0, EVENT_SUPPORTED[cpu_event_index_i], subscription[cpu_event_index_i], overflow_sticky[cpu_event_index_i], event_count[cpu_event_index_i]};
  end
  always @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      subscription <= 0; overflow_sticky <= 0; previous_level <= 0;
      output_valid_o_reg <= 0; output_id_o_reg <= 0; cursor <= 0;
      for (register_number = 0; register_number < 160; register_number = register_number + 1) event_count[register_number] <= 0;
    end else begin
      previous_level <= raw_events_i;
      for (register_number = 0; register_number < 160; register_number = register_number + 1) begin
        if (!npu_owned_i[resource_map[register_number]]) subscription[register_number] <= 1'b0;
        if (arrival[register_number] && !(output_valid_o_reg && event_ready_i && output_id_o_reg == register_number)) begin
          if (event_count[register_number] == 255) overflow_sticky[register_number] <= 1'b1;
          else event_count[register_number] <= event_count[register_number] + 1'b1;
        end else if (!arrival[register_number] && output_valid_o_reg && event_ready_i && output_id_o_reg == register_number) event_count[register_number] <= event_count[register_number] - 1'b1;
      end
      if (!output_valid_o_reg && selected) begin output_valid_o_reg <= 1'b1; output_id_o_reg <= selected_id; end
      if (output_valid_o_reg && event_ready_i) begin
        output_valid_o_reg <= 1'b0;
        cursor <= output_id_o_reg == 159 ? 0 : output_id_o_reg + 1'b1;
      end
      if (event_cmd_valid_i && !command_error) begin
        if (event_cmd_op_i[0]) subscription[event_cmd_id_i] <= 1'b1;
        if (event_cmd_op_i[1]) subscription[event_cmd_id_i] <= 1'b0;
        if (event_cmd_op_i[2]) begin
          event_count[event_cmd_id_i] <= arrival[event_cmd_id_i] ? 8'd1 : 8'd0;
          overflow_sticky[event_cmd_id_i] <= 1'b0;
        end
      end
    end
  end
endmodule
// SOC_CHANGE END F016_B001 | annotated lines 3-130
