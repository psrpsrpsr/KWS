`timescale 1ns/1ps
// Same-clock, production PCM16 -> frontend A8 -> streaming NPU integration.
// STOP drains complete real frontend frames before stopping the NPU. ABORT
// cancels computation, but consumes a frontend packet already being published;
// the NPU itself owns completion of any two-beat logits packeto'w's already offered.
module kws_pcm_stream_top #(
  parameter bit QUIET_ENABLE=1'b0,
  parameter logic signed [13:0] QUIET_ON_SUM=-14'sd4776,
  parameter logic signed [13:0] QUIET_OFF_SUM=-14'sd4816,
  parameter integer QUIET_FIFO_DEPTH=4
) (
  input logic clk_i,rst_ni,flush_i,
  input logic start_valid_i,output logic start_ready_o,input logic [31:0] session_id_i,
  input logic model_ready_i,input logic [255:0] model_image_sha256_i,
  input logic stop_i,abort_i,output logic busy_o,output logic [5:0] phase_o,
  output logic [5:0] npu_phase_o,
  output logic done_valid_o,input logic done_ready_i,output logic [7:0] status_o,
  output logic [31:0] session_id_o,frames_committed_o,decisions_o,max_frame_cycles_o,
  input logic pcm_valid_i,output logic pcm_ready_o,input logic [15:0] pcm_i,
  output logic [31:0] fe_frames_emitted_o,output logic [10:0] pcm_level_o,
  output logic output_valid_o,input logic output_ready_i,output logic [63:0] output_data_o,
  output logic output_last_o,output logic [31:0] output_window_end_o,
  output logic output_startup_context_o,
  input logic weight_load_valid_i,output logic weight_load_ready_o,
  input logic [1:0] weight_load_bank_i,input logic [8:0] weight_load_row_i,
  input logic [31:0] weight_load_data_i,input logic [3:0] weight_load_strb_i,
  output logic weight_load_commit_o,
  input logic parameter_load_valid_i,output logic parameter_load_ready_o,
  input logic [1:0] parameter_load_bank_i,input logic [8:0] parameter_load_row_i,
  input logic [127:0] parameter_load_data_i,output logic parameter_load_commit_o,
  input logic lut_load_valid_i,output logic lut_load_ready_o,
  input logic [11:0] lut_load_addr_i,input logic [7:0] lut_load_data_i,
  output logic lut_load_commit_o,lut_load_bounds_error_o,
  output logic macro_cim_en_o,output logic [kws_macro_profile_pkg::COMPUTE_ROW_W-1:0] macro_cim_row_addr_o,
  output logic [kws_macro_profile_pkg::XIN_WIDTH-1:0] macro_xin_o,output logic macro_wsignd_cfg_o,
  output logic [7:0] macro_reuse_count_cfg_o,input logic macro_compute_ready_i,
  input logic [kws_macro_profile_pkg::ACC_OUT_WIDTH-1:0] macro_acc_out_i,input logic macro_acc_valid_i,
  output logic macro_global_rw_en_o,macro_global_rw_mode_o,
  output logic [kws_macro_profile_pkg::GLOBAL_ADDR_W-1:0] macro_global_row_addr_o,output logic [kws_macro_profile_pkg::GLOBAL_DATA_W-1:0] macro_global_wdata_o,
  output logic [kws_macro_profile_pkg::GLOBAL_BWEN_W-1:0] macro_global_bwen_o,input logic macro_global_ready_i,macro_global_done_i,
  input logic macro_err_valid_i,input logic [3:0] macro_err_code_i,
  output logic trace_write_o,output logic [31:0] trace_frame_o,output logic [6:0] trace_node_o,
  output logic [3:0] trace_lanes_o,output logic [3:0][12:0] trace_addr_o,
  output logic [3:0][7:0] trace_data_o,output logic trace_frame_commit_o,
  output logic [31:0] saturation_count_o,macro_program_count_o,macro_compute_count_o,
  // Passive observation only: data entering the NPU is always produced by FE.
  // valid && ready observes both normal handoff and cancellation drain;
  // to_npu distinguishes the beats actually accepted by the NPU.
  output logic trace_feature_valid_o,trace_feature_ready_o,
  output logic [63:0] trace_feature_data_o,output logic [2:0] trace_feature_beat_o,
  output logic trace_feature_last_o,output logic [31:0] trace_feature_frame_o,
  output logic [31:0] trace_feature_session_o,output logic trace_feature_to_npu_o
);
  typedef enum logic [5:0] {
    IDLE,NPU_START,NPU_WAIT,FE_START,RUN,CLEANUP,DONE
  } state_t;
  localparam logic [7:0] STATUS_OK=8'h00, STATUS_ABORTED=8'h02,
    STATUS_FE_ERROR=8'h40, STATUS_FE_IDENTITY=8'h41,
    STATUS_FEATURE_FRAMING=8'h42, STATUS_NPU_IDENTITY=8'h43;

  state_t state_q;
  logic [31:0] session_q,feature_frame_q;
  logic [255:0] model_sha_q;
  logic model_ready_q,stop_q,cancel_q;
  logic [7:0] status_q,fault_status;
  logic [2:0] feature_beat_q;
  logic npu_started_q,fe_started_q,npu_done_seen_q,fe_done_seen_q;
  logic fe_stop_sent_q,fe_abort_sent_q;
  logic npu_start_valid,npu_start_ready,npu_busy,npu_done_valid,npu_done_ready;
  logic [7:0] npu_status;
  logic [31:0] npu_session;
  logic [31:0] npu_frames,npu_decisions,npu_max_cycles,fe_emitted;
  logic [10:0] fe_pcm_level;
  logic npu_input_valid,npu_input_ready,npu_stop,npu_abort;
  logic fe_begin_valid,fe_begin_ready,fe_busy,fe_pcm_ready;
  logic fe_stop_valid,fe_stop_ready,fe_abort_valid,fe_abort_ready;
  logic fe_done_valid,fe_done_ready;
  logic [1:0] fe_status;
  logic [31:0] fe_session;
  logic fe_feature_valid,fe_feature_ready,fe_feature_last;
  logic [63:0] fe_feature_data;
  logic [2:0] fe_feature_beat;
  logic [31:0] fe_feature_frame,fe_feature_session;
  logic npu_weight_ready,npu_parameter_ready,npu_lut_ready;
  logic active,session_active,start_fire,allow_model_load,allow_pcm;
  logic npu_done_fire,fe_done_fire,feature_bad,child_aborted,cancel_now;

  assign active=rst_ni&&!flush_i;
  assign session_active=state_q!=IDLE&&state_q!=DONE;
  assign start_ready_o=active&&state_q==IDLE&&!npu_busy&&!fe_busy;
  assign start_fire=start_valid_i&&start_ready_o;
  assign busy_o=state_q!=IDLE;
  assign phase_o=state_q;
  assign done_valid_o=active&&state_q==DONE;
  assign status_o=status_q;
  assign session_id_o=session_q;
  // A rejected/early-cancelled session may never begin the frontend. Hide the
  // preceding session's retained counters until the corresponding child starts.
  // started flags survive child completion ACK, preserving held system DONE.
  assign frames_committed_o=npu_started_q?npu_frames:32'd0;
  assign decisions_o=npu_started_q?npu_decisions:32'd0;
  assign max_frame_cycles_o=npu_started_q?npu_max_cycles:32'd0;
  assign fe_frames_emitted_o=fe_started_q?fe_emitted:32'd0;
  assign pcm_level_o=fe_started_q?fe_pcm_level:11'd0;

  // A START handshake locks model writes before either child sees START.
  assign allow_model_load=active&&state_q==IDLE&&!start_fire;
  assign weight_load_ready_o=allow_model_load&&npu_weight_ready;
  assign parameter_load_ready_o=allow_model_load&&npu_parameter_ready;
  assign lut_load_ready_o=allow_model_load&&npu_lut_ready;

  assign npu_start_valid=active&&state_q==NPU_START;
  assign fe_begin_valid=active&&state_q==FE_START;
  assign npu_done_ready=active&&npu_started_q&&!npu_done_seen_q;
  assign fe_done_ready=active&&fe_started_q&&!fe_done_seen_q;
  assign npu_done_fire=npu_done_valid&&npu_done_ready;
  assign fe_done_fire=fe_done_valid&&fe_done_ready;

  assign feature_bad=fe_started_q&&!fe_done_seen_q&&fe_feature_valid&&
    (fe_feature_session!=session_q||fe_feature_frame!=feature_frame_q||
     fe_feature_beat!=feature_beat_q||fe_feature_last!=(feature_beat_q==3'd4));
  always_comb begin
    fault_status=STATUS_OK;
    // Preserve the first real failure; a later real failure supersedes ABORT.
    // Successful NPU completion before FE has drained is an ownership error.
    if(npu_done_fire&&(npu_session!=session_q||
       (npu_status==STATUS_OK&&!fe_done_seen_q&&
        !(fe_done_fire&&fe_status==2'd0))))
      fault_status=STATUS_NPU_IDENTITY;
    else if(npu_done_fire&&npu_status!=STATUS_OK&&npu_status!=STATUS_ABORTED)
      fault_status=npu_status;
    else if(fe_done_fire&&fe_session!=session_q)
      fault_status=STATUS_FE_IDENTITY;
    else if(fe_done_fire&&fe_status>=2'd2)
      fault_status=STATUS_FE_ERROR;
    else if(feature_bad&&!cancel_q)
      fault_status=STATUS_FEATURE_FRAMING;
  end
  assign child_aborted=(npu_done_fire&&npu_status==STATUS_ABORTED)||
                       (fe_done_fire&&fe_status==2'd1);
  assign cancel_now=cancel_q||(session_active&&abort_i)||child_aborted||
                    fault_status!=STATUS_OK;

  // STOP reaches the NPU only after FE has delivered its last complete frame.
  // An accepted FE begin is always paired with completion, even on early abort.
  assign npu_stop=active&&npu_started_q&&!npu_done_seen_q&&fe_done_seen_q&&!cancel_now;
  assign npu_abort=active&&npu_started_q&&!npu_done_seen_q&&cancel_now;
  assign fe_stop_valid=active&&fe_started_q&&!fe_done_seen_q&&!fe_stop_sent_q&&
                       (stop_q||stop_i)&&!cancel_now;
  assign fe_abort_valid=active&&fe_started_q&&!fe_done_seen_q&&!fe_abort_sent_q&&cancel_now;
  assign allow_pcm=active&&state_q==RUN&&fe_started_q&&!fe_done_seen_q&&
                   !stop_q&&!stop_i&&!cancel_now;
  assign pcm_ready_o=allow_pcm&&fe_pcm_ready;

  // Both children are in the cancelled domain. Drop FE beats after ABORT while
  // keeping FE ready high until its already-published five-beat packet ends.
  assign npu_input_valid=active&&fe_started_q&&!fe_done_seen_q&&
                         fe_feature_valid&&!cancel_now;
  assign fe_feature_ready=active&&fe_started_q&&!fe_done_seen_q&&
                          (cancel_now||npu_input_ready);
  assign trace_feature_valid_o=fe_feature_valid;
  assign trace_feature_ready_o=fe_feature_ready;
  assign trace_feature_data_o=fe_feature_data;
  assign trace_feature_beat_o=fe_feature_beat;
  assign trace_feature_last_o=fe_feature_last;
  assign trace_feature_frame_o=fe_feature_frame;
  assign trace_feature_session_o=fe_feature_session;
  assign trace_feature_to_npu_o=npu_input_valid&&npu_input_ready;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin
      state_q<=IDLE;session_q<=0;model_sha_q<=0;model_ready_q<=0;
      stop_q<=0;cancel_q<=0;status_q<=STATUS_OK;
      feature_frame_q<=0;feature_beat_q<=0;
      npu_started_q<=0;fe_started_q<=0;npu_done_seen_q<=0;fe_done_seen_q<=0;
      fe_stop_sent_q<=0;fe_abort_sent_q<=0;
    end else if(flush_i) begin
      state_q<=IDLE;stop_q<=0;cancel_q<=0;status_q<=STATUS_OK;
      feature_frame_q<=0;feature_beat_q<=0;
      npu_started_q<=0;fe_started_q<=0;npu_done_seen_q<=0;fe_done_seen_q<=0;
      fe_stop_sent_q<=0;fe_abort_sent_q<=0;
    end else begin
      if(session_active) begin
        if(stop_i) stop_q<=1;
        if(cancel_now) cancel_q<=1;
        if(fault_status!=STATUS_OK&&(status_q==STATUS_OK||status_q==STATUS_ABORTED))
          status_q<=fault_status;
        else if((abort_i||child_aborted)&&status_q==STATUS_OK)
          status_q<=STATUS_ABORTED;
      end
      if(npu_done_fire) npu_done_seen_q<=1;
      if(fe_done_fire) fe_done_seen_q<=1;
      if(fe_stop_valid&&fe_stop_ready) fe_stop_sent_q<=1;
      if(fe_abort_valid&&fe_abort_ready) fe_abort_sent_q<=1;
      if(npu_input_valid&&npu_input_ready) begin
        if(feature_beat_q==3'd4) begin
          feature_beat_q<=0;feature_frame_q<=feature_frame_q+32'd1;
        end else feature_beat_q<=feature_beat_q+3'd1;
      end
      case(state_q)
        IDLE: if(start_fire) begin
          session_q<=session_id_i;model_sha_q<=model_image_sha256_i;model_ready_q<=model_ready_i;
          stop_q<=stop_i;cancel_q<=abort_i;status_q<=abort_i?STATUS_ABORTED:STATUS_OK;
          feature_frame_q<=0;feature_beat_q<=0;
          npu_started_q<=0;fe_started_q<=0;npu_done_seen_q<=0;fe_done_seen_q<=0;
          fe_stop_sent_q<=0;fe_abort_sent_q<=0;state_q<=NPU_START;
        end
        // Once offered, each child START remains valid until it is accepted.
        NPU_START: if(npu_start_ready) begin npu_started_q<=1;state_q<=NPU_WAIT;end
        NPU_WAIT: begin
          if(cancel_now||npu_done_fire) state_q<=CLEANUP;
          else if(npu_input_ready) state_q<=FE_START;
        end
        FE_START: if(fe_begin_ready) begin
          fe_started_q<=1;state_q<=cancel_now?CLEANUP:RUN;
        end
        RUN: if(cancel_now||fe_done_fire||npu_done_fire) state_q<=CLEANUP;
        // Child completions are acknowledged independently of host readiness.
        // Wait for the following idle state as well as the completion identity.
        CLEANUP: if(npu_done_seen_q&&!npu_busy&&
                    (!fe_started_q||(fe_done_seen_q&&!fe_busy))) state_q<=DONE;
        DONE: if(done_ready_i) state_q<=IDLE;
        default: begin cancel_q<=1;status_q<=STATUS_NPU_IDENTITY;state_q<=CLEANUP;end
      endcase
    end
  end

  kws_fe_continuous_top u_fe (
    .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),
    .begin_valid_i(fe_begin_valid),.begin_ready_o(fe_begin_ready),.session_id_i(session_q),
    .pcm_valid_i(pcm_valid_i&&allow_pcm),.pcm_ready_o(fe_pcm_ready),.pcm_i(pcm_i),
    .stop_valid_i(fe_stop_valid),.stop_ready_o(fe_stop_ready),
    .abort_valid_i(fe_abort_valid),.abort_ready_o(fe_abort_ready),.busy_o(fe_busy),
    .feature_valid_o(fe_feature_valid),.feature_ready_i(fe_feature_ready),.feature_data_o(fe_feature_data),
    .feature_beat_o(fe_feature_beat),.feature_last_o(fe_feature_last),
    .feature_frame_id_o(fe_feature_frame),.feature_session_id_o(fe_feature_session),
    .done_valid_o(fe_done_valid),.done_ready_i(fe_done_ready),.done_status_o(fe_status),
    .done_session_id_o(fe_session),.frames_emitted_o(fe_emitted),.pcm_level_o(fe_pcm_level)
  );
  kws_npu_stream_top #(.QUIET_ENABLE(QUIET_ENABLE),.QUIET_ON_SUM(QUIET_ON_SUM),
    .QUIET_OFF_SUM(QUIET_OFF_SUM),.QUIET_FIFO_DEPTH(QUIET_FIFO_DEPTH)) u_npu (
    .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),
    .start_valid_i(npu_start_valid),.start_ready_o(npu_start_ready),.session_id_i(session_q),
    .model_ready_i(model_ready_q),.model_image_sha256_i(model_sha_q),
    .stop_i(npu_stop),.abort_i(npu_abort),.busy_o(npu_busy),.phase_o(npu_phase_o),
    .done_valid_o(npu_done_valid),.done_ready_i(npu_done_ready),.status_o(npu_status),
    .session_id_o(npu_session),.frames_committed_o(npu_frames),
    .decisions_o(npu_decisions),.max_frame_cycles_o(npu_max_cycles),
    .input_valid_i(npu_input_valid),.input_ready_o(npu_input_ready),.input_data_i(fe_feature_data),
    .input_last_i(fe_feature_last),.input_frame_i(fe_feature_frame),
    // Do not gate these beats on cancel: NPU holds valid/payload through LAST.
    .output_valid_o(output_valid_o),.output_ready_i(output_ready_i),.output_data_o(output_data_o),
    .output_last_o(output_last_o),.output_window_end_o(output_window_end_o),
    .output_startup_context_o(output_startup_context_o),
    .weight_load_valid_i(weight_load_valid_i&&allow_model_load),.weight_load_ready_o(npu_weight_ready),
    .weight_load_bank_i(weight_load_bank_i),.weight_load_row_i(weight_load_row_i),
    .weight_load_data_i(weight_load_data_i),.weight_load_strb_i(weight_load_strb_i),
    .weight_load_commit_o(weight_load_commit_o),
    .parameter_load_valid_i(parameter_load_valid_i&&allow_model_load),.parameter_load_ready_o(npu_parameter_ready),
    .parameter_load_bank_i(parameter_load_bank_i),.parameter_load_row_i(parameter_load_row_i),
    .parameter_load_data_i(parameter_load_data_i),.parameter_load_commit_o(parameter_load_commit_o),
    .lut_load_valid_i(lut_load_valid_i&&allow_model_load),.lut_load_ready_o(npu_lut_ready),
    .lut_load_addr_i(lut_load_addr_i),.lut_load_data_i(lut_load_data_i),
    .lut_load_commit_o(lut_load_commit_o),.lut_load_bounds_error_o(lut_load_bounds_error_o),
    .macro_cim_en_o(macro_cim_en_o),.macro_cim_row_addr_o(macro_cim_row_addr_o),.macro_xin_o(macro_xin_o),
    .macro_wsignd_cfg_o(macro_wsignd_cfg_o),.macro_reuse_count_cfg_o(macro_reuse_count_cfg_o),
    .macro_compute_ready_i(macro_compute_ready_i),.macro_acc_out_i(macro_acc_out_i),.macro_acc_valid_i(macro_acc_valid_i),
    .macro_global_rw_en_o(macro_global_rw_en_o),.macro_global_rw_mode_o(macro_global_rw_mode_o),
    .macro_global_row_addr_o(macro_global_row_addr_o),.macro_global_wdata_o(macro_global_wdata_o),
    .macro_global_bwen_o(macro_global_bwen_o),.macro_global_ready_i(macro_global_ready_i),
    .macro_global_done_i(macro_global_done_i),.macro_err_valid_i(macro_err_valid_i),.macro_err_code_i(macro_err_code_i),
    .trace_write_o(trace_write_o),.trace_frame_o(trace_frame_o),.trace_node_o(trace_node_o),
    .trace_lanes_o(trace_lanes_o),.trace_addr_o(trace_addr_o),.trace_data_o(trace_data_o),
    .trace_frame_commit_o(trace_frame_commit_o),.saturation_count_o(saturation_count_o),
    .macro_program_count_o(macro_program_count_o),.macro_compute_count_o(macro_compute_count_o)
  );
endmodule
