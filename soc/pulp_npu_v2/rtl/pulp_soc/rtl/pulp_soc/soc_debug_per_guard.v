`timescale 1ns / 1ps

// Reject debug accesses which require an unavailable PER clock.
// 拒绝依赖不可用 PER 时钟的调试访问，按 TCDM 协议返回错误。
module soc_debug_per_guard (
	input  wire clk_i,
	input  wire rst_ni,
	input  wire per_required_i,
	input  wire per_ready_i,
	input  wire source_req_i,
	output wire source_gnt_o,
	output wire source_r_valid_o,
	output wire source_r_error_o,
	output wire source_r_zero_o,
	output wire target_req_o,
	input  wire target_gnt_i,
	input  wire target_r_valid_i,
	input  wire target_r_error_i
);
	reg reject_pending;
	reg pass_pending;
	wire per_blocked;
	wire request_open;
	wire eligible_request;
	wire reject_request;
	wire pass_request;
	wire pass_granted;
	wire response_owned;
	wire pass_response;

	assign per_blocked = per_required_i && !per_ready_i;
	assign request_open = !pass_pending && !reject_pending;
	assign eligible_request = request_open && source_req_i && rst_ni;
	assign pass_request = eligible_request && !per_blocked;
	assign reject_request = eligible_request && per_blocked;
	assign pass_granted = pass_request && target_gnt_i;
	assign response_owned = pass_pending || pass_granted;
	assign pass_response = response_owned && target_r_valid_i;
	assign target_req_o = pass_request;
	assign source_gnt_o = reject_request || pass_granted;
	assign source_r_valid_o = reject_pending || pass_response;
	assign source_r_error_o = reject_pending || (pass_response && target_r_error_i);
	assign source_r_zero_o = reject_pending;

	// The upstream arbiter holds the grant owner until this response.
	// 返回阶段保持原授权源；正常响应不依赖当前 PER 状态。
	always @(posedge clk_i or negedge rst_ni) begin
		if (!rst_ni) begin
			reject_pending <= 1'b0;
			pass_pending <= 1'b0;
		end else begin
			reject_pending <= reject_request;
			pass_pending <= response_owned && !pass_response;
		end
	end
endmodule
