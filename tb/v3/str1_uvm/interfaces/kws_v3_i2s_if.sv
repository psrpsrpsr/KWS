`timescale 1ns/1ps

// HDL Interface: Asynchronous I2S Slot Stream (i2s_clk domain) & Lifecycle Status (sys_clk domain).
interface kws_v3_i2s_if (input logic sys_clk_i, input logic i2s_clk_i);
  logic        rst_ni;
  logic [31:0] i2s_data_i;
  logic [31:0] i2s_seq_i;
  logic        i2s_channel_i;
  logic        i2s_valid_i;
  logic        i2s_ready_o;
  logic        i2s_attached_o;

  // System-clock domain status/fault inputs to DUT
  logic        i2s_active_i;
  logic        i2s_fault_i;

  // Optional TB clock gating control for external I2S clock-loss tests
  logic        tb_gate_i2s_clk = 1'b0;

  clocking src_mon_cb @(posedge i2s_clk_i);
    default input #1step;
    input rst_ni, i2s_data_i, i2s_seq_i, i2s_channel_i, i2s_valid_i, i2s_ready_o;
  endclocking

  clocking sys_mon_cb @(posedge sys_clk_i);
    default input #1step;
    input rst_ni, i2s_active_i, i2s_fault_i, i2s_attached_o;
  endclocking
endinterface
