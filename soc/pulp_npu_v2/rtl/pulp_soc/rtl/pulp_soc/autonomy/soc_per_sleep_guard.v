`timescale 1ns / 1ps
// SYS-domain qualification for stopping the peripheral root clock.
// SYS 域 PER 根时钟关断资格，合并叶时钟与资源排空状态。
module soc_per_sleep_guard #(
  parameter [31:0] PER_CG_MASK = 32'b0,      // 实际使用 PER 的 uDMA 叶时钟槽。
  parameter [15:0] PER_RESOURCE_MASK = 16'b0 // 需要 PER 的资源管理位。
) (
  input  wire        sleep_ok_i,       // CU 当前处于允许 PER 睡眠的执行阶段。
  input  wire        wake_req_i,       // 尚未完成的唤醒访问。
  input  wire [31:0] cg_value_i,       // SYS 域叶时钟请求值。
  input  wire [31:0] cg_ack_i,         // 同步返回 SYS 的叶时钟状态。
  input  wire [15:0] resource_busy_i,  // 资源在途访问、移交、事件或故障。
  output wire        sleep_req_o       // 可发往 PER 根时钟状态机的睡眠请求。
);
  wire per_leaf_in_use;
  wire per_resource_in_use;

  // 请求清零后仍等叶确认回落。SYS I2S 由掩码排除。
  assign per_leaf_in_use = |((cg_value_i | cg_ack_i) & PER_CG_MASK);
  assign per_resource_in_use = |(resource_busy_i & PER_RESOURCE_MASK);
  assign sleep_req_o = sleep_ok_i && !wake_req_i && !per_leaf_in_use && !per_resource_in_use;
endmodule
