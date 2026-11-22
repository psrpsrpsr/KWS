`timescale 1ns/1ps
// STR1 session. Resource retirement and final publication precede completion.
module kws_soc_stream_session #(parameter integer I2S_PER_ID=3) (
  input logic clk_i,rst_ni,
  input logic start_valid_i,output logic start_ready_o,
  input logic [63:0] descriptor_addr_i,input logic [31:0] task_seq_i,generation_i,
  input logic model_ready_i,input logic [255:0] model_sha_i,
  input logic abort_i,quiesce_i,reclaim_i,soc_fault_i,output logic busy_o,done_valid_o,input logic done_ready_i,
  output logic [31:0] error_o,samples_o,producer_o,phase_o,
  output logic per_sleep_ok_o,
  output logic result_published_o,
  output logic result_pressure_o,
  input logic i2s_clk_i,input logic [31:0] i2s_data_i,i2s_seq_i,
  input logic i2s_channel_i,i2s_valid_i,i2s_active_i,i2s_fault_i,
  output logic i2s_ready_o,i2s_attached_o,
  output logic ctrl_req_valid_o,input logic ctrl_req_ready_i,output logic ctrl_req_write_o,
  output logic [31:0] ctrl_req_addr_o,ctrl_req_data_o,
  input logic ctrl_rsp_valid_i,output logic ctrl_rsp_ready_o,
  input logic [31:0] ctrl_rsp_data_i,input logic [1:0] ctrl_rsp_resp_i,
  output logic req_valid_o,input logic req_ready_i,output logic req_write_o,
  output logic [63:0] req_addr_o,output logic [4:0] req_beats_o,
  output logic [1023:0] req_data_o,output logic [127:0] req_strb_o,
  input logic rsp_valid_i,output logic rsp_ready_o,input logic [1023:0] rsp_data_i,input logic [1:0] rsp_resp_i,
  input logic logits_valid_i,output logic logits_ready_o,input logic [63:0] logits_data_i,
  input logic logits_last_i,input logic [31:0] logits_window_i,input logic logits_startup_i,
  output logic backend_start_valid_o,
  input logic backend_start_ready_i,
  output logic [31:0] backend_session_id_o,
  output logic backend_model_ready_o,
  output logic [255:0] backend_model_sha_o,
  output logic backend_stop_o,
  output logic backend_abort_o,
  input logic backend_busy_i,
  input logic [5:0] backend_phase_i,
  input logic backend_done_valid_i,
  output logic backend_done_ready_o,
  input logic [7:0] backend_status_i,
  input logic [31:0] backend_session_id_i,
  input logic [31:0] backend_frames_i,
  input logic [31:0] backend_decisions_i,
  input logic [31:0] backend_max_cycles_i,
  output logic backend_input_valid_o,
  input logic backend_input_ready_i,
  output logic [63:0] backend_input_data_o,
  output logic backend_input_last_o,
  output logic [31:0] backend_input_frame_o
);
  import kws_soc_pkg::*;
  typedef enum logic [4:0] {IDLE,DREQ,DWAIT,CHECK,WBEGIN,WINIT,RBEGIN,RCONFIG,
    FSTART,FREADY,ISTART,FMT_BEGIN,RUN,STOPPING,DRAIN,FDONE,WFIN,RELEASE,DONE} state_t;
  state_t state_q;
  logic [1023:0] desc_q;
  logic [63:0] desc_addr_q,ring_addr,control_addr;
  logic [31:0] seq_q,gen_q,decode_error,slots,limit_samples,clkcfg;
  logic high_half,channel,cancel_q,limit_hit;
  logic [31:0] resource_error,source_seq,terminal_error;
  logic [63:0] source_count,samples_q;
  logic configured,started,stopped,resource_done,resource_idle;
  logic fe_start_ready,fe_busy,fe_done,fe_pcm_ready;
  logic [5:0] fe_phase;
  logic [7:0] fe_status;
  logic fe_started_q;
  logic fifo_valid,fifo_ready,fifo_empty,fmt_ready,fmt_valid,fmt_fault,fmt_idle;
  logic [48:0] fifo_data;
  logic [15:0] pcm;
  logic [63:0] fmt_slots,fmt_samples;
  logic [3:0] quiet_q;
  logic writer_begin_ready,writer_running,writer_stop,writer_idle,writer_done,writer_sealed,writer_final_failed;
  logic [31:0] writer_error;
  logic w_req_valid,w_req_ready,w_req_write,w_rsp_ready;
  logic [63:0] w_req_addr;
  logic [4:0] w_req_beats;
  logic [1023:0] w_req_data;
  logic [127:0] w_req_strb;
  logic cancel_now,source_stop,feed_slots,discard_pcm;
  assign start_ready_o=rst_ni&&state_q==IDLE&&fifo_empty&&fmt_idle&&!i2s_active_i;
  assign busy_o=state_q!=IDLE;
  assign done_valid_o=rst_ni&&state_q==DONE;
  assign phase_o={27'b0,state_q};
  // Preserve the first terminal cause across shutdown. Passing only cancel to
  // the writer would mislabel PCM/resource/core faults as a user ABORT.
  always_comb begin
    terminal_error=error_o;
    if(terminal_error==0&&state_q!=IDLE&&state_q!=DONE) begin
      if(writer_error!=0&&state_q>=WINIT)terminal_error=writer_error;
      else if(!writer_sealed)begin
        if(resource_error!=0&&state_q>=RCONFIG)terminal_error=resource_error;
        else if((fmt_fault||i2s_fault_i)&&state_q>=RCONFIG)terminal_error=ERR_PCM;
        else if(soc_fault_i)terminal_error=ERR_RESOURCE;
        else if(abort_i||quiesce_i)terminal_error=ERR_ABORTED;
      end
    end
  end
  assign samples_o=samples_q[31:0];
  assign cancel_now=cancel_q||terminal_error!=0;
  assign limit_hit=limit_samples!=0&&samples_q>={32'b0,limit_samples};
  assign source_stop=cancel_now||writer_stop||limit_hit||state_q>=STOPPING;
  assign per_sleep_ok_o=(state_q==RUN)&&!source_stop;
  assign discard_pcm=cancel_now||limit_hit;
  assign feed_slots=started&&state_q>=FMT_BEGIN&&state_q<=DRAIN;
  assign fifo_ready=feed_slots&&fmt_ready;
  // Once inactive is observed, COUNT must agree with retired FIFO slots. Eight
  // SYS clocks additionally cover the Gray synchronizers; no pointer reset.
  always_ff @(posedge clk_i or negedge rst_ni)
    if(!rst_ni)quiet_q<=0;
    else if(!stopped||i2s_active_i||!fifo_empty||!fmt_idle||fmt_slots!=source_count)quiet_q<=0;
    else if(quiet_q!=15)quiet_q<=quiet_q+1'b1;
  // The FIFO uses the low 16 bits to check which I2S session produced a slot.
  // Software status still receives the full source_seq through the result writer.
  kws_i2s_async_fifo u_fifo(.rst_ni,.src_clk_i(i2s_clk_i),.dst_clk_i(clk_i),
    .src_data_i({i2s_seq_i[15:0],i2s_channel_i,i2s_data_i}),.src_valid_i(i2s_valid_i),.src_ready_o(i2s_ready_o),
    .dst_data_o(fifo_data),.dst_valid_o(fifo_valid),.dst_ready_i(fifo_ready),.dst_empty_o(fifo_empty),.attached_o(i2s_attached_o));
  kws_pcm_format_adapter u_format(.clk_i,.rst_ni,.begin_i(state_q==RBEGIN),.drain_i(discard_pcm),
    .expected_seq_i(source_seq[15:0]),.channel_i(channel),.high_half_i(high_half),
    .valid_i(fifo_valid&&feed_slots),.ready_o(fmt_ready),.data_i(fifo_data),
    .pcm_valid_o(fmt_valid),.pcm_ready_i(discard_pcm||fe_pcm_ready),.pcm_o(pcm),
    .fault_o(fmt_fault),.slots_o(fmt_slots),.samples_o(fmt_samples),.idle_o(fmt_idle));
  kws_soc_descriptor_decode u_decode(.descriptor_i(desc_q),.descriptor_addr_i(desc_addr_q),.generation_i(gen_q),
    .error_o(decode_error),.ring_addr_o(ring_addr),.control_addr_o(control_addr),.ring_slots_o(slots),
    .sample_limit_o(limit_samples),.i2s_clkcfg_o(clkcfg),.pcm_high_o(high_half),.channel_o(channel));
  kws_soc_resource_ctrl #(.I2S_PER_ID(I2S_PER_ID)) u_resource(.clk_i,.rst_ni,
    .begin_i(state_q==RBEGIN),.run_i(state_q==ISTART),.stop_i(source_stop&&state_q>=RCONFIG),
    .release_i(state_q==RELEASE),.quiesce_i,.reclaim_i,.clkcfg_i(clkcfg),
    .configured_o(configured),.started_o(started),.stopped_o(stopped),.done_o(resource_done),.idle_o(resource_idle),
    .source_seq_o(source_seq),.source_count_o(source_count),.error_o(resource_error),
    .req_valid_o(ctrl_req_valid_o),.req_ready_i(ctrl_req_ready_i),.req_write_o(ctrl_req_write_o),
    .req_addr_o(ctrl_req_addr_o),.req_data_o(ctrl_req_data_o),.rsp_valid_i(ctrl_rsp_valid_i),
    .rsp_ready_o(ctrl_rsp_ready_o),.rsp_data_i(ctrl_rsp_data_i),.rsp_resp_i(ctrl_rsp_resp_i));
  kws_stream_result_writer u_writer(.clk_i,.rst_ni,.begin_valid_i(state_q==WBEGIN),.begin_ready_o(writer_begin_ready),
    .ring_addr_i(ring_addr),.control_addr_i(control_addr),.ring_slots_i(slots),.generation_i(gen_q),.task_seq_i(seq_q),
    .finish_i(state_q==WFIN||state_q==RELEASE),.abort_i((abort_i||quiesce_i)&&state_q>=WINIT),
    .terminal_error_i(terminal_error),.samples_i(samples_q),.retired_slots_i(fmt_slots),.i2s_seq_i(source_seq),
    .running_o(writer_running),.stop_o(writer_stop),.idle_o(writer_idle),
    .done_valid_o(writer_done),.terminal_sealed_o(writer_sealed),
    .final_write_failed_o(writer_final_failed),
    .result_published_o, .result_pressure_o,
    .done_ready_i(state_q==WINIT||state_q==WFIN),.error_o(writer_error),.producer_o,
    .logits_valid_i,.logits_ready_o,.logits_data_i,.logits_last_i,.window_end_i(logits_window_i),.startup_i(logits_startup_i),
    .req_valid_o(w_req_valid),.req_ready_i(w_req_ready),.req_write_o(w_req_write),.req_addr_o(w_req_addr),
    .req_beats_o(w_req_beats),.req_data_o(w_req_data),.req_strb_o(w_req_strb),
    .rsp_valid_i(rsp_valid_i&&state_q!=DWAIT),.rsp_ready_o(w_rsp_ready),.rsp_data_i,.rsp_resp_i);
  assign req_valid_o=state_q==DREQ||w_req_valid;
  assign req_write_o=state_q==DREQ?1'b0:w_req_write;
  assign req_addr_o=state_q==DREQ?desc_addr_q:w_req_addr;
  assign req_beats_o=state_q==DREQ?5'd16:w_req_beats;
  assign req_data_o=w_req_data;assign req_strb_o=w_req_strb;
  assign w_req_ready=req_ready_i&&state_q!=DREQ&&state_q!=DWAIT;
  assign rsp_ready_o=state_q==DWAIT||w_rsp_ready;
  kws_soc_pcm_session u_frontend(
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .flush_i(1'b0),
    .start_valid_i(state_q==FSTART),
    .start_ready_o(fe_start_ready),
    .session_id_i(seq_q),
    .model_ready_i(model_ready_i),
    .model_image_sha256_i(model_sha_i),
    .stop_i(state_q>=FDONE),
    .abort_i(cancel_now),
    .busy_o(fe_busy),
    .phase_o(fe_phase),
    .npu_phase_o(),
    .done_valid_o(fe_done),
    .done_ready_i(state_q==FDONE),
    .status_o(fe_status),
    .session_id_o(),
    .frames_committed_o(),
    .decisions_o(),
    .max_frame_cycles_o(),
    .pcm_valid_i(fmt_valid&&!discard_pcm),
    .pcm_ready_o(fe_pcm_ready),
    .pcm_i(pcm),
    .fe_frames_emitted_o(),
    .pcm_level_o(),
    .backend_start_valid_o(backend_start_valid_o),
    .backend_start_ready_i(backend_start_ready_i),
    .backend_session_id_o(backend_session_id_o),
    .backend_model_ready_o(backend_model_ready_o),
    .backend_model_sha_o(backend_model_sha_o),
    .backend_stop_o(backend_stop_o),
    .backend_abort_o(backend_abort_o),
    .backend_busy_i(backend_busy_i),
    .backend_phase_i(backend_phase_i),
    .backend_done_valid_i(backend_done_valid_i),
    .backend_done_ready_o(backend_done_ready_o),
    .backend_status_i(backend_status_i),
    .backend_session_id_i(backend_session_id_i),
    .backend_frames_i(backend_frames_i),
    .backend_decisions_i(backend_decisions_i),
    .backend_max_cycles_i(backend_max_cycles_i),
    .backend_input_valid_o(backend_input_valid_o),
    .backend_input_ready_i(backend_input_ready_i),
    .backend_input_data_o(backend_input_data_o),
    .backend_input_last_o(backend_input_last_o),
    .backend_input_frame_o(backend_input_frame_o),
    .trace_feature_valid_o(),
    .trace_feature_ready_o(),
    .trace_feature_data_o(),
    .trace_feature_beat_o(),
    .trace_feature_last_o(),
    .trace_feature_frame_o(),
    .trace_feature_session_o(),
    .trace_feature_to_npu_o()
  );
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni)begin state_q<=IDLE;desc_q<=0;desc_addr_q<=0;seq_q<=0;gen_q<=0;error_o<=0;cancel_q<=0;samples_q<=0;fe_started_q<=0;end
    else begin
      if(state_q!=IDLE&&state_q!=DONE)begin
        if(cancel_now)cancel_q<=1;
        if(error_o==0&&terminal_error!=0)error_o<=terminal_error;
        if(fmt_valid&&fe_pcm_ready&&!discard_pcm)samples_q<=samples_q+64'd1;
      end
      case(state_q)
        IDLE:if(start_valid_i&&start_ready_o)begin
          desc_addr_q<=descriptor_addr_i;seq_q<=task_seq_i;gen_q<=generation_i;
          error_o<=0;cancel_q<=0;samples_q<=0;fe_started_q<=0;state_q<=DREQ;
        end
        DREQ:if(req_ready_i)state_q<=DWAIT;
        DWAIT:if(rsp_valid_i)begin
          if(rsp_resp_i!=0)begin if(terminal_error==0)error_o<=ERR_AXI;state_q<=DONE;end
          else begin desc_q<=rsp_data_i;state_q<=CHECK;end
        end
        CHECK:if(decode_error!=0||!model_ready_i)begin
            if(terminal_error==0)error_o<=decode_error!=0?decode_error:ERR_IDENTITY;state_q<=DONE;
          end
          else if(cancel_now)state_q<=DONE;else state_q<=WBEGIN;
        WBEGIN:if(writer_begin_ready)state_q<=WINIT;
        WINIT:if(writer_done)begin if(terminal_error==0)error_o<=writer_error;state_q<=DONE;end
          else if(writer_running)begin if(cancel_now)state_q<=WFIN;else state_q<=RBEGIN;end
        RBEGIN:state_q<=RCONFIG;
        RCONFIG:if(resource_done)state_q<=WFIN;
          else if(stopped)state_q<=DRAIN;
          else if(configured)state_q<=FSTART;
        FSTART:if(fe_start_ready)begin fe_started_q<=1;state_q<=FREADY;end
        FREADY:if(fe_done)begin if(terminal_error==0)error_o<=ERR_CORE;cancel_q<=1;state_q<=STOPPING;end
          else if(fe_phase==4)state_q<=ISTART;
        ISTART:if(started)state_q<=FMT_BEGIN;else if(stopped)state_q<=DRAIN;
        FMT_BEGIN:state_q<=RUN;
        RUN:if(source_stop)state_q<=STOPPING;
          else if(fe_done)begin if(terminal_error==0)error_o<=ERR_CORE;cancel_q<=1;state_q<=STOPPING;end
        STOPPING:if(stopped)state_q<=DRAIN;
        DRAIN:if(quiet_q>=8)state_q<=fe_started_q?FDONE:WFIN;
        FDONE:if(fe_done)begin if(fe_status!=0&&terminal_error==0)error_o<=ERR_CORE;state_q<=WFIN;end
        WFIN:if(writer_done)begin
          if(writer_final_failed)error_o<=ERR_AXI;
          else if(writer_error!=0&&error_o==0)error_o<=writer_error;
          state_q<=resource_idle?DONE:RELEASE;
        end
        RELEASE:if(resource_done)state_q<=DONE;
        DONE:if(done_ready_i)state_q<=IDLE;
        default:state_q<=IDLE;
      endcase
    end
  end
endmodule
