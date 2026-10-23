// SOC_CHANGE BEGIN F041_B001 | source lines 1-303 | annotated lines 3-305 | base insertion anchor after line 0
// SOC_CHANGE NOTE F041_B001 | Track accepted RX work by epoch and report completion only after writes retire.
`timescale 1ns / 1ps

////////////////////////////////////English///////////////////////////////////////
// Company:         Erie
// Engineer:        Erie
//
// Create Date:     2026/10/11 12:35:18
// Design Name:     udma_rx_commit_tracker
// Module Name:     udma_rx_commit_tracker
// Description:     description/udma_rx_commit_tracker_Design.pdf
// Simulations:     testbench/vivado/2021.1/udma_rx_commit_tracker
//
// Referrences:     None
//
// Dependencies:    None
//
// Version:         V1.0
// Revision Date:   2026/10/11 12:35:18
// History:
// Time             Version     Revised by        Contents
// 2026/10/11       V1.0        PULP contributors              Create file.
///////////////////////////////////Chinese////////////////////////////////////////
// 版权归属:        Erie
// 开发人员:        Erie
//
// 创建日期:        2026年10月11日
// 设计名称:        udma_rx_commit_tracker
// 模块名称:        udma_rx_commit_tracker
// 模块说明:        Description/udma_rx_commit_tracker_Design.pdf
// 仿真工程:        TestBench/Vivado/2021.1/udma_rx_commit_tracker
//
// 参考资料:        None
//
// 依赖文件:        None
//
// 当前版本:        V1.0
// 修订日期:        2026年10月11日
// 修订历史:
// 时间             版本        修订人            修订内容
// 2026年10月11日   V1.0        PULP contributors              创建文件

module udma_rx_commit_tracker
#(
	parameter C_CHANNELS = 8,                   // 线性接收通道数
	parameter C_SOURCE_WIDTH = 4,               // 仲裁来源编号位宽
	parameter C_DEPTH = 8                       // 允许等待响应的物理写笔数
)
(
	//-----------------全局信号-----------------//
	input i_clk,                                // 系统时钟
	input i_rstn,                               // 低有效异步复位

	//-----------------用户接口-----------------//
	input [C_CHANNELS - 1:0]i_arm,              // 合法新窗起始脉冲
	input [C_CHANNELS - 1:0]i_accept,           // 外设完整字接受脉冲
	input [C_CHANNELS - 1:0]i_stream_retire,    // 直接流下游完成脉冲
	input [C_CHANNELS - 1:0]i_cancel,           // 取消窗口请求保持电平
	input [C_CHANNELS - 1:0]i_managed,          // 需要有限窗提交结果的通道掩码
	input i_grant,                              // 真实物理写请求获准脉冲
	input [C_SOURCE_WIDTH - 1:0]i_source,       // 物理写仲裁来源编号
	input [31:0]i_epoch,                        // 物理写所属窗口序号
	input i_final,                              // 当前物理写是该字末片段
	input i_eot,                                // 当前字是该窗口末字
	input i_response,                           // 真实有序写响应有效
	input i_error,                              // 真实写响应错误状态
	output o_ready,                             // 响应标签队列可接受请求
	output [C_CHANNELS - 1:0]o_idle,            // 通道已接受字全部排空
	output [C_CHANNELS - 1:0]o_done,            // 窗口末片段成功提交脉冲
	output [C_CHANNELS - 1:0]o_error,           // 当前窗错误保持状态
	output [C_CHANNELS * 32 - 1:0]o_count,      // 按通道成功完整字数
	output [C_CHANNELS * 32 - 1:0]o_epoch       // 按通道当前窗口序号
);

	//---------------配置参数区域---------------//
	localparam POINTER_WIDTH = (C_DEPTH <= 2) ? 1 : $clog2(C_DEPTH); // 响应标签队列指针位宽

	//----------------寄存器信号----------------//
	reg [C_SOURCE_WIDTH - 1:0]reg_source_mem[0:C_DEPTH-1]; // 响应队列内来源标签
	reg [31:0]reg_epoch_mem[0:C_DEPTH-1];       // 响应队列内窗口标签
	reg reg_final_mem[0:C_DEPTH-1];             // 响应队列内字末片段标签
	reg reg_eot_mem[0:C_DEPTH-1];               // 响应队列内窗末字标签
	reg [POINTER_WIDTH - 1:0]reg_read_pointer = 0; // 最早在途写的标签位置
	reg [POINTER_WIDTH - 1:0]reg_write_pointer = 0; // 下个写响应标签入队位置
	reg [POINTER_WIDTH:0]reg_occupancy = 0;     // 已获准尚未响应的写笔数
	reg [31:0]reg_pending_words[0:C_CHANNELS-1]; // 各通道已接受未排空字数
	reg [31:0]reg_committed_words[0:C_CHANNELS-1]; // 各通道成功响应完整字数
	reg [31:0]reg_window_epoch[0:C_CHANNELS-1]; // 各通道当前有限窗口身份
	reg reg_fragment_error = 0;                 // 同一拆分字之前片段错误保持

	//-----------------其他信号-----------------//
	wire queued;                                // 响应队列当前非空
	wire matched;                               // 响应匹配队列或同拍写请求
	wire [C_SOURCE_WIDTH - 1:0]response_source; // 当前响应归属来源
	wire [31:0]response_epoch;                  // 当前响应归属窗口序号
	wire response_final;                        // 当前响应结束完整字
	wire response_eot;                          // 当前响应字携带窗口末字标记
	wire push;                                  // 需要保留到未来响应的获准写
	wire pop;                                   // 当前响应释放最早队列标签

	// Queue storage holds every granted physical fragment in response order.
	integer source_index;                       // 复位来源队列遍历下标
	integer epoch_index;                        // 复位窗口队列遍历下标
	integer final_index;                        // 复位片段队列遍历下标
	integer eot_index;                          // 复位末字队列遍历下标
	genvar channel;                             // 展开线性通道编号

	//-----------------输出信号-----------------//
	//用户接口
	reg [C_CHANNELS - 1:0]done_o = 0;           // 输出有限窗成功提交寄存器
	reg [C_CHANNELS - 1:0]error_o = 0;          // 输出有限窗故障保持寄存器

	//---------------其他信号连线---------------//
	//其他信号连线
	assign queued = reg_occupancy != 0;         // 响应队列当前非空
	assign matched = i_response && (queued || i_grant); // 响应匹配队列或同拍写请求
	assign response_source = queued ? reg_source_mem[reg_read_pointer] : i_source; // 当前响应归属来源
	assign response_epoch = queued ? reg_epoch_mem[reg_read_pointer] : i_epoch; // 当前响应归属窗口序号
	assign response_final = queued ? reg_final_mem[reg_read_pointer] : i_final; // 当前响应结束完整字
	assign response_eot = queued ? reg_eot_mem[reg_read_pointer] : i_eot; // 当前响应字携带窗口末字标记
	assign push = i_grant && !(i_response && !queued); // 需要保留到未来响应的获准写
	assign pop = i_response && queued;          // 当前响应释放最早队列标签

	//---------------输出信号连线---------------//
	//用户接口
	assign o_ready = reg_occupancy < C_DEPTH || (i_response && queued); // 响应标签队列可接受请求
	assign o_done = done_o;                     // 窗口末片段成功提交脉冲
	assign o_error = error_o;                   // 当前窗错误保持状态

	//-------------主要任务处理区域-------------//
	// 在系统时钟记录 reg_source_mem[source_index]，复位时丢弃旧窗口状态。
	always@(posedge i_clk or negedge i_rstn)begin
		if(i_rstn == 1'b0)begin
			for(source_index = 0; source_index < C_DEPTH; source_index = source_index + 1)begin
				reg_source_mem[source_index] <= 0; // 复位清除 reg_source_mem[source_index] 的历史状态
			end
		end else if(push == 1'b1)begin
			reg_source_mem[reg_write_pointer] <= i_source; // 在获准写同拍记录 reg_source_mem[reg_write_pointer] 的 i_source 标签
		end
	end

	// 在系统时钟记录 reg_epoch_mem[epoch_index]，复位时丢弃旧窗口状态。
	always@(posedge i_clk or negedge i_rstn)begin
		if(i_rstn == 1'b0)begin
			for(epoch_index = 0; epoch_index < C_DEPTH; epoch_index = epoch_index + 1)begin
				reg_epoch_mem[epoch_index] <= 0; // 复位清除 reg_epoch_mem[epoch_index] 的历史状态
			end
		end else if(push == 1'b1)begin
			reg_epoch_mem[reg_write_pointer] <= i_epoch; // 在获准写同拍记录 reg_epoch_mem[reg_write_pointer] 的 i_epoch 标签
		end
	end

	// 在系统时钟记录 reg_final_mem[final_index]，复位时丢弃旧窗口状态。
	always@(posedge i_clk or negedge i_rstn)begin
		if(i_rstn == 1'b0)begin
			for(final_index = 0; final_index < C_DEPTH; final_index = final_index + 1)begin
				reg_final_mem[final_index] <= 0; // 复位清除 reg_final_mem[final_index] 的历史状态
			end
		end else if(push == 1'b1)begin
			reg_final_mem[reg_write_pointer] <= i_final; // 在获准写同拍记录 reg_final_mem[reg_write_pointer] 的 i_final 标签
		end
	end

	// 在系统时钟记录 reg_eot_mem[eot_index]，复位时丢弃旧窗口状态。
	always@(posedge i_clk or negedge i_rstn)begin
		if(i_rstn == 1'b0)begin
			for(eot_index = 0; eot_index < C_DEPTH; eot_index = eot_index + 1)begin
				reg_eot_mem[eot_index] <= 0;    // 复位清除 reg_eot_mem[eot_index] 的历史状态
			end
		end else if(push == 1'b1)begin
			reg_eot_mem[reg_write_pointer] <= i_eot; // 在获准写同拍记录 reg_eot_mem[reg_write_pointer] 的 i_eot 标签
		end
	end

	// 在系统时钟记录 reg_read_pointer，复位时丢弃旧窗口状态。
	always@(posedge i_clk or negedge i_rstn)begin
		if(i_rstn == 1'b0)begin
			reg_read_pointer <= 0;              // 复位清除 reg_read_pointer 的历史状态
		end else if(pop == 1'b1)begin
			reg_read_pointer <= reg_read_pointer == C_DEPTH - 1 ? 0 : reg_read_pointer + 1'b1; // 本拍成功接受后推进 reg_read_pointer
		end
	end

	// 在系统时钟记录 reg_write_pointer，复位时丢弃旧窗口状态。
	always@(posedge i_clk or negedge i_rstn)begin
		if(i_rstn == 1'b0)begin
			reg_write_pointer <= 0;             // 复位清除 reg_write_pointer 的历史状态
		end else if(push == 1'b1)begin
			reg_write_pointer <= reg_write_pointer == C_DEPTH - 1 ? 0 : reg_write_pointer + 1'b1; // 本拍成功接受后推进 reg_write_pointer
		end
	end

	// 在系统时钟记录 reg_occupancy，复位时丢弃旧窗口状态。
	always@(posedge i_clk or negedge i_rstn)begin
		if(i_rstn == 1'b0)begin
			reg_occupancy <= 0;                 // 复位清除 reg_occupancy 的历史状态
		end else begin
			case({push, pop})
				2'b10:begin
					reg_occupancy <= reg_occupancy + 1'b1; // 本拍成功接受后推进 reg_occupancy
				end
				2'b01:begin
					reg_occupancy <= reg_occupancy - 1'b1; // 本拍排空后减少 reg_occupancy
				end
				default:begin
					reg_occupancy <= reg_occupancy; // 按本拍提交条件更新 reg_occupancy
				end
			endcase
		end
	end

	// 在系统时钟记录 reg_fragment_error，复位时丢弃旧窗口状态。
	always@(posedge i_clk or negedge i_rstn)begin
		if(i_rstn == 1'b0)begin
			reg_fragment_error <= 0;            // 复位清除 reg_fragment_error 的历史状态
		end else if(matched == 1'b1)begin
			if(response_final == 1'b1)begin
				reg_fragment_error <= 0;        // 复位清除 reg_fragment_error 的历史状态
			end else begin
				reg_fragment_error <= reg_fragment_error | i_error; // 按本拍提交条件更新 reg_fragment_error
			end
		end
	end

	//----------------生成块区域----------------//
	// 每个来源通道分别记录预算排空、成功字数与故障结果。
	generate
		for(channel = 0; channel < C_CHANNELS; channel = channel + 1)begin:channel_outputs
			wire retires;                       // 当前展开通道的 retires 提交条件
			wire channel_response;              // 当前展开通道的 channel_response 提交条件
			wire same_epoch;                    // 当前展开通道的 same_epoch 提交条件
			wire word_success;                  // 当前展开通道的 word_success 提交条件
			assign channel_response = matched && response_source == channel; // 根据响应归属确定 channel_response 的当前值
			assign same_epoch = response_epoch == reg_window_epoch[channel]; // 根据响应归属确定 same_epoch 的当前值
			assign word_success = channel_response && response_final && !i_error && !reg_fragment_error && same_epoch; // 根据响应归属确定 word_success 的当前值
			assign retires = i_stream_retire[channel] || (channel_response && response_final); // 根据响应归属确定 retires 的当前值
			assign o_idle[channel] = reg_pending_words[channel] == 0 && !i_accept[channel]; // 根据响应归属确定 o_idle[channel] 的当前值
			assign o_count[channel * 32 +: 32] = reg_committed_words[channel]; // 根据响应归属确定 o_count[channel * 32 +: 32] 的当前值
			assign o_epoch[channel * 32 +: 32] = reg_window_epoch[channel]; // 根据响应归属确定 o_epoch[channel * 32 +: 32] 的当前值
			// 在系统时钟记录 reg_window_epoch[channel]，复位时丢弃旧窗口状态。
			always@(posedge i_clk or negedge i_rstn)begin
				if(i_rstn == 1'b0)begin
					reg_window_epoch[channel] <= 0; // 复位清除 reg_window_epoch[channel] 的历史状态
				end else if(i_arm[channel])begin
					reg_window_epoch[channel] <= reg_window_epoch[channel] + 1'b1; // 本拍成功接受后推进 reg_window_epoch[channel]
				end
			end
			// 在系统时钟记录 reg_pending_words[channel]，复位时丢弃旧窗口状态。
			always@(posedge i_clk or negedge i_rstn)begin
				if(i_rstn == 1'b0)begin
					reg_pending_words[channel] <= 0; // 复位清除 reg_pending_words[channel] 的历史状态
				end else begin
					case({i_accept[channel], retires})
						2'b10:begin
							reg_pending_words[channel] <= reg_pending_words[channel] + 1'b1; // 本拍成功接受后推进 reg_pending_words[channel]
						end
						2'b01:begin
							if(reg_pending_words[channel] != 0)begin
								reg_pending_words[channel] <= reg_pending_words[channel] - 1'b1; // 本拍排空后减少 reg_pending_words[channel]
							end
						end
						default:begin
							reg_pending_words[channel] <= reg_pending_words[channel]; // 按本拍提交条件更新 reg_pending_words[channel]
						end
					endcase
				end
			end
			// 在系统时钟记录 reg_committed_words[channel]，复位时丢弃旧窗口状态。
			always@(posedge i_clk or negedge i_rstn)begin
				if(i_rstn == 1'b0)begin
					reg_committed_words[channel] <= 0; // 复位清除 reg_committed_words[channel] 的历史状态
				end else if(i_arm[channel])begin
					reg_committed_words[channel] <= 0; // 复位清除 reg_committed_words[channel] 的历史状态
				end else if(word_success)begin
					reg_committed_words[channel] <= reg_committed_words[channel] + 1'b1; // 本拍成功接受后推进 reg_committed_words[channel]
				end
			end
			// 在系统时钟记录 error_o[channel]，复位时丢弃旧窗口状态。
			always@(posedge i_clk or negedge i_rstn)begin
				if(i_rstn == 1'b0)begin
					error_o[channel] <= 0;      // 复位清除 error_o[channel] 的历史状态
				end else if(i_response == 1'b1 && matched == 1'b0 && i_managed[channel])begin
					error_o[channel] <= 1'b1;   // 保持 error_o[channel] 对应的失败原因
				end else if(channel_response && (i_error == 1'b1 || !same_epoch))begin
					error_o[channel] <= 1'b1;   // 保持 error_o[channel] 对应的失败原因
				end else if(retires && !i_accept[channel] && reg_pending_words[channel] == 0)begin
					error_o[channel] <= 1'b1;   // 保持 error_o[channel] 对应的失败原因
				end else if(i_arm[channel])begin
					error_o[channel] <= 0;      // 复位清除 error_o[channel] 的历史状态
				end
			end
			// 在系统时钟记录 done_o[channel]，复位时丢弃旧窗口状态。
			always@(posedge i_clk or negedge i_rstn)begin
				if(i_rstn == 1'b0)begin
					done_o[channel] <= 0;       // 复位清除 done_o[channel] 的历史状态
				end else begin
					done_o[channel] <= word_success && response_eot && !error_o[channel] && !i_cancel[channel] && i_managed[channel]; // 按本拍提交条件更新 done_o[channel]
				end
			end
		end
	endgenerate


endmodule
// SOC_CHANGE END F041_B001 | annotated lines 3-305
