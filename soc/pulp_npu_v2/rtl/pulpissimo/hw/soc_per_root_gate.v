`timescale 1ns / 1ps
// PULPissimo peripheral root clock controller.
// The SYS request remains stable until the raw PER domain returns its acknowledgement.
// PULPissimo 外设根时钟控制器。SYS 保持请求，直到原始 PER 域确认开关状态。
module soc_per_root_gate #(
  parameter PER_CLK_GATING_ENABLE = 1'b1  // 关闭功能时保持 PER 根时钟开启。
) (
  input  wire sys_clk_i,       // 始终运行的 SoC 系统时钟。
  input  wire sys_rst_ni,      // SYS 域复位。
  input  wire per_clk_raw_i,   // 门控前的连续 PER 时钟。
  input  wire per_rst_ni,      // 原始全局复位，独立于门后时钟。
  input  wire test_en_i,      // 扫描时强制 ICG 导通。
  input  wire sleep_req_i,    // SYS 域排空许可。撤销时请求唤醒。
  output wire per_clk_o,      // 供 PER 外设使用的门控时钟。
  output wire per_clk_ready_o, // SYS 域功能就绪确认。
  output wire [1:0] debug_state_o // SYS 域门控状态。
);
  localparam ST_OPENING = 2'd0; // 等待本轮开启确认。
  localparam ST_OPEN    = 2'd1; // 允许向 PER 分派访问。
  localparam ST_CLOSING = 2'd2; // 等待关闭确认，拒绝沿用旧开启确认。
  localparam ST_CLOSED  = 2'd3; // 已关闭，可接受下一次开启请求。

  reg [1:0] state_current;
  reg [1:0] state_next;
  reg       open_request;
  wire      sleep_allowed;
  wire      functional_enable;
  wire      gated_per_clk;
  wire      raw_reset_n;
  (* ASYNC_REG = "TRUE" *) reg [1:0] raw_reset_pipe;
  (* ASYNC_REG = "TRUE" *) reg [1:0] raw_open_pipe;
  reg [3:0] raw_close_hold;
  reg       raw_open_ack;
  (* ASYNC_REG = "TRUE" *) reg [1:0] sys_open_ack_pipe;

  assign sleep_allowed   = PER_CLK_GATING_ENABLE && sleep_req_i && !test_en_i;
  assign raw_reset_n     = raw_reset_pipe[1];
  assign functional_enable = !raw_reset_n || raw_open_pipe[1] || (|raw_close_hold);
  assign per_clk_o       = gated_per_clk;
  assign per_clk_ready_o = state_current == ST_OPEN;
  assign debug_state_o   = state_current;

  // 原始 PER 域同步释放复位，门后时钟停止时控制逻辑仍继续运行。
  always @(posedge per_clk_raw_i or negedge per_rst_ni) begin
    if (!per_rst_ni) raw_reset_pipe <= 2'b00;
    else raw_reset_pipe <= {raw_reset_pipe[0], 1'b1};
  end

  // 关闭请求同步后再保留四拍原始 PER，排空叶门控的 enable 同步流水。
  // 在实际产生边沿的原始上升沿采样功能使能，ACK 高不会早于第一个门后边沿。
  always @(posedge per_clk_raw_i or negedge raw_reset_n) begin
    if (!raw_reset_n) begin
      raw_open_pipe  <= 2'b11;
      raw_close_hold <= 4'b1111;
      raw_open_ack   <= 1'b0;
    end else begin
      raw_open_pipe  <= {raw_open_pipe[0], open_request};
      raw_close_hold <= {raw_close_hold[2:0], raw_open_pipe[1]};
      raw_open_ack   <= functional_enable;
    end
  end

  // 返回确认只供 SYS 状态机使用。扫描旁路独立于功能握手。
  always @(posedge sys_clk_i or negedge sys_rst_ni) begin
    if (!sys_rst_ni) sys_open_ack_pipe <= 2'b00;
    else sys_open_ack_pipe <= {sys_open_ack_pipe[0], raw_open_ack};
  end

  always @(posedge sys_clk_i or negedge sys_rst_ni) begin
    if (!sys_rst_ni) state_current <= ST_OPENING;
    else state_current <= state_next;
  end

  // 一旦发出关门请求，必须先收到低确认，再发下一轮唤醒请求。
  always @(*) begin
    state_next = state_current;
    case (state_current)
      ST_OPENING: if (sys_open_ack_pipe[1]) state_next = ST_OPEN;
      ST_OPEN:    if (sleep_allowed) state_next = ST_CLOSING;
      ST_CLOSING: if (!sys_open_ack_pipe[1]) state_next = ST_CLOSED;
      ST_CLOSED:  if (!sleep_allowed) state_next = ST_OPENING;
      default:    state_next = ST_OPENING;
    endcase
  end

  // 门状态由原始 PER 域保持，SYS 状态机只发送电平请求。
  always @(*) begin
    case (state_current)
      ST_CLOSING, ST_CLOSED: open_request = 1'b0;
      default:              open_request = 1'b1;
    endcase
  end

  tc_clk_gating #(
    .IS_FUNCTIONAL(1'b1)
  ) i_per_root_icg (
    .clk_i     (per_clk_raw_i),
    .en_i      (functional_enable),
    .test_en_i (test_en_i),
    .clk_o     (gated_per_clk)
  );
endmodule
