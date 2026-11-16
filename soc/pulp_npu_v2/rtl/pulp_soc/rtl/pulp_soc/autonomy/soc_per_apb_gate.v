`timescale 1ns / 1ps
// APB wake interlock for PER-rooted peripheral accesses.
// PER 外设 APB 唤醒联锁，保留事务并在必要时补发建立周期。
module soc_per_apb_gate (
  input  wire clk_i,                 // SYS 域 APB 时钟。
  input  wire rst_ni,                // SYS 域复位。
  input  wire per_clk_ready_i,       // 本轮 PER 开启已经确认。
  input  wire access_requires_per_i, // 当前地址或写入需要 PER。
  input  wire psel_i,                // 上游从建立周期开始保持选择。
  input  wire penable_i,             // 上游访问阶段。
  input  wire pready_i,              // 目标外设可结束访问。
  output wire wake_req_o,            // 自建立至完成全程维持唤醒。
  output wire psel_o,                // 发往目标外设的选择。
  output wire penable_o,             // 发往目标外设的访问阶段。
  output wire pready_o               // 上游可完成当前传输。
);
  reg  setup_sent;
  wire select_per;
  wire forward_select;
  wire forward_enable;

  assign select_per     = psel_i && access_requires_per_i;
  assign forward_select = psel_i && (!select_per || per_clk_ready_i);
  assign forward_enable = forward_select && penable_i && (!select_per || setup_sent);
  assign wake_req_o     = select_per;
  assign psel_o         = forward_select;
  assign penable_o      = forward_enable;
  assign pready_o       = select_per ? (forward_enable && pready_i) : pready_i;

  // 时钟未就绪时不向下游发选择。恢复后先发一拍 setup，再继续 access。
  // 上游以 PREADY 等待，PADDR、PWRITE 和 PWDATA 始终由上游保持。
  always @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) setup_sent <= 1'b0;
    else if (!select_per || (forward_enable && pready_i)) setup_sent <= 1'b0;
    else if (forward_select && !forward_enable) setup_sent <= 1'b1;
  end
endmodule
