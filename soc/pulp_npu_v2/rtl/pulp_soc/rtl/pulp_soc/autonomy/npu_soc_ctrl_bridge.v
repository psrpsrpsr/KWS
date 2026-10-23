// SOC_CHANGE BEGIN F017_B001 | source lines 1-171 | annotated lines 3-173 | base insertion anchor after line 0
// SOC_CHANGE NOTE F017_B001 | Bridge independent CU AXI-Lite address/data handshakes and retain accepted transactions.
`timescale 1ns / 1ps
// SoC control bridge / SoC控制桥。独立接收地址与数据，保留不可撤销事务。
module npu_soc_ctrl_bridge #(
  parameter TIMEOUT_CYCLES = 65535
) (
  input wire clk_i,
  input wire rst_ni,
  input wire quiesce_i,
  input wire s_awvalid_i,
  input wire [31:0] s_awaddr_i,
  output wire s_awready_o,
  input wire s_wvalid_i,
  input wire [31:0] s_wdata_i,
  input wire [3:0] s_wstrb_i,
  output wire s_wready_o,
  output wire s_bvalid_o,
  output wire [1:0] s_bresp_o,
  input wire s_bready_i,
  input wire s_arvalid_i,
  input wire [31:0] s_araddr_i,
  output wire s_arready_o,
  output wire s_rvalid_o,
  output wire [31:0] s_rdata_o,
  output wire [1:0] s_rresp_o,
  input wire s_rready_i,
  output wire m_req_o,
  output wire [31:0] m_add_o,
  output wire m_wen_o,
  output wire [31:0] m_wdata_o,
  output wire [3:0] m_be_o,
  input wire m_gnt_i,
  input wire m_r_valid_i,
  input wire [31:0] m_r_rdata_i,
  input wire m_r_opc_i,
  output wire idle_o,
  output wire fault_o,
  output wire [31:0] fault_addr_o
);
  localparam ST_IDLE = 3'd0, ST_ISSUE = 3'd1, ST_WAIT = 3'd2, ST_ISOLATE = 3'd3;
  reg [2:0] state_current, state_next;
  reg aw_full, w_full, ar_full;
  reg [31:0] aw_addr, w_data, ar_addr;
  reg [3:0] w_strb;
  reg prefer_read;
  reg transaction_read;
  reg [31:0] transaction_addr, transaction_data;
  reg [3:0] transaction_be;
  reg response_write_valid_o, response_read_valid_o;
  reg [1:0] response_write_code_o, response_read_code_o;
  reg [31:0] response_read_data_o;
  reg fault_sticky_o, fault_record_o;
  reg [31:0] fault_address_o, wait_count;
  reg selection_valid, selection_read, local_reject, local_noop;
  reg [1:0] local_code;
  reg [31:0] selected_addr;
  reg selected_ram, selected_rom, selected_apb, selected_npu;
  wire read_available, write_available, target_return, timeout;
  assign read_available = ar_full && !response_read_valid_o;
  assign write_available = aw_full && w_full && !response_write_valid_o;
  // 停止后只接收已握手写事务缺少的另一半。
  assign s_awready_o = !aw_full && (!quiesce_i || w_full);
  assign s_wready_o = !w_full && (!quiesce_i || aw_full);
  assign s_arready_o = !ar_full && !quiesce_i;
  assign s_bvalid_o = response_write_valid_o;
  assign s_bresp_o = response_write_code_o;
  assign s_rvalid_o = response_read_valid_o;
  assign s_rdata_o = response_read_data_o;
  assign s_rresp_o = response_read_code_o;
  assign m_req_o = state_current == ST_ISSUE;
  assign m_add_o = transaction_addr;
  assign m_wen_o = transaction_read;
  assign m_wdata_o = transaction_data;
  assign m_be_o = transaction_be;
  assign target_return = m_r_valid_i && ((state_current == ST_WAIT) || ((state_current == ST_ISSUE) && m_gnt_i));
  assign timeout = (state_current == ST_WAIT) && (wait_count == TIMEOUT_CYCLES-1);
  assign fault_o = fault_record_o;
  assign fault_addr_o = fault_address_o;
  assign idle_o = (state_current == ST_IDLE) && !aw_full && !w_full && !ar_full && !response_write_valid_o && !response_read_valid_o;

  // 完整读写事务轮转；被选载荷下一拍进入稳定请求寄存器。
  always @(*) begin
    selection_valid = read_available || write_available;
    selection_read = read_available && (!write_available || prefer_read);
    selected_addr = selection_read ? ar_addr : aw_addr;
    selected_ram = selected_addr >= 32'h1c000000 && selected_addr < 32'h1c090000;
    selected_rom = selected_addr >= 32'h1a000000 && selected_addr < 32'h1a040000;
    selected_apb = selected_addr >= 32'h1a100000 && selected_addr < 32'h1a400000;
    selected_npu = selected_addr >= 32'h10000000 && selected_addr < 32'h10001000;
    local_noop = !selection_read && w_strb == 4'b0000;
    local_reject = 1'b0;
    local_code = 2'b00;
    if (!local_noop) begin
      if (selected_addr[1:0] != 2'b00) begin
        local_reject = 1'b1;
        local_code = 2'b10;
      end else if (!selected_ram && !(selection_read && selected_rom) && !selected_apb && !selected_npu) begin
        local_reject = 1'b1;
        local_code = 2'b11;
      end else if (!selection_read && (selected_apb || selected_npu) && w_strb != 4'b1111) begin
        local_reject = 1'b1;
        local_code = 2'b10;
      end
    end
  end
  always @(*) begin
    state_next = state_current;
    case (state_current)
      ST_IDLE: if (selection_valid && !local_reject && !local_noop && !fault_sticky_o) state_next = ST_ISSUE;
      ST_ISSUE: if (m_gnt_i) begin
        if (m_r_valid_i) state_next = ST_IDLE;
        else state_next = ST_WAIT;
      end
      ST_WAIT: if (m_r_valid_i) state_next = ST_IDLE;
               else if (timeout) state_next = ST_ISOLATE;
      // 迟到响应被吞收，但已发生超时的路径只由覆盖两端的硬复位恢复。
      ST_ISOLATE: state_next = ST_ISOLATE;
      default: state_next = ST_ISOLATE;
    endcase
  end
  always @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) state_current <= ST_IDLE;
    else state_current <= state_next;
  end
  always @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      aw_full <= 1'b0; w_full <= 1'b0; ar_full <= 1'b0;
      aw_addr <= 0; w_data <= 0; w_strb <= 0; ar_addr <= 0;
      prefer_read <= 1'b0; transaction_read <= 1'b0;
      transaction_addr <= 0; transaction_data <= 0; transaction_be <= 0;
      response_write_valid_o <= 1'b0; response_read_valid_o <= 1'b0;
      response_write_code_o <= 0; response_read_code_o <= 0; response_read_data_o <= 0;
      fault_sticky_o <= 1'b0; fault_record_o <= 1'b0; fault_address_o <= 0; wait_count <= 0;
    end else begin
      if (s_awvalid_i && s_awready_o) begin aw_full <= 1'b1; aw_addr <= s_awaddr_i; end
      if (s_wvalid_i && s_wready_o) begin w_full <= 1'b1; w_data <= s_wdata_i; w_strb <= s_wstrb_i; end
      if (s_arvalid_i && s_arready_o) begin ar_full <= 1'b1; ar_addr <= s_araddr_i; end
      if (response_write_valid_o && s_bready_i) response_write_valid_o <= 1'b0;
      if (response_read_valid_o && s_rready_i) response_read_valid_o <= 1'b0;
      if (state_current == ST_IDLE && selection_valid) begin
        transaction_read <= selection_read; transaction_addr <= selected_addr;
        transaction_data <= w_data; transaction_be <= selection_read ? 4'hf : w_strb;
        prefer_read <= !selection_read;
        if (selection_read) ar_full <= 1'b0;
        else begin aw_full <= 1'b0; w_full <= 1'b0; end
        if (local_reject || local_noop || fault_sticky_o) begin
          if (local_reject) begin
            fault_record_o <= 1'b1;
            if (!fault_record_o) fault_address_o <= selected_addr;
          end
          if (selection_read) begin
            response_read_valid_o <= 1'b1; response_read_code_o <= fault_sticky_o ? 2'b10 : local_code;
            response_read_data_o <= 0;
          end else begin response_write_valid_o <= 1'b1; response_write_code_o <= fault_sticky_o ? 2'b10 : local_code; end
        end
      end
      if (state_current == ST_ISSUE && m_gnt_i) wait_count <= 0;
      else if (state_current == ST_WAIT && !m_r_valid_i && !timeout) wait_count <= wait_count + 1'b1;
      if (target_return || timeout) begin
        if (transaction_read) begin
          response_read_valid_o <= 1'b1; response_read_data_o <= timeout ? 0 : m_r_rdata_i;
          response_read_code_o <= (timeout || m_r_opc_i) ? 2'b10 : 2'b00;
        end else begin response_write_valid_o <= 1'b1; response_write_code_o <= (timeout || m_r_opc_i) ? 2'b10 : 2'b00; end
        if (timeout || m_r_opc_i) begin
          if (!fault_record_o) fault_address_o <= transaction_addr;
          fault_record_o <= 1'b1;
          if (timeout) fault_sticky_o <= 1'b1;
        end
      end
    end
  end
endmodule
// SOC_CHANGE END F017_B001 | annotated lines 3-173
