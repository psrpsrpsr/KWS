`timescale 1ns/1ps
// Fixed production schedule. One frame and one node in flight; frame input
// and results have independent framing. STOP drops the unsupported tail.
module kws_stream_ctrl #(parameter bit QUIET_RESTORE_SUPPORT=1'b0) (
  input logic clk_i,rst_ni,flush_i,
  input logic start_valid_i,output logic start_ready_o,
  input logic [31:0] session_id_i,input logic model_ready_i,
  input logic [255:0] model_image_sha256_i,
  input logic stop_i,abort_i,
  output logic busy_o,output logic [5:0] phase_o,
  output logic done_valid_o,input logic done_ready_i,output logic [7:0] status_o,
  output logic [31:0] session_id_o,frames_committed_o,decisions_o,max_frame_cycles_o,
  input logic input_valid_i,output logic input_ready_o,input logic [63:0] input_data_i,
  input logic input_last_i,input logic [31:0] input_frame_i,
  output logic output_valid_o,input logic output_ready_i,output logic [63:0] output_data_o,
  output logic output_last_o,output logic [31:0] output_window_end_o,
  output logic output_startup_context_o,
  output logic preflight_valid_o,input logic preflight_ready_i,
  input logic preflight_result_valid_i,output logic preflight_result_ready_o,
  input logic preflight_approved_i,input logic preflight_busy_i,
  output logic cancel_o,
  output logic cmd_valid_o,input logic cmd_ready_i,
  output abi2_runtime_pkg::abi2_op_command_t cmd_o,
  output abi2_runtime_pkg::abi2_stream_context_t context_o,
  input logic retire_valid_i,output logic retire_ready_o,
  input abi2_runtime_pkg::abi2_engine_completion_t retire_i,
  input logic execute_busy_i,input logic execute_quiescent_i,
  output logic io_wr_valid_o,input logic io_wr_ready_i,
  output logic [3:0] io_wr_lanes_o,output logic [3:0][12:0] io_wr_addr_o,
  output logic [3:0][7:0] io_wr_data_o,input logic io_wr_commit_i,io_wr_error_i,
  output logic io_rd_valid_o,input logic io_rd_ready_i,output logic [3:0][12:0] io_rd_addr_o,
  input logic io_rd_valid_i,output logic io_rd_ready_o,
  input logic [3:0][7:0] io_rd_data_i,input logic io_rd_error_i,
  input logic memory_pending_i,
  output logic [31:0] trace_frame_o,output logic [6:0] trace_node_o,
  output logic trace_frame_commit_o,
  input logic quiet_restore_valid_i=1'b0,
  output logic quiet_restore_ready_o,
  input logic [31:0] quiet_restore_frame_i='0,
  input logic [69:0][12:0] quiet_restore_next_base_i='0,
  output logic [31:0] quiet_generation_o,
  input logic [7:0] quiet_fault_status_i=8'h00,
  input logic quiet_stop_partial_i=1'b0,
  output logic quiet_ingress_open_o
);
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;
  `include "rtl/kws/stream/kws_stream_profile.svh"
  typedef enum logic [5:0] {IDLE,PREFLIGHT_START,PREFLIGHT_WAIT,FRAME_WAIT,FRAME_RX,
    INPUT_WRITE,INPUT_ACK,NODE_PREP,NODE_CMD,NODE_WAIT,RESULT_READ,RESULT_WAIT,
    RESULT_LOW,RESULT_HIGH,FRAME_COMMIT,CANCEL_PULSE,DRAIN,DONE} state_t;
  state_t state_q;
  logic [7:0] frame_data_q [0:39];
  logic [2:0] beat_q;
  logic [5:0] input_element_q;
  logic [1:0] result_group_q;
  logic [127:0] result_q;
  logic [31:0] generation_q,frame_q,frame_cycles_q;
  logic [31:0] source_frame_q,next_source_frame_q;
  logic source_resync_q;
  logic source_ok;
  logic [6:0] node_q;
  logic [12:0] next_base_q [0:STREAM_TENSOR_COUNT-1];
  logic stop_q,abort_q;
  logic abort_pending;
  logic [7:0] abort_status;
  abi2_decoded_descriptor_t decoded;
  logic decoded_valid;
  logic [7:0] decoded_error;
  logic [127:0] raw;
  abi2_op_command_t next_cmd;
  abi2_stream_context_t next_context;
  integer out_tensor,dst_entry,src,age;
  function automatic logic [12:0] read_base(input integer tensor,input logic [12:0] byte_delta);
    logic signed [14:0] offset;
    logic [12:0] origin;
    begin
      origin=13'(stream_tensor_base(tensor));
      offset=$signed({2'b00,next_base_q[tensor]})-$signed({2'b00,origin})-$signed({2'b00,byte_delta});
      if(offset<0) offset=offset+$signed({2'b00,stream_tensor_span(tensor)});
      read_base=origin+offset[12:0];
    end
  endfunction
  function automatic logic [12:0] advance_base(input integer tensor);
    logic [13:0] following,limit;
    begin
      following={1'b0,next_base_q[tensor]}+14'(stream_tensor_stride(tensor));
      limit=14'(stream_tensor_base(tensor))+{1'b0,stream_tensor_span(tensor)};
      advance_base=(following>=limit)?13'(stream_tensor_base(tensor)):following[12:0];
    end
  endfunction
  assign raw=stream_descriptor(int'(node_q));
  abi2_desc_to_runtime u_decode(.raw_i(raw),.descriptor_index_i(node_q),
    .descriptor_count_i(abi2_desc_index_t'(STREAM_STEP_COUNT)),
    .descriptor_valid_o(decoded_valid),.error_detail_o(decoded_error),.descriptor_o(decoded));
  always_comb begin
    out_tensor=stream_output_tensor(int'(node_q));
    dst_entry=int'(next_base_q[out_tensor]);
    next_cmd='0;next_cmd.job_id=session_id_o[15:0];next_cmd.op_tag=node_q;
    next_cmd.descriptor_index=node_q;next_cmd.descriptor=decoded;
    next_cmd.descriptor.width=(int'(node_q)==STREAM_POOL_STEP)?abi2_width_t'(STREAM_WINDOW):abi2_width_t'(1);
    next_cmd.descriptor.expected_output_count=abi2_output_count_t'(stream_output_count(int'(node_q)));
    next_cmd.descriptor.src_sel=ABI2_BUFFER_ACT_SRC;next_cmd.descriptor.dst_sel=ABI2_BUFFER_ACT_SRC;
    next_cmd.descriptor.aux_sel=ABI2_BUFFER_ACT_SRC;
    next_cmd.descriptor.src_base='0;next_cmd.descriptor.dst_base=abi2_spad_addr_t'(dst_entry);
    next_cmd.descriptor.src_end=ABI2_SPAD_END_WIDTH'(STREAM_TOTAL_ENTRIES);
    next_cmd.descriptor.dst_end=ABI2_SPAD_END_WIDTH'(dst_entry+stream_tensor_stride(out_tensor));
    next_cmd.descriptor.aux_end=ABI2_SPAD_END_WIDTH'(STREAM_TOTAL_ENTRIES);
    next_cmd.descriptor.last=0;next_cmd.descriptor.phase_barrier=0;next_cmd.descriptor.swap_on_done=0;
    next_context='0;next_context.enable=1;next_context.generation=generation_q;
    src=stream_read_tensor(int'(node_q),0);age=0;
    for(integer t=0;t<5;t=t+1) begin
      age=stream_read_age(int'(node_q),0,t);
      next_context.time_base[t]=read_base(src,stream_read_delta(int'(node_q),0,t));
      next_context.time_zero[t]=frame_q<32'(stream_tensor_lag(src)+age);
    end
    for(integer b=0;b<3;b=b+1) begin
      src=stream_read_tensor(int'(node_q),b);age=stream_read_age(int'(node_q),b,0);
      next_context.branch_base[b]=read_base(src,stream_read_delta(int'(node_q),b,0));
    end
    next_context.gap_new_base=read_base(STREAM_POOL_TENSOR,13'(stream_tensor_stride(STREAM_POOL_TENSOR)));
    next_context.gap_old_base=read_base(STREAM_POOL_TENSOR,13'((STREAM_WINDOW+1)*stream_tensor_stride(STREAM_POOL_TENSOR)));
    next_context.gap_old_zero=frame_q<32'(STREAM_LAG+STREAM_WINDOW);
  end
  assign start_ready_o=rst_ni&&!flush_i&&(state_q==IDLE);
  assign busy_o=state_q!=IDLE;
  assign phase_o=state_q;
  assign done_valid_o=rst_ni&&!flush_i&&(state_q==DONE);
  assign preflight_valid_o=rst_ni&&!flush_i&&(state_q==PREFLIGHT_START);
  assign preflight_result_ready_o=state_q==PREFLIGHT_WAIT;
  assign cmd_valid_o=rst_ni&&!flush_i&&(state_q==NODE_CMD);
  assign retire_ready_o=(state_q==NODE_WAIT)||(state_q==DRAIN);
  assign cancel_o=state_q==CANCEL_PULSE;
  assign abort_status=QUIET_RESTORE_SUPPORT&&quiet_fault_status_i!=8'h00 ? quiet_fault_status_i : 8'h02;
  assign abort_pending=abort_q||abort_i||(QUIET_RESTORE_SUPPORT&&quiet_fault_status_i!=8'h00);
  // The active range begins only after preflight approval and ends before cancel/drain.
  assign quiet_ingress_open_o=QUIET_RESTORE_SUPPORT&&rst_ni&&!flush_i&&!abort_pending&&
    !stop_i&&!stop_q&&(state_q>=FRAME_WAIT)&&(state_q<=FRAME_COMMIT);
  assign input_ready_o=rst_ni&&!flush_i&&!stop_q&&!abort_pending&&!stop_i&&
    ((state_q==FRAME_WAIT)||(state_q==FRAME_RX))&&!(QUIET_RESTORE_SUPPORT&&quiet_restore_valid_i);
  assign quiet_restore_ready_o=quiet_ingress_open_o&&
    (state_q==FRAME_WAIT)&&execute_quiescent_i&&!execute_busy_i&&
    !preflight_busy_i&&!memory_pending_i;
  assign quiet_generation_o=generation_q;
  assign source_ok=QUIET_RESTORE_SUPPORT ?
    ((beat_q!=0) ? (input_frame_i==source_frame_q) :
       (source_resync_q ? (input_frame_i>next_source_frame_q) : (input_frame_i==next_source_frame_q))) :
    (input_frame_i==frame_q);
  assign output_valid_o=rst_ni&&!flush_i&&((state_q==RESULT_LOW)||(state_q==RESULT_HIGH));
  assign output_data_o=(state_q==RESULT_HIGH)?result_q[127:64]:result_q[63:0];
  assign output_last_o=state_q==RESULT_HIGH;
  assign output_window_end_o=(QUIET_RESTORE_SUPPORT ? source_frame_q : frame_q)-STREAM_LAG;
  assign output_startup_context_o=frame_q<32'(STREAM_FIRST_FULL_CONTEXT_INPUT_FRAME);
  assign io_wr_valid_o=rst_ni&&!flush_i&&(state_q==INPUT_WRITE);
  assign io_wr_lanes_o=4'b0001;
  always_comb begin
    io_wr_addr_o='0;io_wr_data_o='0;io_rd_addr_o='0;
    io_wr_addr_o[0]=next_base_q[STREAM_INPUT_TENSOR]+13'(input_element_q);
    io_wr_data_o[0]=frame_data_q[input_element_q];
    for(integer b=0;b<4;b=b+1)
      io_rd_addr_o[b]=13'(stream_tensor_base(stream_output_tensor(STREAM_FC_STEP))+int'(result_group_q));
  end
  assign io_rd_valid_o=rst_ni&&!flush_i&&(state_q==RESULT_READ);
  assign io_rd_ready_o=(state_q==RESULT_WAIT)||(state_q==DRAIN);
  assign trace_frame_o=frame_q;
  assign trace_node_o=node_q;
  task automatic fail(input logic [7:0] code);
    begin status_o<=code;state_q<=CANCEL_PULSE;end
  endtask
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin
      state_q<=IDLE;generation_q<=0;session_id_o<=0;frame_q<=0;node_q<=0;
      source_frame_q<=0;next_source_frame_q<=0;source_resync_q<=0;
      beat_q<=0;input_element_q<=0;result_group_q<=0;result_q<=0;
      stop_q<=0;abort_q<=0;status_o<=0;frames_committed_o<=0;decisions_o<=0;
      max_frame_cycles_o<=0;frame_cycles_q<=0;cmd_o<='0;context_o<='0;trace_frame_commit_o<=0;
      for(integer t=0;t<STREAM_TENSOR_COUNT;t=t+1) next_base_q[t]<=13'(stream_tensor_base(t));
    end else if(flush_i) begin
      state_q<=IDLE;stop_q<=0;abort_q<=0;trace_frame_commit_o<=0;
    end else begin
      trace_frame_commit_o<=0;
      if(stop_i&&state_q!=IDLE&&state_q!=DONE) stop_q<=1;
      if(abort_i&&state_q!=IDLE&&state_q!=DONE) abort_q<=1;
      if(state_q!=IDLE&&state_q!=FRAME_WAIT&&state_q!=DONE) frame_cycles_q<=frame_cycles_q+1;
      case(state_q)
        IDLE: if(start_valid_i&&start_ready_o) begin
          session_id_o<=session_id_i;generation_q<=generation_q+1;frame_q<=0;node_q<=0;
          source_frame_q<=0;next_source_frame_q<=0;source_resync_q<=0;
          frames_committed_o<=0;decisions_o<=0;max_frame_cycles_o<=0;frame_cycles_q<=0;
          stop_q<=0;abort_q<=0;status_o<=0;beat_q<=0;result_q<=0;
          for(integer t=0;t<STREAM_TENSOR_COUNT;t=t+1) next_base_q[t]<=13'(stream_tensor_base(t));
          if(!model_ready_i || model_image_sha256_i!=STREAM_IMAGE_SHA256) begin status_o<=8'h01;state_q<=DONE;end
          else state_q<=PREFLIGHT_START;
        end
        PREFLIGHT_START: if(preflight_ready_i) state_q<=PREFLIGHT_WAIT;
        PREFLIGHT_WAIT: begin
          if(abort_pending) fail(abort_status);
          else if(preflight_result_valid_i) begin
            if(!preflight_approved_i) fail(8'h03);else state_q<=FRAME_WAIT;
          end
        end
        FRAME_WAIT,FRAME_RX: begin
          if(abort_pending) fail(abort_status);
          else if(stop_q||stop_i) begin
            if(state_q==FRAME_RX||(QUIET_RESTORE_SUPPORT&&quiet_stop_partial_i))
              fail(8'h04);
            else state_q<=DONE;
          end else if(quiet_restore_valid_i&&quiet_restore_ready_o) begin
            frame_q<=quiet_restore_frame_i;
            source_resync_q<=1'b1;
            for(integer t=0;t<STREAM_TENSOR_COUNT;t=t+1) next_base_q[t]<=quiet_restore_next_base_i[t];
          end else if(input_valid_i&&input_ready_o) begin
            if(!source_ok||input_last_i!=(beat_q==4)) fail(8'h04);
            else begin
              for(integer b=0;b<8;b=b+1) frame_data_q[int'(beat_q)*8+b]<=input_data_i[b*8+:8];
              if(beat_q==0) begin
                frame_cycles_q<=0;
                source_frame_q<=input_frame_i;
                source_resync_q<=0;
              end
              if(beat_q==4) begin beat_q<=0;input_element_q<=0;state_q<=INPUT_WRITE;end
              else begin beat_q<=beat_q+1;state_q<=FRAME_RX;end
            end
          end
        end
        INPUT_WRITE: if(io_wr_ready_i) state_q<=INPUT_ACK;
        INPUT_ACK: if(io_wr_commit_i||io_wr_error_i) begin
          if(io_wr_error_i) fail(8'h05);
          else if(abort_pending) fail(abort_status);
          else if(input_element_q==39) begin
            next_base_q[0]<=advance_base(0);
            node_q<=0;state_q<=NODE_PREP;
          end else begin input_element_q<=input_element_q+1;state_q<=INPUT_WRITE;end
        end
        NODE_PREP: begin
          if(abort_pending) fail(abort_status);
          else if(!decoded_valid) fail(8'h06);
          else if(frame_q<32'(stream_node_lag(int'(node_q))) ||
                  (int'(node_q)==STREAM_FC_STEP&&frame_q<32'(STREAM_FIRST_DECISION_INPUT_FRAME))) begin
            if(int'(node_q)==STREAM_FC_STEP) state_q<=FRAME_COMMIT;
            else node_q<=node_q+1;
          end else begin cmd_o<=next_cmd;context_o<=next_context;state_q<=NODE_CMD;end
        end
        NODE_CMD: if(cmd_ready_i) state_q<=NODE_WAIT;
        NODE_WAIT: begin
          if(abort_pending) fail(abort_status);
          else if(retire_valid_i) begin
            if(retire_i.error_class!=ABI2_RUNTIME_ERROR_NONE || retire_i.descriptor_index!=node_q || retire_i.op_tag!=node_q ||
               retire_i.job_id!=session_id_o[15:0] || retire_i.produced_count!=cmd_o.descriptor.expected_output_count) fail(8'h07);
            else begin
              next_base_q[out_tensor]<=advance_base(out_tensor);
              if(int'(node_q)==STREAM_FC_STEP) begin result_group_q<=0;result_q<=0;state_q<=RESULT_READ;end
              else begin node_q<=node_q+1;state_q<=NODE_PREP;end
            end
          end
        end
        RESULT_READ: if(io_rd_ready_i) state_q<=RESULT_WAIT;
        RESULT_WAIT: if(io_rd_valid_i) begin
          if(io_rd_error_i) fail(8'h05);
          else if(abort_pending) fail(abort_status);
          else begin
            result_q[int'(result_group_q)*32+:32]<=io_rd_data_i;
            if(result_group_q==2) state_q<=RESULT_LOW;
            else begin result_group_q<=result_group_q+1;state_q<=RESULT_READ;end
          end
        end
        RESULT_LOW: if(output_ready_i) state_q<=RESULT_HIGH;
        RESULT_HIGH: if(output_ready_i) begin decisions_o<=decisions_o+1;state_q<=FRAME_COMMIT;end
        FRAME_COMMIT: begin
          // All node writes (and any published result packet) have retired.
          // Count this complete frame even when cancel arrives at the boundary.
          if((QUIET_RESTORE_SUPPORT ? source_frame_q : frame_q)==32'hffffffff || frame_q==32'hffffffff) fail(8'h08);
          else begin
            frames_committed_o<=frames_committed_o+1;frame_q<=frame_q+1;trace_frame_commit_o<=1;
            next_source_frame_q<=source_frame_q+1;
            if(frame_cycles_q>max_frame_cycles_o) max_frame_cycles_o<=frame_cycles_q;
            if(abort_pending) fail(abort_status);else state_q<=FRAME_WAIT;
          end
        end
        CANCEL_PULSE: state_q<=DRAIN;
        DRAIN: if(execute_quiescent_i&&!execute_busy_i&&!preflight_busy_i&&!memory_pending_i) state_q<=DONE;
        DONE: if(done_ready_i) state_q<=IDLE;
        default: fail(8'hff);
      endcase
    end
  end
endmodule
