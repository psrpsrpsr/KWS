`timescale 1ns / 1ps

// Copyright 2026
// SYS diagnostic mailbox, snapshot, trace, and debug bus executor.
// SYS 诊断邮箱、快照、事件缓冲和总线执行器。
module soc_debug_controller #(
	parameter BUS_GRANT_TIMEOUT = 256
) (
	input  wire          clk_i,
	input  wire          bus_reset_ni,
	input  wire          trst_ni,
	input  wire          init_req_i,
	input  wire          req_i,
	input  wire [7:0]    req_op_i,
	input  wire [31:0]   req_seq_i,
	input  wire [31:0]   req_addr_i,
	input  wire [31:0]   req_data_i,
	input  wire [7:0]    req_attr_i,
	output wire          init_ack_o,
	output wire          ack_o,
	output wire [31:0]   rsp_seq_o,
	output wire [7:0]    rsp_status_o,
	output wire [31:0]   rsp_data_o,
	output wire [2815:0] rsp_payload_o,
	input  wire [127:0]  soc_status_i,
	input  wire [127:0]  soc_valid_i,
	input  wire          per_ready_i,
	input  wire          npu_busy_i,
	output wire          tcdm_req_o,
	output wire [31:0]   tcdm_add_o,
	output wire          tcdm_wen_o,
	output wire [31:0]   tcdm_wdata_o,
	output wire [3:0]    tcdm_be_o,
	input  wire          tcdm_gnt_i,
	input  wire          tcdm_r_valid_i,
	input  wire [31:0]   tcdm_r_data_i,
	input  wire          tcdm_r_error_i
);
	localparam [7:0] OP_SNAPSHOT = 8'h10;
	localparam [7:0] OP_TRACE_ARM = 8'h11;
	localparam [7:0] OP_TRACE_FREEZE = 8'h12;
	localparam [7:0] OP_TRACE_CLEAR = 8'h13;
	localparam [7:0] OP_TRACE_EXPORT = 8'h14;
	localparam [7:0] OP_BUS_READ = 8'h20;
	localparam [7:0] OP_BUS_WRITE = 8'h21;

	localparam [7:0] RESULT_OK = 8'd0;
	localparam [7:0] RESULT_UNSUPPORTED = 8'd2;
	localparam [7:0] RESULT_BAD_ARG = 8'd3;
	localparam [7:0] RESULT_UNAVAILABLE = 8'd4;
	localparam [7:0] RESULT_TIMEOUT = 8'd5;
	localparam [7:0] RESULT_RESET = 8'd6;
	localparam [7:0] RESULT_DENIED = 8'd7;
	localparam [7:0] RESULT_STALE_SEQ = 8'd8;
	localparam [7:0] RESULT_BUS_ERROR = 8'd9;

	localparam [2:0] ST_IDLE = 3'd0;
	localparam [2:0] ST_EXECUTE = 3'd1;
	localparam [2:0] ST_GRANT = 3'd2;
	localparam [2:0] ST_RESPONSE = 3'd3;
	localparam [2:0] ST_ACK = 3'd4;

	(* ASYNC_REG = "TRUE" *) reg [1:0] init_req_sync;
	(* ASYNC_REG = "TRUE" *) reg [1:0] req_sync;
	(* ASYNC_REG = "TRUE" *) reg [4:0] reset_release_pipe;
	(* ASYNC_REG = "TRUE" *) reg [1:0] trst_sync_q;
	reg init_ack;
	reg ack;
	reg [2:0] state_current;
	reg [2:0] state_next;
	reg [7:0] command_op;
	reg [31:0] command_seq;
	reg [31:0] command_addr;
	reg [31:0] command_data;
	reg [7:0] command_attr;
	reg [31:0] last_seq;
	reg [31:0] response_seq;
	reg [7:0] response_status;
	reg [31:0] response_data;
	reg [2815:0] response_payload;
	reg [31:0] grant_cycles;

	reg reset_seen;
	reg [31:0] epoch;
	reg [31:0] timestamp;
	reg [31:0] last_bus_address;
	reg last_bus_read;
	reg last_bus_error;
	reg last_bus_completed;
	reg last_bus_valid;
	reg [31:0] last_bus_wait;

	reg trace_armed;
	reg trace_overwrite;
	reg [3:0] trace_filter;
	reg [4:0] trace_count;
	reg [3:0] trace_head;
	reg [31:0] event_seq;
	reg [31:0] drop_count;
	reg trace_trigger_valid;
	reg [3:0] trace_trigger_index;
	reg [159:0] trace_records [0:15];
	reg [127:0] previous_status;
	reg previous_status_valid;

	wire init_active;
	wire take_request;
	wire execute_command;
	wire sequence_valid;
	wire bus_command;
	wire bus_read;
	wire bus_attr_valid;
	wire bus_aligned;
	wire bus_allowed;
	wire bus_per_unavailable;
	wire bus_granted;
	wire bus_answered;
	wire busy_write;
	wire bus_issue_allowed;
	wire grant_expired;
	wire new_reset;
	wire reset_pending;
	wire trace_arm;
	wire trace_clear;
	wire trace_freeze;
	wire trace_export;
	wire snapshot;
	wire trace_full;
	wire [127:0] status_changed;
	wire [3:0] status_events;
	wire [3:0] trace_events;
	wire [2:0] status_event_count;
	wire [2:0] bus_event_count;
	wire [2:0] event_count;
	wire trace_event_valid;
	wire trace_event_error;
	wire status_fault;
	wire resource_fault;
	wire trace_store;
	wire trace_loss;
	wire [31:0] drop_increment;
	wire [31:0] trace_meta;
	wire [31:0] trace_argument;
	wire [31:0] bus_meta;
	wire [511:0] snapshot_payload;
	wire [2815:0] trace_payload;
	reg [7:0] execute_status;
	reg [7:0] event_code;
	reg [7:0] event_source;
	reg [31:0] event_argument;

	assign init_active = trst_sync_q[1] && init_req_sync[1];
	assign init_ack_o = init_ack;
	assign ack_o = ack;
	assign rsp_seq_o = response_seq;
	assign rsp_status_o = response_status;
	assign rsp_data_o = response_data;
	assign rsp_payload_o = response_payload;

	assign take_request = (state_current == ST_IDLE) && req_sync[1];
	assign execute_command = state_current == ST_EXECUTE;
	assign sequence_valid = command_seq > last_seq;
	assign bus_read = command_op == OP_BUS_READ;
	assign bus_command = bus_read || (command_op == OP_BUS_WRITE);
	assign bus_attr_valid = bus_read ? command_attr == 8'd0 : command_attr == 8'd1;
	assign bus_aligned = command_addr[1:0] == 2'b00;
	// Restrict the diagnostic engine to the concrete SoC apertures.
	// 下游仍保留资源权限检查及外设响应。
	assign bus_allowed = ((command_addr >= 32'h1c000000) && (command_addr < 32'h1c090000)) ||
						 ((command_addr >= 32'h1a000000) && (command_addr < 32'h1a040000) && bus_read) ||
						 (command_addr[31:12] == 20'h10000) ||
						 ((command_addr[31:16] == 16'h1a10) &&
						  ((command_addr[15:12] >= 4'h1 && command_addr[15:12] <= 4'h7) ||
						   (command_addr[15:12] >= 4'h9 && command_addr[15:12] <= 4'hc))) ||
						 (command_addr[31:16] == 16'h1a11) ||
						 ((command_addr[31:16] == 16'h1a12) && (command_addr[15:12] <= 4'h1));
	// The shared ingress guard checks the physical PER dependency again.
	assign bus_per_unavailable = (command_addr[31:12] == 20'h1a102) && !per_ready_i;
	assign busy_write = !bus_read && npu_busy_i;
	// INIT is already high before business reset can release at cold start.
	// 该握手电平持续到 SYS 初始化完成，阻止上电未定义状态发起请求。
	assign bus_issue_allowed = !reset_pending && !init_req_i;
	assign tcdm_req_o = (state_current == ST_GRANT) && bus_issue_allowed && !busy_write;
	assign tcdm_add_o = command_addr;
	assign tcdm_wen_o = bus_read;
	assign tcdm_wdata_o = command_data;
	assign tcdm_be_o = 4'hf;
	assign bus_granted = tcdm_req_o && tcdm_gnt_i;
	assign bus_answered = tcdm_r_valid_i && ((state_current == ST_RESPONSE) || bus_granted);
	assign grant_expired = grant_cycles == (BUS_GRANT_TIMEOUT - 1);
	assign reset_pending = !reset_release_pipe[4];
	assign new_reset = reset_pending && !reset_seen;

	assign trace_arm = execute_command && (execute_status == RESULT_OK) && (command_op == OP_TRACE_ARM);
	assign trace_clear = execute_command && (execute_status == RESULT_OK) && (command_op == OP_TRACE_CLEAR);
	assign trace_freeze = execute_command && (execute_status == RESULT_OK) && (command_op == OP_TRACE_FREEZE);
	assign trace_export = execute_command && (execute_status == RESULT_OK) && (command_op == OP_TRACE_EXPORT);
	assign snapshot = execute_command && (execute_status == RESULT_OK) && (command_op == OP_SNAPSHOT);
	assign bus_meta = {28'b0, last_bus_valid, last_bus_completed, last_bus_error, last_bus_read};
	assign snapshot_payload = {32'b0, last_bus_wait, bus_meta, last_bus_address,
							   soc_valid_i, soc_status_i, command_seq, timestamp, epoch, 32'd1};

	assign trace_full = trace_count == 5'd16;
	assign status_changed = (soc_status_i ^ previous_status) & soc_valid_i;
	assign status_events[0] = |status_changed[31:0];
	assign status_events[1] = |status_changed[63:32];
	assign status_events[2] = |status_changed[95:64];
	assign status_events[3] = |status_changed[127:96];
	assign trace_events[0] = (|status_events) && previous_status_valid && trace_filter[0];
	assign trace_events[1] = bus_granted && trace_filter[1];
	assign trace_events[2] = bus_answered && trace_filter[2];
	assign status_fault = previous_status_valid &&
						 (|(status_changed & soc_status_i & 128'h0000ffff_00000000_00000000_00090000));
	assign resource_fault = |(status_changed[111:96] & soc_status_i[111:96]);
	assign trace_events[3] = (new_reset || status_fault || (bus_answered && tcdm_r_error_i)) && trace_filter[3];
	assign status_event_count = {2'b0, status_events[0]} + {2'b0, status_events[1]} +
								{2'b0, status_events[2]} + {2'b0, status_events[3]};
	assign bus_event_count = {2'b0, trace_events[1]} + {2'b0, trace_events[2]} + {2'b0, trace_events[3]};
	assign event_count = bus_event_count + (trace_events[0] ? status_event_count : 3'd0);
	assign trace_event_valid = trace_armed && (|trace_events) && !trace_export && !trace_freeze;
	assign trace_event_error = trace_events[3];
	assign trace_store = trace_event_valid && (!trace_full || trace_overwrite);
	assign trace_loss = trace_event_valid && trace_full;
	assign drop_increment = {29'b0, event_count} - {31'b0, trace_event_valid} + {31'b0, trace_loss};
	assign trace_meta = {event_argument[15:0], event_source, event_code};
	assign trace_argument = event_argument;
	assign trace_payload[255:0] = {22'b0, trace_filter, 4'b0, trace_overwrite, 1'b0,
									27'b0, trace_trigger_valid, trace_trigger_index,
									drop_count, event_seq, 28'b0, trace_head,
									27'b0, trace_count, epoch, 32'd1};
	genvar record_index;
	generate
		for (record_index = 0; record_index < 16; record_index = record_index + 1) begin : gen_trace_export
			assign trace_payload[256 + record_index*160 +: 160] = trace_records[record_index];
		end
	endgenerate

	// B-03a: Synchronize TRST release into clk_i (soc_clk_i) before enabling
	// the bootstrap handshake; avoid direct async reset release on clk_i flops.
	always @(posedge clk_i or negedge trst_ni) begin
		if (!trst_ni)
			trst_sync_q <= 2'b00;
		else
			trst_sync_q <= {trst_sync_q[0], 1'b1};
	end

	// Pure 2-FF synchronizer (no combinational mux/clear before first stage).
	always @(posedge clk_i or negedge trst_ni) begin
		if (!trst_ni)
			init_req_sync <= 2'b00;
		else
			init_req_sync <= {init_req_sync[0], init_req_i};
	end

	always @(posedge clk_i or negedge bus_reset_ni) begin
		if (!bus_reset_ni)
			init_ack <= 1'b0;
		else
			init_ack <= init_active;
	end

	// Pure 2-FF synchronizer for req_i (no sync-clear gate before first stage).
	always @(posedge clk_i or negedge bus_reset_ni) begin
		if (!bus_reset_ni)
			req_sync <= 2'b00;
		else
			req_sync <= {req_sync[0], req_i};
	end

	// Catch a reset without SYS edges and hold it through mailbox ingress.
	// 观察窗口覆盖请求同步、锁存和执行，业务现场保留。
	always @(posedge clk_i or negedge bus_reset_ni) begin
		if (!bus_reset_ni)
			reset_release_pipe <= 5'b00000;
		else
			reset_release_pipe <= {reset_release_pipe[3:0], 1'b1};
	end

	always @(*) begin
		execute_status = RESULT_OK;
		if (reset_pending)
			execute_status = RESULT_RESET;
		else if (!sequence_valid)
			execute_status = RESULT_STALE_SEQ;
		else if (bus_command) begin
			if (!bus_aligned)
				execute_status = RESULT_BAD_ARG;
			else if (!bus_attr_valid || !bus_allowed || (!bus_read && npu_busy_i))
				execute_status = RESULT_DENIED;
			else if (bus_per_unavailable)
				execute_status = RESULT_UNAVAILABLE;
		end else if (command_attr != 8'd0)
			execute_status = RESULT_BAD_ARG;
		else begin
			case (command_op)
				OP_SNAPSHOT, OP_TRACE_FREEZE, OP_TRACE_CLEAR, OP_TRACE_EXPORT: begin
					if (command_addr != 32'd0 || command_data != 32'd0)
						execute_status = RESULT_BAD_ARG;
				end
				OP_TRACE_ARM: begin
					if (command_addr[31:1] != 31'd0 || command_data[31:4] != 28'd0)
						execute_status = RESULT_BAD_ARG;
				end
				default: execute_status = RESULT_UNSUPPORTED;
			endcase
		end
	end

	always @(*) begin
		state_next = state_current;
		case (state_current)
			ST_IDLE: if (take_request) state_next = ST_EXECUTE;
			ST_EXECUTE: begin
				if (bus_command && execute_status == RESULT_OK)
					state_next = ST_GRANT;
				else
					state_next = ST_ACK;
			end
			ST_GRANT: begin
				if (reset_pending || busy_write || bus_answered)
					state_next = ST_ACK;
				else if (bus_granted)
					state_next = ST_RESPONSE;
				else if (grant_expired)
					state_next = ST_ACK;
			end
			ST_RESPONSE: if (reset_pending || bus_answered) state_next = ST_ACK;
			ST_ACK: if (!req_sync[1]) state_next = ST_IDLE;
			default: state_next = ST_IDLE;
		endcase
	end

	always @(posedge clk_i) begin
		if (init_active)
			state_current <= ST_IDLE;
		else
			state_current <= state_next;
	end

	always @(posedge clk_i) begin
		if (init_active) begin
			ack <= 1'b0;
			command_op <= 8'd0;
			command_seq <= 32'd0;
			command_addr <= 32'd0;
			command_data <= 32'd0;
			command_attr <= 8'd0;
			last_seq <= 32'd0;
			response_seq <= 32'd0;
			response_status <= RESULT_OK;
			response_data <= 32'd0;
			response_payload <= 2816'd0;
			grant_cycles <= 32'd0;
		end else begin
			if (take_request) begin
				command_op <= req_op_i;
				command_seq <= req_seq_i;
				command_addr <= req_addr_i;
				command_data <= req_data_i;
				command_attr <= req_attr_i;
			end
			if (execute_command) begin
				if (sequence_valid)
					last_seq <= command_seq;
				response_seq <= command_seq;
				response_status <= execute_status;
				response_data <= 32'd0;
				grant_cycles <= 32'd0;
				if (snapshot)
					response_payload <= {2304'd0, snapshot_payload};
				if (trace_export)
					response_payload <= trace_payload;
			end
			if (state_current == ST_GRANT)
				grant_cycles <= grant_cycles + 32'd1;
			if ((state_current == ST_GRANT) || (state_current == ST_RESPONSE)) begin
				if (reset_pending)
					response_status <= RESULT_RESET;
				else if ((state_current == ST_GRANT) && busy_write)
					response_status <= RESULT_DENIED;
				else if (bus_answered) begin
					response_status <= tcdm_r_error_i ? RESULT_BUS_ERROR : RESULT_OK;
					response_data <= tcdm_r_data_i;
				end else if (!bus_granted && (state_current == ST_GRANT) && grant_expired)
					response_status <= RESULT_TIMEOUT;
			end
			ack <= state_next == ST_ACK;
		end
	end

	always @(posedge clk_i) begin
		if (init_active) begin
			reset_seen <= reset_pending;
			epoch <= 32'd0;
			timestamp <= 32'd0;
			last_bus_address <= 32'd0;
			last_bus_read <= 1'b0;
			last_bus_error <= 1'b0;
			last_bus_completed <= 1'b0;
			last_bus_valid <= 1'b0;
			last_bus_wait <= 32'd0;
		end else begin
			reset_seen <= reset_pending;
			timestamp <= timestamp + 32'd1;
			if (new_reset)
				epoch <= epoch + 32'd1;
			if (bus_granted) begin
				last_bus_address <= command_addr;
				last_bus_read <= bus_read;
				last_bus_valid <= 1'b1;
				last_bus_completed <= 1'b0;
				last_bus_error <= 1'b0;
				last_bus_wait <= grant_cycles;
			end
			if (bus_answered) begin
				last_bus_completed <= 1'b1;
				last_bus_error <= tcdm_r_error_i;
			end
		end
	end

	always @(*) begin
		event_code = 8'd1;
		event_source = 8'd0;
		event_argument = status_changed[31:0];
		if (status_events[1]) begin
			event_source = 8'd1;
			event_argument = status_changed[63:32];
		end
		if (status_events[2]) begin
			event_source = 8'd2;
			event_argument = status_changed[95:64];
		end
		if (status_events[3]) begin
			event_source = 8'd3;
			event_argument = status_changed[127:96];
		end
		if (trace_events[1]) begin
			event_code = 8'd2;
			event_source = {7'd0, bus_read};
			event_argument = command_addr;
		end
		if (trace_events[2]) begin
			event_code = 8'd3;
			event_source = {7'd0, tcdm_r_error_i};
			event_argument = tcdm_r_data_i;
		end
		if (trace_events[3]) begin
			event_code = 8'd4;
			if (new_reset) begin
				event_source = 8'd1;
				event_argument = 32'd0;
			end else if (bus_answered && tcdm_r_error_i) begin
				event_source = 8'd0;
				event_argument = command_addr;
			end else if (resource_fault) begin
				event_source = 8'd3;
				event_argument = {16'b0, status_changed[111:96]};
			end else begin
				event_source = 8'd2;
				event_argument = status_changed[31:0];
			end
		end
	end

	integer clear_index;
	always @(posedge clk_i) begin
		if (init_active || trace_clear) begin
			trace_armed <= 1'b0;
			trace_overwrite <= 1'b0;
			trace_filter <= 4'd0;
			trace_count <= 5'd0;
			trace_head <= 4'd0;
			event_seq <= 32'd0;
			drop_count <= 32'd0;
			trace_trigger_valid <= 1'b0;
			trace_trigger_index <= 4'd0;
			previous_status <= 128'd0;
			previous_status_valid <= 1'b0;
			for (clear_index = 0; clear_index < 16; clear_index = clear_index + 1)
				trace_records[clear_index] <= 160'd0;
		end else begin
			previous_status <= soc_status_i;
			previous_status_valid <= !reset_pending;
			if (trace_arm) begin
				trace_armed <= 1'b1;
				trace_overwrite <= command_addr[0];
				trace_filter <= command_data[3:0] == 4'd0 ? 4'hf : command_data[3:0];
				trace_trigger_valid <= 1'b0;
				trace_trigger_index <= 4'd0;
			end
			if (trace_freeze || trace_export || new_reset || (trace_event_valid && trace_full && !trace_overwrite))
				trace_armed <= 1'b0;
			if (trace_event_valid) begin
				event_seq <= event_seq + {29'b0, event_count};
				drop_count <= drop_count + drop_increment;
				if (trace_event_error) begin
					trace_armed <= 1'b0;
					trace_trigger_valid <= trace_store;
					trace_trigger_index <= trace_head;
				end
			end
			if (trace_store && !trace_export) begin
				trace_records[trace_head] <= {trace_argument, trace_meta, epoch, timestamp, event_seq};
				trace_head <= trace_head + 4'd1;
				if (!trace_full)
					trace_count <= trace_count + 5'd1;
			end
		end
	end
endmodule
