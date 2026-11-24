// SOC_CHANGE BEGIN F018_B001 | source lines 1-183 | annotated lines 3-185 | base insertion anchor after line 0
// SOC_CHANGE NOTE F018_B001 | Latch source permissions at acceptance and reject forbidden requests without peripheral side effects.
`timescale 1ns / 1ps
// Source protection / 来源保护。许可在请求接受时固定，拒绝事务无外设副作用。
module soc_access_guard #(
  parameter SOURCE_ID = 0,
  parameter PULP_N_I2C = 0,
  parameter PULP_N_I2S = 1
) (
  input wire clk_i,
  input wire rst_ni,
  input wire task_active_i,
  input wire s_req_i,
  input wire [31:0] s_add_i,
  input wire s_wen_i,
  input wire [31:0] s_wdata_i,
  input wire [3:0] s_be_i,
  output wire s_gnt_o,
  output wire s_r_valid_o,
  output wire [31:0] s_r_rdata_o,
  output wire s_r_opc_o,
  output wire m_req_o,
  output wire [31:0] m_add_o,
  output wire m_wen_o,
  output wire [31:0] m_wdata_o,
  output wire [3:0] m_be_o,
  input wire m_gnt_i,
  input wire m_r_valid_i,
  input wire [31:0] m_r_rdata_i,
  input wire m_r_opc_i,
  input wire [15:0] cpu_owned_i,
  input wire [15:0] npu_owned_i,
  input wire [15:0] reserved_i,
  input wire [15:0] freeze_i,
  input wire [15:0] supported_i,
  output wire [15:0] resource_busy_o,
  output wire idle_o,
  output wire fault_o,
  output wire [31:0] fault_addr_o,
  output wire [3:0] fault_reason_o
);
  localparam ST_IDLE = 2'd0, ST_ISSUE = 2'd1, ST_WAIT = 2'd2, ST_RETURN = 2'd3;
  localparam PER_I2S = 3 + PULP_N_I2C;
  reg [1:0] state_current, state_next;
  reg permission, is_ram, is_rom, is_debug_code, is_resource, is_manager, owner_match, stop_operation, status_operation;
  reg autonomy_lock, global_control, cpu_ram_subword;
  reg [3:0] resource_id, reason;
  reg [15:0] resource_mask;
  reg [31:0] request_addr, request_data, response_data_o;
  reg request_read, response_error_o;
  reg [3:0] request_be;
  reg [15:0] held_resource;
  reg fault_sticky_o;
  reg [31:0] fault_address_o;
  reg [3:0] fault_cause_o;
  assign s_gnt_o = s_req_i && state_current == ST_IDLE;
  assign s_r_valid_o = state_current == ST_RETURN;
  assign s_r_rdata_o = response_data_o;
  assign s_r_opc_o = response_error_o;
  assign m_req_o = state_current == ST_ISSUE;
  assign m_add_o = request_addr;
  assign m_wdata_o = request_data;
  assign m_wen_o = request_read;
  assign m_be_o = request_be;
  assign idle_o = state_current == ST_IDLE;
  // 当拍已接受请求也阻止管理器在同一边沿切换owner。
  assign resource_busy_o = state_current == ST_IDLE ? ((s_req_i && permission) ? resource_mask : 16'h0000) : held_resource;
  assign fault_o = fault_sticky_o;
  assign fault_addr_o = fault_address_o;
  assign fault_reason_o = fault_cause_o;

  // target配置I2C删除、I2S启用，逻辑资源号独立于PER_ID。
  always @(*) begin
    is_ram = s_add_i >= 32'h1c000000 && s_add_i < 32'h1c090000;
    // CV32E40P data OBI retains byte address bits and has already rotated
    // write data/BE into their word lanes. Permit only normal CPU RAM byte
    // lanes and the naturally aligned upper halfword; do not relax MMIO,
    // instruction/debug/uDMA/NPU sources, or malformed nonzero-offset BEs.
    cpu_ram_subword = 1'b0;
    if (SOURCE_ID == 0 && is_ram) begin
      case ({s_add_i[1:0], s_be_i})
        6'b01_0010, 6'b10_0100, 6'b10_1100, 6'b11_1000:
          cpu_ram_subword = 1'b1;
        default: ;
      endcase
    end
    is_rom = s_add_i >= 32'h1a000000 && s_add_i < 32'h1a040000;
    // CPU debug entry also uses its instruction port (SOURCE_ID=3).
    // riscv-dbg dm_mem: WhereTo is the 64-bit word at 0x300 (jump + zero);
    // the CPU can prefetch its high word at 0x304 before resolving the jump.
    // Abstract commands=0x338..0x35f;
    // program buffer=0x360..0x37f; debug_rom: 19 x 64-bit words at 0x800.
    // Include two 32-bit prefetch slots after ROM end (0x898..0x89f).
    // debug_rom explicitly returns zero there for speculative fetch; this
    // does not expose the adjacent data/flags/handshake register windows.
    // Data/flags/handshake registers and other peripheral pages stay non-executable.
    is_debug_code = s_add_i == 32'h1a110300 || s_add_i == 32'h1a110304 ||
      (s_add_i >= 32'h1a110338 && s_add_i < 32'h1a110380) ||
      (s_add_i >= 32'h1a110800 && s_add_i < 32'h1a1108a0);
    is_manager = s_add_i >= 32'h1a107000 && s_add_i < 32'h1a108000;
    autonomy_lock = task_active_i || npu_owned_i != 0 || reserved_i != 0 || freeze_i != 0;
    global_control = (s_add_i >= 32'h1a104000 && s_add_i < 32'h1a105000) ||
      (s_add_i >= 32'h1a120000 && s_add_i < 32'h1a140000);
    is_resource = 1'b0; resource_id = 0;
    if (s_add_i >= 32'h1a102080 && s_add_i < (32'h1a102080 + ((PER_I2S+PULP_N_I2S)*128))) begin
      is_resource = 1'b1;
      if (s_add_i[10:7] == 1) resource_id = 0;
      else if (s_add_i[10:7] == 2) resource_id = 1;
      else if (PULP_N_I2C != 0 && s_add_i[10:7] == 3) resource_id = 2;
      else if (PULP_N_I2S != 0 && s_add_i[10:7] == PER_I2S+1) resource_id = 4;
      else is_resource = 1'b0;
    end else if (s_add_i >= 32'h1a101000 && s_add_i < 32'h1a102000) begin is_resource = 1'b1; resource_id = 8; end
    else if (s_add_i >= 32'h1a10b000 && s_add_i < 32'h1a10c000) begin is_resource = 1'b1; resource_id = 9; end
    else if (s_add_i >= 32'h1a105000 && s_add_i < 32'h1a106000) begin is_resource = 1'b1; resource_id = 10; end
    resource_mask = is_resource ? (16'h0001 << resource_id) : 16'h0000;
    owner_match = SOURCE_ID == 1 ? npu_owned_i[resource_id] : cpu_owned_i[resource_id];
    // UART STATUS及I2S生命周期观察只读无副作用；不开放整个寄存器页。
    status_operation = s_wen_i && ((resource_id == 0 && s_add_i[6:0] == 7'h20) ||
      (resource_id == 4 && (s_add_i[6:0] == 7'h38 || s_add_i[6:0] == 7'h3c ||
      s_add_i[6:0] == 7'h40 || s_add_i[6:0] == 7'h44 || s_add_i[6:0] == 7'h4c ||
      s_add_i[6:0] == 7'h54 || s_add_i[6:0] == 7'h58 || s_add_i[6:0] == 7'h5c ||
      s_add_i[6:0] == 7'h60)));
    // 通道CFG的CLR=1且EN/CONT=0可停止；不能借STOP重新入队。
    stop_operation = !s_wen_i && s_be_i == 4'hf &&
      ((resource_id == 0 && (s_add_i[6:0] == 7'h08 || s_add_i[6:0] == 7'h18) &&
      s_wdata_i == 32'h00000040) ||
      (resource_id == 4 && s_add_i[6:0] == 7'h48 && s_wdata_i == 32'h00000001));
    permission = 1'b0; reason = 4'd1;
    if (s_add_i[1:0] != 0 && !cpu_ram_subword) reason = 4'd2;
    else if (is_ram) begin permission = SOURCE_ID != 3 || s_wen_i; reason = permission ? 0 : 4'd3; end
    else if (is_rom && s_wen_i) begin permission = 1'b1; reason = 0; end
    else if (SOURCE_ID == 3 && is_debug_code && s_wen_i) begin permission = 1'b1; reason = 0; end
    else if (SOURCE_ID == 3 || SOURCE_ID == 4) reason = 4'd3;
    else if (s_add_i >= 32'h10000000 && s_add_i < 32'h10001000) begin
      // CPU/debug may service IRQ mask/W1C during an active STR1 task.
      // Model, job and loader writes remain excluded by task ownership.
      permission = SOURCE_ID == 1 || s_wen_i || !task_active_i ||
        ((SOURCE_ID == 0 || SOURCE_ID == 2) &&
         (s_add_i[11:0] == 12'h010 || s_add_i[11:0] == 12'h014));
      reason = permission ? 0 : 4'd9;
    end
    else if (is_resource) begin
      if (SOURCE_ID == 1 && !supported_i[resource_id]) reason = 4'd4;
      else if (reserved_i[resource_id]) reason = 4'd5;
      else if (!owner_match) begin permission = status_operation; reason = 4'd6; end
      else if (freeze_i[resource_id]) begin permission = stop_operation || status_operation; reason = 4'd7; end
      else begin permission = 1'b1; reason = 0; end
      if (!s_wen_i && s_be_i != 4'hf) begin permission = 1'b0; reason = 4'd2; end
    end else if (is_manager) begin
      if (SOURCE_ID == 1) begin
        if (s_wen_i) permission = s_add_i[11:0] < 12'h040 ||
          (s_add_i[11:0] >= 12'h080 && s_add_i[11:0] < 12'h210) ||
          (s_add_i[11:0] >= 12'h300 && s_add_i[11:0] < 12'h400) ||
          (s_add_i[11:0] >= 12'h800 && s_add_i[11:0] < 12'h900);
        else permission = s_add_i[11:0] == 12'h080 || s_add_i[11:0] == 12'h084 ||
          s_add_i[11:0] == 12'h200 || s_add_i[11:0] == 12'h208 ||
          s_add_i[11:0] == 12'h420 || s_add_i[11:0] == 12'h424;
        if (s_wen_i && (s_add_i[11:0] == 12'h428 || s_add_i[11:0] == 12'h42c)) permission = 1'b1;
      end else if (SOURCE_ID == 0 || SOURCE_ID == 2) begin
        permission = s_wen_i || (s_add_i[11:0] != 12'h080 && s_add_i[11:0] != 12'h084 &&
          s_add_i[11:0] != 12'h200 && s_add_i[11:0] != 12'h208);
        if (!s_wen_i && (s_add_i[11:0] == 12'h420 || s_add_i[11:0] == 12'h424)) permission = 1'b0;
      end
      if (!s_wen_i && s_be_i != 4'hf) permission = 1'b0;
      reason = permission ? 0 : 4'd8;
    end else if (SOURCE_ID == 0 || SOURCE_ID == 2) begin
      // CPU/debug保留原映射；自主NPU仅可访问明确白名单。
      permission = (s_add_i >= 32'h1a100000 && s_add_i < 32'h1a400000) ||
        (s_add_i >= 32'h10000000 && s_add_i < 32'h10400000);
      if (!s_wen_i && autonomy_lock && global_control) permission = 1'b0;
      reason = permission ? 0 : 4'd1;
    end
  end
  always @(*) begin
    state_next = state_current;
    case (state_current)
      ST_IDLE: if (s_req_i) state_next = permission ? ST_ISSUE : ST_RETURN;
      ST_ISSUE: if (m_gnt_i) state_next = m_r_valid_i ? ST_RETURN : ST_WAIT;
      ST_WAIT: if (m_r_valid_i) state_next = ST_RETURN;
      ST_RETURN: state_next = ST_IDLE;
      default: state_next = ST_IDLE;
    endcase
  end
  always @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) state_current <= ST_IDLE;
    else state_current <= state_next;
  end
  always @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      request_addr <= 0; request_data <= 0; request_read <= 1'b1; request_be <= 0;
      response_data_o <= 0; response_error_o <= 0; held_resource <= 0;
      fault_sticky_o <= 0; fault_address_o <= 0; fault_cause_o <= 0;
    end else begin
      if (s_req_i && s_gnt_o) begin
        // RAM sees a word address; the CPU LSU retains the original load
        // offset for extraction/sign extension. BE and write data must not
        // be rotated again here. Fault reporting below keeps the byte address.
        request_addr <= cpu_ram_subword ? {s_add_i[31:2], 2'b00} : s_add_i;
        request_data <= s_wdata_i; request_read <= s_wen_i; request_be <= s_be_i;
        held_resource <= resource_mask; response_data_o <= 0; response_error_o <= !permission;
        if (!permission) begin
          fault_sticky_o <= 1'b1;
          if (!fault_sticky_o) begin fault_address_o <= s_add_i; fault_cause_o <= reason; end
        end
      end
      if (m_r_valid_i && (state_current == ST_WAIT || (state_current == ST_ISSUE && m_gnt_i))) begin
        response_data_o <= m_r_rdata_i; response_error_o <= m_r_opc_i;
      end
    end
  end
endmodule
// SOC_CHANGE END F018_B001 | annotated lines 3-185
