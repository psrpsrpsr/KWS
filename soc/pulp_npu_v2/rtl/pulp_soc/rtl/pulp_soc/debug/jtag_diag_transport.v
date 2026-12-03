`timescale 1ns / 1ps

////////////////////////////////////English///////////////////////////////////////
// Company:         PULP SoC integration
// Engineer:        SoC debug integration
// Create Date:     2026/11/11 22:20:00
// Design Name:     PULP SoC JTAG diagnostics
// Module Name:     jtag_diag_transport
// Description:     description/jtag_diag_transport_Design.pdf
// Simulations:     testbench/vivado/2024.2/jtag_diag_transport
// Referrences:     V4-SOC-JTAG-DBG-R2
// Dependencies:    PULP TAP and SYS diagnostic controller
// Version:         V1.0
// Revision Date:   2026/11/11 22:20:00
// History:
// Time             Version     Revised by        Contents
// 2026/11/11       V1.0        SoC integration   Add retained diagnostic transport.
///////////////////////////////////Chinese////////////////////////////////////////
// 版权归属:        PULP SoC 集成
// 开发人员:        SoC 诊断集成
// 创建日期:        2026年11月11日
// 设计名称:        PULP SoC JTAG 诊断
// 模块名称:        jtag_diag_transport
// 模块说明:        Description/jtag_diag_transport_Design.pdf
// 仿真工程:        TestBench/Vivado/2024.2/jtag_diag_transport
// 参考资料:        SoC JTAG 诊断修改规范
// 依赖文件:        PULP TAP 和 SYS 诊断控制器
// 当前版本:        V1.0
// 修订日期:        2026年11月11日
// 修订历史:
// 时间             版本        修订人            修订内容
// 2026年11月11日   V1.0        SoC 集成          增加独立诊断传输。

module jtag_diag_transport #(
	parameter TIMEOUT_CYCLES = 1024  // 从请求提交到同步应答的 TCK 边沿数
) (
	input wire tck_i,                 // 诊断时钟由外部探针驱动
	input wire trst_ni,               // 复位扫描暂存和 INIT 引导请求
	input wire tlr_i,                 // TAP 处于 Test-Logic-Reset
	input wire diag_sel_i,            // 当前 IR 选中诊断数据寄存器
	input wire capture_dr_i,          // 捕获当前回读帧
	input wire shift_dr_i,            // 每个边沿移入及移出一位
	input wire update_dr_i,           // 完整扫描后提交输入帧
	input wire scan_in_i,             // 上游 DTM BYPASS 的串行输出
	input wire bus_reset_ni,          // 业务复位会使旧现场过期
	input wire [31:0] clock_status_i, // 静态选源状态，位间无需原子性
	input wire init_ack_i,            // SYS 已清理保留状态
	input wire ack_i,                 // SYS 响应数据保持稳定
	input wire [31:0] rsp_seq_i,      // SYS 应答对应的请求号
	input wire [7:0] rsp_status_i,    // 执行结果
	input wire [31:0] rsp_data_i,     // 标量回读数据
	input wire [2815:0] rsp_payload_i,// 原子缓存块，ACK 期间保持
	output wire scan_out_o,           // 诊断寄存器串行输出
	output wire init_req_o,           // 诊断初始化请求电平
	output wire req_o,                // 普通邮箱请求电平
	output wire [7:0] req_op_o,       // SYS 操作码
	output wire [31:0] req_seq_o,     // 本次已接受的单调递增序号
	output wire [31:0] req_addr_o,    // 地址或操作参数
	output wire [31:0] req_data_o,    // 待执行操作的数据
	output wire [7:0] req_attr_o      // SYS 命令属性
);

	localparam [15:0] C_MAGIC = 16'hd6a1;           // 请求与响应共用协议签名
	localparam [31:0] C_INIT_KEY = 32'h494e4954;    // 显式初始化确认值
	localparam [31:0] C_ID = 32'h534a4431;          // 诊断窗口身份标识
	localparam [31:0] C_CAPS = 32'h0000003f;        // 本地、缓存、总线和引导能力
	localparam [31:0] C_SCHEMA = 32'd1;            // 当前布局编号
	localparam [7:0] C_INIT = 8'h01;                // 初始化两个诊断时钟域
	localparam [7:0] C_LOCAL = 8'h02;               // 从 TCK 本地地址取字
	localparam [7:0] C_SNAPSHOT = 8'h10;            // 原子采集 SoC 快照
	localparam [7:0] C_TRACE_ARM = 8'h11;           // 开始收集 trace
	localparam [7:0] C_TRACE_FREEZE = 8'h12;        // 停止记录新事件
	localparam [7:0] C_TRACE_CLEAR = 8'h13;         // 清理 SYS 侧 trace
	localparam [7:0] C_TRACE_EXPORT = 8'h14;        // 转存冻结的 trace 块
	localparam [7:0] C_BUS_READ = 8'h20;            // 发起单字总线读
	localparam [7:0] C_BUS_WRITE = 8'h21;           // 发起有所有权保护的写
	localparam [7:0] C_OK = 8'd0;                   // 请求成功
	localparam [7:0] C_BUSY = 8'd1;                 // 命令处理中或邮箱未释放
	localparam [7:0] C_UNSUPPORTED = 8'd2;          // 未定义操作或本地索引
	localparam [7:0] C_BAD = 8'd3;                  // 帧内容或应答标识不符
	localparam [7:0] C_UNAVAILABLE = 8'd4;          // 目标域或缓存不可读
	localparam [7:0] C_TIMEOUT = 8'd5;              // TCK 等待达到预算
	localparam [7:0] C_RESET = 8'd6;                // 请求跨越业务复位
	localparam [7:0] C_STALE_SEQ = 8'd8;            // 请求号未越过已接收边界
	localparam [7:0] C_SCAN_LENGTH = 8'd129;        // 诊断 DR 加上游 BYPASS
	localparam [7:0] C_SCAN_OVERFLOW = 8'd130;      // 长帧计数饱和界限
	localparam [31:0] C_LAST_WAIT = TIMEOUT_CYCLES - 1; // 应答窗口的末计数值

	reg [127:0] reg_scan;               // 扫描输入与回读共享的移位暂存
	reg [7:0] cnt_scan;                 // 本次捕获之后的有效移位数
	reg [127:0] reg_local_reply;        // 下一次 Capture 优先读取的本地结果
	reg flag_local_reply;               // 本地结果仅占用一次 Capture
	reg [127:0] reg_command_reply;      // 轮询持续返回的 INIT 或 SYS 结果
	reg flag_initialized;               // 由显式 INIT 建立的 TCK 会话
	reg reg_init_req_o;                 // 可由 TRST 归零的引导握手请求
	reg flag_init_wait_clear;           // 已见 INIT ACK 高，等待 SYS 撤回
	reg flag_init_ready;                // 引导四相握手已闭合
	reg reg_req_o;                      // 普通邮箱请求直到看到 ACK 高才撤回
	reg [7:0] reg_req_op_o;             // 保持到下次准入的命令类型
	reg [31:0] reg_req_seq_o;           // 请求身份兼作去重序号下界
	reg [31:0] reg_req_addr_o;          // 邮箱占用时冻结的请求地址
	reg [31:0] reg_req_data_o;          // 等待目标域取走的写数据
	reg [7:0] reg_req_attr_o;           // 随整包传送的访问属性
	reg flag_slot;                      // 持有物理槽直到 ACK 下降
	reg flag_timed_out;                 // 超时响应已发布，等待排空
	reg flag_request_reset;             // 本次请求见过业务复位
	reg [31:0] cnt_wait;                // 请求尚未获得应答时的 TCK 计数
	reg [31:0] cnt_late;                // 已消费的超时迟到响应总数
	reg flag_snapshot_valid;            // 快照缓存已有完整内容
	reg flag_trace_valid;               // trace 缓存已完成整块复制
	reg flag_snapshot_stale;            // 已缓存快照早于最近业务复位
	reg flag_trace_stale;               // 已缓存 trace 早于最近业务复位
	reg [31:0] reg_snapshot_words [0:15]; // 独立读取的快照字
	reg [31:0] reg_trace_words [0:87];   // 已搬入 TCK 的 trace 头和记录字
	(* ASYNC_REG = "TRUE" *) reg reg_init_ack_meta; // INIT ACK 第一级采样
	(* ASYNC_REG = "TRUE" *) reg reg_init_ack_sync; // INIT ACK 稳定观察点
	(* ASYNC_REG = "TRUE" *) reg reg_ack_meta;      // SYS ACK 第一级采样
	(* ASYNC_REG = "TRUE" *) reg reg_ack_sync;      // 数据采样前的应答确认
	reg [1:0] reg_init_mask_q;                      // 引导后屏蔽旧同步历史，位于两级同步器之后
	(* ASYNC_REG = "TRUE" *) reg reg_reset_meta;    // 捕获 TCK 停顿期间的复位
	(* ASYNC_REG = "TRUE" *) reg reg_reset_release; // 业务复位同步释放
	(* ASYNC_REG = "TRUE" *) reg [31:0] reg_clock_meta; // 选源静态位的跨域输入
	(* ASYNC_REG = "TRUE" *) reg [31:0] reg_clock_status; // 诊断读取时使用的选源状态

	wire flag_capture;                  // 选中的诊断 DR 捕获
	wire flag_shift;                    // 诊断扫描移位使能
	wire flag_update;                   // 长度正确的诊断更新
	wire [7:0] enc_op;                  // 移入帧的操作码
	wire [7:0] enc_attr;                // 移入帧的属性字段
	wire [31:0] enc_seq;                // 移入帧的请求号
	wire [31:0] enc_addr;               // 移入帧的地址
	wire [31:0] enc_data;               // 移入帧的有效数据
	wire flag_nop;                      // 全零移入用于轮询
	wire flag_magic;                    // 输入帧签名有效
	wire flag_init_frame;               // 当前完整帧请求初始化
	wire flag_init_key;                 // INIT 确认值与保留字段正确
	wire flag_do_init;                  // 业务复位下接受 INIT
	wire flag_do_local;                 // 当前帧要求读本地寄存器
	wire flag_sys_op;                   // 操作码属于 SYS 邮箱
	wire flag_seq_fresh;                // 允许提交的单调请求号
	wire flag_can_launch;               // 邮箱物理槽可分配
	wire flag_launch;                   // 完成校验并进入普通邮箱
	wire flag_receive;                  // 本次 ACK 高相的唯一消费边沿
	wire flag_rsp_seq_match;            // 返回的序号对应本请求
	wire flag_rsp_reset;                // SYS 或 TCK 观察到事务复位
	wire flag_rsp_ok;                   // 允许提交缓存的应答
	wire flag_copy_allowed;             // 尚未超时且已匹配应答
	wire flag_copy_snapshot;            // 快照银行原子提交脉冲
	wire flag_copy_trace;               // trace 银行原子提交脉冲
	wire flag_stale;                    // 任一有效缓存已过期
	wire [31:0] enc_status;             // 本地状态字
	wire flag_read_snapshot;            // 本地索引位于快照范围
	wire flag_read_trace;               // 本地索引位于 trace 范围
	wire [31:0] enc_snapshot_word;     // 选中的快照读字
	wire [31:0] enc_trace_word;        // 选中的 trace 读字
	reg [7:0] enc_local_code;           // 本地操作的状态码
	reg [31:0] enc_local_data;         // 本地读的单字返回值
	genvar gen_word;                    // 展开并行缓存写入的字编号

	assign flag_capture = diag_sel_i & capture_dr_i;             // 仅捕获选中的 DR
	assign flag_shift = diag_sel_i & shift_dr_i;                 // 其余 IR 不移诊断缓存
	assign flag_update = diag_sel_i & update_dr_i & (cnt_scan == C_SCAN_LENGTH); // 拒绝短帧和长帧
	assign enc_op = reg_scan[111:104];                           // 提取命令字段
	assign enc_attr = reg_scan[103:96];                          // 提取保留位与总线属性
	assign enc_seq = reg_scan[95:64];                            // 提取会话序号
	assign enc_addr = reg_scan[63:32];                           // 提取地址或参数
	assign enc_data = reg_scan[31:0];                            // 提取数据字
	assign flag_nop = (reg_scan == 128'd0);                      // 纯轮询不写任何响应
	assign flag_magic = (reg_scan[127:112] == C_MAGIC);          // 帧协议签名检查
	assign flag_init_frame = flag_magic & (enc_op == C_INIT);    // 识别引导操作
	assign flag_init_key = (enc_data == C_INIT_KEY) & ({enc_addr, enc_attr} == 40'd0); // 验证 INIT 内容
	assign flag_do_init = flag_update & flag_init_frame & flag_init_key & ~bus_reset_ni; // 业务复位才可重建诊断会话
	assign flag_do_local = (enc_op == C_LOCAL) & (enc_attr == 8'd0); // 本地读不使用属性
	assign flag_sys_op = ((enc_op >= C_SNAPSHOT) & (enc_op <= C_TRACE_EXPORT)) |
						 (enc_op == C_BUS_READ) | (enc_op == C_BUS_WRITE); // 可由 SYS 执行的操作
	assign flag_seq_fresh = (enc_seq > reg_req_seq_o);           // INIT 后序号从非零开始
	assign flag_can_launch = flag_init_ready & ~flag_slot & reg_reset_release; // 释放且可用的 SYS 邮箱
	assign flag_launch = flag_update & flag_magic & flag_sys_op &
						 flag_seq_fresh & flag_can_launch;       // 用完整合法请求分配邮箱
	assign flag_receive = flag_slot & reg_req_o & (reg_ack_sync & reg_init_mask_q[1]); // ACK 第一次为高时消费
	assign flag_rsp_seq_match = (rsp_seq_i == reg_req_seq_o);     // 校验返回身份
	assign flag_rsp_reset = flag_request_reset | ~reg_reset_release | (rsp_status_i == C_RESET); // 拒绝跨复位新鲜度
	assign flag_rsp_ok = (rsp_status_i == C_OK) & ~flag_rsp_reset; // 成功且未发生复位
	assign flag_copy_allowed = flag_receive & ~flag_timed_out & flag_rsp_seq_match; // 迟到数据仅排空
	assign flag_copy_snapshot = flag_copy_allowed & flag_rsp_ok & (reg_req_op_o == C_SNAPSHOT); // 快照整块锁存
	assign flag_copy_trace = flag_copy_allowed & flag_rsp_ok & (reg_req_op_o == C_TRACE_EXPORT); // 导出整块锁存
	assign flag_stale = flag_snapshot_stale | flag_trace_stale;  // 汇总可见的过期状态
	assign enc_status = {25'd0, flag_stale, flag_trace_valid, flag_snapshot_valid,
						 flag_timed_out, flag_slot, flag_init_ready, flag_initialized}; // 本地状态布局
	assign flag_read_snapshot = (enc_addr[31:4] == 28'h10);      // 匹配十六个快照字
	assign flag_read_trace = (enc_addr[31:7] == 25'd4) & (enc_addr[6:0] < 7'd88); // 匹配 trace 导出窗口
	assign enc_snapshot_word = reg_snapshot_words[enc_addr[3:0]]; // 对齐快照字读
	assign enc_trace_word = reg_trace_words[enc_addr[6:0]];       // 对齐 trace 字读

	assign scan_out_o = reg_scan[0];                             // 低位先出
	assign init_req_o = reg_init_req_o;                          // 引导请求电平桥接
	assign req_o = reg_req_o;                                    // 普通请求电平桥接
	assign req_op_o = reg_req_op_o;                              // 保持操作码至 SYS 端
	assign req_seq_o = reg_req_seq_o;                            // 对外提供请求序号
	assign req_addr_o = reg_req_addr_o;                          // 对外提供持有地址
	assign req_data_o = reg_req_data_o;                          // 对外提供保持数据字
	assign req_attr_o = reg_req_attr_o;                          // 对外提供持有属性

	// 业务复位只影响观测链，不清除任何已提交的诊断银行。
	always @(posedge tck_i or negedge bus_reset_ni) begin
		if (!bus_reset_ni) begin
			reg_reset_meta <= 1'b0;
			reg_reset_release <= 1'b0;
		end else begin
			reg_reset_meta <= 1'b1;
			reg_reset_release <= reg_reset_meta;
		end
	end

	// B-03c: Pure 2-FF synchronizers without synchronous clear before stage-1 D.
	// Post-sync masking (reg_init_mask_q) discards stale pre-INIT history cleanly.
	always @(posedge tck_i or negedge trst_ni) begin
		if (!trst_ni) begin
			reg_init_ack_meta <= 1'b0;
			reg_init_ack_sync <= 1'b0;
			reg_ack_meta <= 1'b0;
			reg_ack_sync <= 1'b0;
			reg_clock_meta <= 32'd0;
			reg_clock_status <= 32'd0;
		end else begin
			reg_init_ack_meta <= init_ack_i;
			reg_init_ack_sync <= reg_init_ack_meta;
			reg_ack_meta <= ack_i;
			reg_ack_sync <= reg_ack_meta;
			reg_clock_meta <= clock_status_i;
			reg_clock_status <= reg_clock_meta;
		end
	end

	always @(posedge tck_i or negedge trst_ni) begin
		if (!trst_ni)
			reg_init_mask_q <= 2'b00;
		else if (flag_do_init)
			reg_init_mask_q <= 2'b00;
		else
			reg_init_mask_q <= {reg_init_mask_q[0], 1'b1};
	end

	// 长度饱和避免超长扫描绕回有效帧数。
	always @(posedge tck_i or negedge trst_ni) begin
		if (!trst_ni) begin
			reg_scan <= 128'd0;
			cnt_scan <= 8'd0;
		end else if (tlr_i) begin
			reg_scan <= 128'd0;
			cnt_scan <= 8'd0;
		end else if (flag_capture) begin
			reg_scan <= flag_local_reply ? reg_local_reply : reg_command_reply;
			cnt_scan <= 8'd0;
		end else if (flag_shift) begin
			reg_scan <= {scan_in_i, reg_scan[127:1]};
			if (cnt_scan != C_SCAN_OVERFLOW)
				cnt_scan <= cnt_scan + 8'd1;
		end else if (update_dr_i) begin
			cnt_scan <= 8'd0;
		end
	end

	// 本地读和准入拒绝优先供一次 Capture，不覆盖命令结果。
	always @(posedge tck_i or negedge trst_ni) begin
		if (!trst_ni) begin
			flag_local_reply <= 1'b0;
			reg_local_reply <= 128'd0;
		end else if (tlr_i || flag_capture || flag_do_init) begin
			flag_local_reply <= 1'b0;
		end else if (flag_update && !flag_nop && !flag_launch) begin
			flag_local_reply <= 1'b1;
			reg_local_reply <= {C_MAGIC, enc_op, enc_local_code, enc_seq, enc_addr, enc_local_data};
		end
	end

	// 本地窗口用返回码区分保留地址与尚未提交的缓存。
	always @(*) begin
		enc_local_code = C_UNSUPPORTED;
		enc_local_data = 32'd0;
		if (!flag_magic) begin
			enc_local_code = C_BAD;
		end else if (flag_init_frame) begin
			enc_local_code = flag_init_key ? C_UNAVAILABLE : C_BAD;
		end else if (flag_do_local) begin
			enc_local_code = C_OK;
			case (enc_addr)
				32'd0: enc_local_data = C_ID;
				32'd1: enc_local_data = C_CAPS;
				32'd2: enc_local_data = C_SCHEMA;
				32'd3: enc_local_data = enc_status;
				32'd4: enc_local_data = reg_clock_status;
				32'd5: enc_local_data = reg_req_seq_o;
				32'd6: enc_local_data = cnt_late;
				32'd7: enc_local_data = TIMEOUT_CYCLES;
				default: begin
					if (flag_read_snapshot) begin
						if (flag_snapshot_valid)
							enc_local_data = enc_snapshot_word;
						else
							enc_local_code = C_UNAVAILABLE;
					end else if (flag_read_trace) begin
						if (flag_trace_valid)
							enc_local_data = enc_trace_word;
						else
							enc_local_code = C_UNAVAILABLE;
					end else begin
						enc_local_code = C_UNSUPPORTED;
					end
				end
			endcase
		end else if (enc_op == C_LOCAL) begin
			enc_local_code = C_BAD;
		end else if (flag_sys_op) begin
			if (!flag_seq_fresh)
				enc_local_code = C_STALE_SEQ;
			else if (flag_slot)
				enc_local_code = C_BUSY;
			else
				enc_local_code = C_UNAVAILABLE;
		end
	end

	// TRST 只为首次 INIT 握手提供确定的请求电平。
	always @(posedge tck_i or negedge trst_ni) begin
		if (!trst_ni)
			reg_init_req_o <= 1'b0;
		else if (flag_do_init)
			reg_init_req_o <= 1'b1;
		else if (reg_init_ack_sync && reg_init_mask_q[1])
			reg_init_req_o <= 1'b0;
	end

	// 请求、终态响应与去重边界的寿命独立于 TAP。
	always @(posedge tck_i) begin
		if (flag_do_init) begin
			flag_initialized <= 1'b1;
			flag_init_ready <= 1'b0;
			flag_init_wait_clear <= 1'b0;
			reg_command_reply <= {C_MAGIC, C_INIT, C_BUSY, enc_seq, enc_addr, 32'd0};
			reg_req_o <= 1'b0;
			reg_req_op_o <= 8'd0;
			reg_req_seq_o <= 32'd0;
			reg_req_addr_o <= 32'd0;
			reg_req_data_o <= 32'd0;
			reg_req_attr_o <= 8'd0;
			flag_slot <= 1'b0;
			flag_timed_out <= 1'b0;
			flag_request_reset <= 1'b0;
			cnt_wait <= 32'd0;
			cnt_late <= 32'd0;
		end else begin
			if (reg_init_req_o && reg_init_ack_sync && reg_init_mask_q[1])
				flag_init_wait_clear <= 1'b1;
			else if (flag_init_wait_clear && !(reg_init_ack_sync && reg_init_mask_q[1])) begin
				flag_init_wait_clear <= 1'b0;
				flag_init_ready <= 1'b1;
				reg_command_reply[103:96] <= C_OK;
			end

			if (flag_launch) begin
				reg_req_o <= 1'b1;
				reg_req_op_o <= enc_op;
				reg_req_seq_o <= enc_seq;
				reg_req_addr_o <= enc_addr;
				reg_req_data_o <= enc_data;
				reg_req_attr_o <= enc_attr;
				flag_slot <= 1'b1;
				flag_timed_out <= 1'b0;
				flag_request_reset <= 1'b0;
				cnt_wait <= 32'd0;
				reg_command_reply <= {C_MAGIC, enc_op, C_BUSY, enc_seq, enc_addr, 32'd0};
			end else if (flag_slot) begin
				if (!reg_reset_release)
					flag_request_reset <= 1'b1;

				if (flag_receive) begin
					reg_req_o <= 1'b0;
					if (flag_timed_out) begin
						cnt_late <= cnt_late + 32'd1;
					end else if (!flag_rsp_seq_match) begin
						reg_command_reply[103:96] <= C_BAD;
					end else if (flag_rsp_reset) begin
						reg_command_reply[103:96] <= C_RESET;
					end else begin
						reg_command_reply[103:96] <= rsp_status_i;
						reg_command_reply[31:0] <= rsp_data_i;
					end
				end else if (!reg_req_o) begin
					if (!reg_ack_sync)
						flag_slot <= 1'b0;
				end else if (!flag_timed_out) begin
					if (cnt_wait == C_LAST_WAIT) begin
						flag_timed_out <= 1'b1;
						reg_command_reply[103:96] <= C_TIMEOUT;
					end else begin
						cnt_wait <= cnt_wait + 32'd1;
					end
				end
			end
		end
	end

	// 各缓存的有效性与数据同边沿提交，过期位在后续替换时清除。
	always @(posedge tck_i) begin
		if (flag_do_init) begin
			flag_snapshot_valid <= 1'b0;
			flag_trace_valid <= 1'b0;
			flag_snapshot_stale <= 1'b0;
			flag_trace_stale <= 1'b0;
		end else begin
			if (flag_copy_snapshot) begin
				flag_snapshot_valid <= 1'b1;
				flag_snapshot_stale <= 1'b0;
			end else if (!reg_reset_release || (flag_receive && flag_rsp_reset)) begin
				flag_snapshot_stale <= flag_snapshot_valid;
			end

			if (flag_copy_trace) begin
				flag_trace_valid <= 1'b1;
				flag_trace_stale <= 1'b0;
			end else if (!reg_reset_release || (flag_receive && flag_rsp_reset)) begin
				flag_trace_stale <= flag_trace_valid;
			end
		end
	end

	generate
		for (gen_word = 0; gen_word < 16; gen_word = gen_word + 1) begin : gen_snapshot_word
			// 只在完成应答时更新对应快照字。
			always @(posedge tck_i) begin
				if (flag_copy_snapshot) begin
					reg_snapshot_words[gen_word] <= rsp_payload_i[gen_word * 32 +: 32];
				end
			end
		end
		for (gen_word = 0; gen_word < 88; gen_word = gen_word + 1) begin : gen_trace_word
			// 全部导出字在同一边沿从固定 SYS 读出块复制。
			always @(posedge tck_i) begin
				if (flag_copy_trace) begin
					reg_trace_words[gen_word] <= rsp_payload_i[gen_word * 32 +: 32];
				end
			end
		end
	endgenerate

endmodule
