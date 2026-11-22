`timescale 1ns/1ps
`include "tb/v1/models/abi2_cim_macro_model.sv"
module kws_pcm_stream_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;
  `include "rtl/kws/stream/kws_stream_profile.svh"
`ifdef KWS_QUIET_PCM_TEST
  localparam bit QUIET_TEST = 1'b1;
`else
  localparam bit QUIET_TEST = 1'b0;
`endif
`ifdef KWS_QUIET_PCM_TIGHT_SUMS
  localparam logic signed [13:0] QUIET_TEST_ON_SUM = -14'sd2200;
  localparam logic signed [13:0] QUIET_TEST_OFF_SUM = -14'sd2240;
  localparam bit QUIET_THRESHOLDS_REQUIRED = 1'b1;
`else
  localparam logic signed [13:0] QUIET_TEST_ON_SUM = -14'sd4776;
  localparam logic signed [13:0] QUIET_TEST_OFF_SUM = -14'sd4816;
  localparam bit QUIET_THRESHOLDS_REQUIRED = 1'b0;
`endif
  logic clk_i,rst_ni,flush_i;
  logic start_valid_i;
  logic start_ready_o;
  logic [31:0] session_id_i;
  logic model_ready_i;
  logic [255:0] model_image_sha256_i;
  logic stop_i,abort_i;
  logic busy_o;
  logic [5:0] phase_o;
  logic done_valid_o;
  logic done_ready_i;
  logic [7:0] status_o;
  logic [31:0] session_id_o,frames_committed_o,decisions_o,max_frame_cycles_o;
  logic input_valid_i;
  logic input_ready_o;
  logic [63:0] input_data_i;
  logic input_last_i;
  logic [31:0] input_frame_i;
  logic output_valid_o;
  logic output_ready_i;
  logic [63:0] output_data_o;
  logic output_last_o;
  logic [31:0] output_window_end_o;
  logic output_startup_context_o;
  logic weight_load_valid_i;
  logic weight_load_ready_o;
  logic [1:0] weight_load_bank_i;
  logic [8:0] weight_load_row_i;
  logic [31:0] weight_load_data_i;
  logic [3:0] weight_load_strb_i;
  logic weight_load_commit_o;
  logic parameter_load_valid_i;
  logic parameter_load_ready_o;
  logic [1:0] parameter_load_bank_i;
  logic [8:0] parameter_load_row_i;
  logic [127:0] parameter_load_data_i;
  logic parameter_load_commit_o;
  logic lut_load_valid_i;
  logic lut_load_ready_o;
  logic [11:0] lut_load_addr_i;
  logic [7:0] lut_load_data_i;
  logic lut_load_commit_o,lut_load_bounds_error_o;
  logic macro_cim_en_o;
  logic [kws_macro_profile_pkg::COMPUTE_ROW_W-1:0] macro_cim_row_addr_o;
  logic [kws_macro_profile_pkg::XIN_WIDTH-1:0] macro_xin_o;
  logic macro_wsignd_cfg_o;
  logic [7:0] macro_reuse_count_cfg_o;
  logic macro_compute_ready_i;
  logic [kws_macro_profile_pkg::ACC_OUT_WIDTH-1:0] macro_acc_out_i;
  logic macro_acc_valid_i;
  logic macro_global_rw_en_o,macro_global_rw_mode_o;
  logic [kws_macro_profile_pkg::GLOBAL_ADDR_W-1:0] macro_global_row_addr_o;
  logic [kws_macro_profile_pkg::GLOBAL_DATA_W-1:0] macro_global_wdata_o;
  logic [kws_macro_profile_pkg::GLOBAL_BWEN_W-1:0] macro_global_bwen_o;
  logic macro_global_ready_i,macro_global_done_i;
  logic macro_err_valid_i;
  logic [3:0] macro_err_code_i;
  logic trace_write_o;
  logic [31:0] trace_frame_o;
  logic [6:0] trace_node_o;
  logic [3:0] trace_lanes_o;
  logic [3:0][12:0] trace_addr_o;
  logic [3:0][7:0] trace_data_o;
  logic trace_frame_commit_o;
  logic [31:0] saturation_count_o,macro_program_count_o,macro_compute_count_o;
  logic [31:0] weight_bank0[512],weight_bank1[512],weight_bank2[512],weight_bank3[512];
  logic [127:0] param_bank0[512],param_bank1[512],param_bank2[512],param_bank3[512];
  logic [7:0] lut_mem[3072],input_mem[14400],logit_mem[4320],column_data[2000000];
  logic [127:0] column_meta[25000];
  logic [31:0] counts[4],pcm_counts[4];
  logic [31:0] quiet_counts[8],quiet_windows[360];
  logic [7:0] quiet_startup[360];
  logic signed [15:0] quiet_thresholds[2];
  logic [31:0] quiet_skipped,quiet_restores,quiet_restore_cycles;
  bit quiet_counters_captured;
  logic pcm_valid_i,pcm_ready_o;
  logic [15:0] pcm_i,pcm_mem[64000];
  logic [5:0] npu_phase_o;
  logic [31:0] fe_frames_emitted_o;
  logic [10:0] pcm_level_o;
  logic trace_feature_valid_o,trace_feature_ready_o,trace_feature_last_o,trace_feature_to_npu_o;
  logic [63:0] trace_feature_data_o;
  logic [2:0] trace_feature_beat_o;
  logic [31:0] trace_feature_frame_o,trace_feature_session_o;
  integer feature_beats,discarded_beats,feature_last_cycle,max_feature_interval,pcm_stalls,pcm_accepts;
  integer boundary_cases,packet_abort_cases,logit_abort_cases;
  bit forbid_pcm_accept,output_manual_control,output_manual_ready,output_auto_ready;
  logic [7:0] scored_status_expect;
  logic [31:0] gap_sums[11520];
  integer column_index[360][69];
  bit seen[2000000],gap_seen[11520];
  integer checked_bytes,checked_gap,output_beats,total_checked,total_gap,total_decisions,mode,seed,cycles,output_stalls;
  bit score_enable;
  bit held_output,macro_seen[69];
  logic [97:0] held_payload;
  integer session_macro_compute,session_macro_program,bad_expect;
  integer clock_half_period=0;
  integer sample_deadline_miss,max_sample_wait_cycles,realtime_samples;
  integer session_pcm_samples,first_pcm_cycle,first_frontier_cycle,first_feature_cycle;
  integer first_logit_valid_cycle,first_logit_handshake_cycle,first_logit_complete_cycle;
  integer last_logit_complete_cycle,min_logit_interval,max_logit_interval;
  integer startup_results,full_context_results,first_full_context_cycle;
  string fixture,mempath;
  task automatic check_file(input string path);
    integer fd;
    begin fd=$fopen(path,"r");if(fd==0)$fatal(1,"missing fixture %s",path);$fclose(fd);end
  endtask
  kws_pcm_stream_top #(.QUIET_ENABLE(QUIET_TEST), .QUIET_ON_SUM(QUIET_TEST_ON_SUM),
    .QUIET_OFF_SUM(QUIET_TEST_OFF_SUM)) u_dut(.*);
  abi2_cim_macro_model u_macro_model (
    .clk_i(clk_i),.rst_ni(rst_ni),.cim_en_i(macro_cim_en_o),
    .cim_row_addr_i(macro_cim_row_addr_o),.xin_i(macro_xin_o),
    .wsignd_cfg_i(macro_wsignd_cfg_o),.reuse_count_cfg_i(macro_reuse_count_cfg_o),
    .compute_ready_o(macro_compute_ready_i),.acc_out_o(macro_acc_out_i),.acc_valid_o(macro_acc_valid_i),
    .global_rw_en_i(macro_global_rw_en_o),.global_rw_mode_i(macro_global_rw_mode_o),
    .global_row_addr_i(macro_global_row_addr_o),.global_wdata_i(macro_global_wdata_o),
    .global_bwen_i(macro_global_bwen_o),.global_ready_o(macro_global_ready_i),
    .global_done_o(macro_global_done_i),.err_valid_o(macro_err_valid_i),.err_code_o(macro_err_code_i));
  initial begin
    wait(clock_half_period>0);
    forever #(clock_half_period) clk_i=~clk_i;
  end
  always @(negedge clk_i) if(rst_ni) output_auto_ready=(cycles%7<4);
  assign output_ready_i=output_manual_control?output_manual_ready:output_auto_ready;
  always @(posedge clk_i) begin : monitor
    integer m,tid,slot,base,cout,groups,rel,element,idx,b,d;
    logic [127:0] raw;
    logic [7:0] expected_byte;
    if(rst_ni) begin
      cycles=cycles+1;
      if(held_output&&!flush_i && (!output_valid_o||{output_data_o,output_last_o,output_window_end_o,output_startup_context_o}!==held_payload))
        $fatal(1,"held result payload changed");
      held_output=output_valid_o&&!output_ready_i&&!flush_i;
      held_payload={output_data_o,output_last_o,output_window_end_o,output_startup_context_o};
      // The PCM wrapper acknowledges child completion before exposing its
      // terminal status. Take the child counters on that internal handshake.
      if(QUIET_TEST&&score_enable&&u_dut.npu_done_fire) begin
        quiet_skipped=u_dut.u_npu.quiet_skipped_frames_o;
        quiet_restores=u_dut.u_npu.quiet_restores_o;
        quiet_restore_cycles=u_dut.u_npu.quiet_restore_max_cycles_o;
        quiet_counters_captured=1;
      end
      if(pcm_valid_i&&pcm_ready_o)begin
        if(forbid_pcm_accept)$fatal(1,"PCM accepted after STOP boundary");
        pcm_accepts=pcm_accepts+1;
        if(score_enable)begin
          if(first_pcm_cycle<0)first_pcm_cycle=cycles;
          session_pcm_samples=session_pcm_samples+1;
          if(session_pcm_samples==160*STREAM_FIRST_DECISION_INPUT_FRAME+224)
            first_frontier_cycle=cycles;
        end
      end
      if(pcm_valid_i&&!pcm_ready_o)pcm_stalls=pcm_stalls+1;
      if(trace_feature_valid_o&&trace_feature_ready_o&&!trace_feature_to_npu_o)discarded_beats=discarded_beats+1;
      if(score_enable&&(QUIET_TEST ? trace_feature_valid_o&&trace_feature_ready_o :
           trace_feature_to_npu_o)) begin
        if(trace_feature_frame_o!==32'(feature_beats/5)||trace_feature_beat_o!==(3'(feature_beats%5))||
           trace_feature_last_o!==(feature_beats%5==4)||trace_feature_session_o!==session_id_i)
          $fatal(1,"actual FE handoff metadata mismatch beat=%0d",feature_beats);
        for(b=0;b<8;b=b+1)
          if(trace_feature_data_o[b*8+:8]!==input_mem[feature_beats*8+b])$fatal(1,"actual FE bytes mismatch beat=%0d lane=%0d",feature_beats,b);
        if(trace_feature_last_o) begin
          if(QUIET_TEST&&trace_feature_frame_o[5:0]==6'd63)
            $display("QUIET_PCM FE frame=%0d cycles=%0d",trace_feature_frame_o,cycles);
          if(trace_feature_frame_o==STREAM_FIRST_DECISION_INPUT_FRAME)first_feature_cycle=cycles;
          if(feature_last_cycle!=0&&cycles-feature_last_cycle>max_feature_interval)max_feature_interval=cycles-feature_last_cycle;
          feature_last_cycle=cycles;
        end
        feature_beats=feature_beats+1;
      end
      if(score_enable&&macro_cim_en_o&&macro_compute_ready_i) begin
        macro_seen[trace_node_o]=1;session_macro_compute=session_macro_compute+1;
      end
      if(score_enable&&macro_global_rw_en_o&&macro_global_ready_i)session_macro_program=session_macro_program+1;
      if(output_valid_o&&!output_ready_i) output_stalls=output_stalls+1;
      if(done_valid_o&&status_o!=scored_status_expect&&score_enable)
        $fatal(1,"unexpected terminal status=%02x expected=%02x phase=%0d frame=%0d node=%0d",status_o,scored_status_expect,phase_o,trace_frame_o,trace_node_o);
      if(score_enable&&!QUIET_TEST&&u_dut.u_npu.u_execute.nfu_packet_valid&&u_dut.u_npu.u_execute.nfu_packet_ready&&trace_node_o==67) begin
        for(b=0;b<4;b=b+1) if(u_dut.u_npu.u_execute.nfu_packet.lane_valid[b]) begin
          idx=(int'(trace_frame_o)-STREAM_LAG)*32+int'(u_dut.u_npu.u_execute.nfu_packet.oc[b]);
          if((^{trace_frame_o,u_dut.u_npu.u_execute.nfu_packet.oc[b]})===1'bx ||
             trace_frame_o<STREAM_LAG||trace_frame_o>=counts[2]||u_dut.u_npu.u_execute.nfu_packet.oc[b]>=32||
             idx<0||idx>=(int'(counts[2])-STREAM_LAG)*32||u_dut.u_npu.u_execute.nfu_packet.lane_data[b]!==gap_sums[idx])
            $fatal(1,"GAP INT32 mismatch frame=%0d channel=%0d",trace_frame_o,u_dut.u_npu.u_execute.nfu_packet.oc[b]);
          if(gap_seen[idx])$fatal(1,"duplicate GAP sum element %0d",idx);
          gap_seen[idx]=1;checked_gap=checked_gap+1;
        end
      end
      if(score_enable&&!QUIET_TEST&&trace_write_o) begin
        d=int'(trace_node_o);
        if((^{trace_frame_o,trace_node_o,trace_lanes_o})===1'bx||trace_frame_o>=counts[2]||d>=69)
          $fatal(1,"trace identity/lane bounds");
        m=column_index[trace_frame_o][d];
        if(m<0) $fatal(1,"unexpected column frame=%0d step=%0d",trace_frame_o,d);
        raw=stream_descriptor(d);cout=(raw>>(DESC_COUT_WORD*32+DESC_COUT_SHIFT))&63;groups=(cout+3)/4;
        tid=stream_output_tensor(d);slot=(int'(trace_frame_o)-stream_node_lag(d))%stream_tensor_depth(tid);
        base=stream_tensor_base(tid)+slot*stream_tensor_stride(tid);
        for(b=0;b<4;b=b+1) if(trace_lanes_o[b]) begin
          rel=int'(trace_addr_o[b])-base;element=(rel/groups)*cout+(rel%groups)*4+b;
          if((^trace_addr_o[b])===1'bx||rel<0||rel>=stream_tensor_stride(tid)||element<0||element>=int'(column_meta[m][31:0]))
            $fatal(1,"address mismatch frame=%0d step=%0d bank=%0d addr=%0d base=%0d",trace_frame_o,d,b,trace_addr_o[b],base);
          idx=int'(column_meta[m][63:32])+element;
          if(seen[idx]) $fatal(1,"duplicate column element %0d",idx);
          if(trace_data_o[b]!==column_data[idx]) $fatal(1,"COLUMN mismatch f=%0d d=%0d el=%0d got=%02x exp=%02x addr=%0d",trace_frame_o,d,element,trace_data_o[b],column_data[idx],trace_addr_o[b]);
          seen[idx]=1;checked_bytes=checked_bytes+1;
        end
      end
      if(score_enable&&output_valid_o&&first_logit_valid_cycle<0)first_logit_valid_cycle=cycles;
      if(score_enable&&output_valid_o&&output_ready_i) begin
        d=output_beats/2;
        if(output_beats==0)first_logit_handshake_cycle=cycles;
        if(output_last_o)begin
          if(first_logit_complete_cycle<0)first_logit_complete_cycle=cycles;
          if(last_logit_complete_cycle>=0)begin
            if(cycles-last_logit_complete_cycle<min_logit_interval)min_logit_interval=cycles-last_logit_complete_cycle;
            if(cycles-last_logit_complete_cycle>max_logit_interval)max_logit_interval=cycles-last_logit_complete_cycle;
          end
          last_logit_complete_cycle=cycles;
          if(output_startup_context_o)startup_results=startup_results+1;
          else begin
            full_context_results=full_context_results+1;
            if(first_full_context_cycle<0)first_full_context_cycle=cycles;
          end
        end
        if(d>=int'(counts[3])) $fatal(1,"extra result");
        if(output_last_o!==(output_beats%2==1)||
           output_window_end_o!==(QUIET_TEST ? quiet_windows[d] : 32'(STREAM_WINDOW-1+d))||
           output_startup_context_o!==(QUIET_TEST ? quiet_startup[d][0] :
             (d<STREAM_FIRST_FULL_CONTEXT_INPUT_FRAME-STREAM_FIRST_DECISION_INPUT_FRAME)))
          $fatal(1,"output metadata mismatch beat=%0d end=%0d",output_beats,output_window_end_o);
        for(b=0;b<8;b=b+1) begin
          idx=(output_beats%2)*8+b;expected_byte=(idx<12)?logit_mem[d*12+idx]:8'h00;
          if(output_data_o[b*8+:8]!==expected_byte) $fatal(1,"LOGIT mismatch decision=%0d byte=%0d",d,idx);
        end
        output_beats=output_beats+1;
      end
    end
  end
  // Validate every expected element before simulation, including reused array
  // storage between sessions. This complements the runner's file hashes.
  task automatic validate_fixture;
    integer f,d,offset,size,cursor,previous_frame,previous_step;
    bit required_column;
    begin
      for(integer fi=0;fi<360;fi=fi+1)
        for(integer di=0;di<69;di=di+1)column_index[fi][di]=-1;
      cursor=0;previous_frame=-1;previous_step=-1;
      for(integer i=0;i<int'(counts[0]);i=i+1)begin
        if((^column_meta[i])===1'bx)$fatal(1,"unknown column metadata row %0d",i);
        f=int'(column_meta[i][127:96]);d=int'(column_meta[i][95:64]);
        offset=int'(column_meta[i][63:32]);size=int'(column_meta[i][31:0]);
        if(f<0||f>=int'(counts[2])||d<0||d>=69||offset!=cursor||size<=0||size>int'(counts[1])-cursor)
          $fatal(1,"column metadata bounds/contiguity row %0d",i);
        if(f<previous_frame||(f==previous_frame&&d<=previous_step)||column_index[f][d]>=0)
          $fatal(1,"column metadata duplicate/order row %0d",i);
        if(size!=stream_output_count(d))$fatal(1,"column metadata shape row %0d",i);
        column_index[f][d]=i;cursor=cursor+size;previous_frame=f;previous_step=d;
      end
      if(cursor!=int'(counts[1]))$fatal(1,"column metadata total bytes");
      for(f=0;f<int'(counts[2]);f=f+1)for(d=0;d<69;d=d+1)begin
        required_column=(f>=stream_node_lag(d))&&(d!=STREAM_FC_STEP||f>=STREAM_FIRST_DECISION_INPUT_FRAME);
        if((column_index[f][d]>=0)!=required_column)$fatal(1,"missing/unexpected fixture column frame=%0d step=%0d",f,d);
      end
      for(integer i=0;i<int'(counts[1]);i=i+1)
        if((^column_data[i])===1'bx)$fatal(1,"unknown column data byte %0d",i);
      for(integer i=0;i<int'(counts[2])*40;i=i+1)
        if((^input_mem[i])===1'bx)$fatal(1,"unknown input byte %0d",i);
      for(integer i=0;i<int'(counts[3])*12;i=i+1)
        if((^logit_mem[i])===1'bx)$fatal(1,"unknown logit byte %0d",i);
      for(integer i=0;i<(int'(counts[2])-STREAM_LAG)*32;i=i+1)
        if((^gap_sums[i])===1'bx)$fatal(1,"unknown GAP sum %0d",i);
    end
  endtask
  task automatic load_model;
    integer bank,row;
    begin
      mempath=$sformatf("%s/model/weight_bank0.mem",fixture);check_file(mempath);$readmemh(mempath,weight_bank0);
      mempath=$sformatf("%s/model/weight_bank1.mem",fixture);check_file(mempath);$readmemh(mempath,weight_bank1);
      mempath=$sformatf("%s/model/weight_bank2.mem",fixture);check_file(mempath);$readmemh(mempath,weight_bank2);
      mempath=$sformatf("%s/model/weight_bank3.mem",fixture);check_file(mempath);$readmemh(mempath,weight_bank3);
      mempath=$sformatf("%s/model/param_bank0.mem",fixture);check_file(mempath);$readmemh(mempath,param_bank0);
      mempath=$sformatf("%s/model/param_bank1.mem",fixture);check_file(mempath);$readmemh(mempath,param_bank1);
      mempath=$sformatf("%s/model/param_bank2.mem",fixture);check_file(mempath);$readmemh(mempath,param_bank2);
      mempath=$sformatf("%s/model/param_bank3.mem",fixture);check_file(mempath);$readmemh(mempath,param_bank3);
      mempath=$sformatf("%s/model/lut.mem",fixture);check_file(mempath);$readmemh(mempath,lut_mem);
      for(row=0;row<512;row=row+1)
        if((^{weight_bank0[row],weight_bank1[row],weight_bank2[row],weight_bank3[row],
              param_bank0[row],param_bank1[row],param_bank2[row],param_bank3[row]})===1'bx)
          $fatal(1,"unknown model bank row %0d",row);
      for(row=0;row<3072;row=row+1)if((^lut_mem[row])===1'bx)$fatal(1,"unknown model LUT byte %0d",row);
      for(bank=0;bank<4;bank=bank+1) for(row=0;row<512;row=row+1) begin
        @(negedge clk_i);weight_load_valid_i=1;weight_load_bank_i=2'(bank);weight_load_row_i=9'(row);
        case(bank) 0:weight_load_data_i=weight_bank0[row];1:weight_load_data_i=weight_bank1[row];2:weight_load_data_i=weight_bank2[row];3:weight_load_data_i=weight_bank3[row];endcase
        do @(posedge clk_i);while(!weight_load_ready_o);
        @(negedge clk_i);weight_load_valid_i=0;if(!weight_load_commit_o)$fatal(1,"weight load commit");
        parameter_load_valid_i=1;parameter_load_bank_i=2'(bank);parameter_load_row_i=9'(row);
        case(bank) 0:parameter_load_data_i=param_bank0[row];1:parameter_load_data_i=param_bank1[row];2:parameter_load_data_i=param_bank2[row];3:parameter_load_data_i=param_bank3[row];endcase
        do @(posedge clk_i);while(!parameter_load_ready_o);
        @(negedge clk_i);parameter_load_valid_i=0;if(!parameter_load_commit_o)$fatal(1,"parameter load commit");
      end
      for(row=0;row<3072;row=row+1) begin
        @(negedge clk_i);lut_load_valid_i=1;lut_load_addr_i=12'(row);lut_load_data_i=lut_mem[row];
        do @(posedge clk_i);while(!lut_load_ready_o);
        @(negedge clk_i);lut_load_valid_i=0;if(!lut_load_commit_o||lut_load_bounds_error_o)$fatal(1,"lut load commit");
      end
      model_ready_i=1;
    end
  endtask
  task automatic start_session;
    begin
      @(negedge clk_i);start_valid_i=1;
      do @(posedge clk_i);while(!start_ready_o);
      @(negedge clk_i);start_valid_i=0;
      if(frames_committed_o!==0||decisions_o!==0||max_frame_cycles_o!==0||
         fe_frames_emitted_o!==0||pcm_level_o!==0)
        $fatal(1,"new START exposed preceding session statistics");
    end
  endtask
  task automatic consume_done(input logic[7:0] expected_status);
    logic [178:0] saved_completion;
    begin
      wait(done_valid_o);@(negedge clk_i);
      if(status_o!==expected_status||session_id_o!==session_id_i) $fatal(1,"terminal mismatch got=%02x expected=%02x",status_o,expected_status);
      saved_completion={status_o,session_id_o,frames_committed_o,decisions_o,max_frame_cycles_o,fe_frames_emitted_o,pcm_level_o};
      repeat(5)begin
        @(negedge clk_i);
        if(!done_valid_o||{status_o,session_id_o,frames_committed_o,decisions_o,max_frame_cycles_o,fe_frames_emitted_o,pcm_level_o}!==saved_completion)
          $fatal(1,"completion identity/statistics not held");
      end
      done_ready_i=1;@(negedge clk_i);done_ready_i=0;
      if(busy_o) $fatal(1,"busy after completion");
    end
  endtask
  task automatic load_pcm_fixture;
    string prefix;
    begin
      prefix=$sformatf("%s/pcm_fixture/session0",fixture);
      for(integer i=0;i<4;i=i+1)begin counts[i]='x;pcm_counts[i]='x;end
      mempath=$sformatf("%s/column_counts.mem",prefix);check_file(mempath);$readmemh(mempath,counts);
      if((^{counts[0],counts[1],counts[2],counts[3]})===1'bx||
        counts[2]<=STREAM_FIRST_DECISION_INPUT_FRAME||counts[2]>360||
        counts[3]!==(counts[2]-STREAM_FIRST_DECISION_INPUT_FRAME)||
        counts[0]==0||counts[0]>25000||counts[1]==0||counts[1]>2000000)$fatal(1,"invalid PCM fixture counts");
      mempath=$sformatf("%s/pcm_fixture/counts.mem",fixture);check_file(mempath);$readmemh(mempath,pcm_counts);
      if((^{pcm_counts[0],pcm_counts[1],pcm_counts[2],pcm_counts[3]})===1'bx||
        pcm_counts[0]<32000||pcm_counts[0]>64000||
        counts[2]!==((pcm_counts[0]-224)/160+1)||
        pcm_counts[1]!==counts[2]||pcm_counts[2]!==counts[2]*5||pcm_counts[3]!==counts[3])
        $fatal(1,"PCM sample/feature/decision counts inconsistent");
      for(integer i=0;i<int'(counts[0]);i=i+1)column_meta[i]='x;
      for(integer i=0;i<int'(counts[1]);i=i+1)column_data[i]='x;
      for(integer i=0;i<int'(counts[2])*40;i=i+1)input_mem[i]='x;
      for(integer i=0;i<int'(counts[3])*12;i=i+1)logit_mem[i]='x;
      for(integer i=0;i<(int'(counts[2])-STREAM_LAG)*32;i=i+1)gap_sums[i]='x;
      for(integer i=0;i<int'(pcm_counts[0]);i=i+1)pcm_mem[i]='x;
      mempath=$sformatf("%s/column_meta.mem",prefix);check_file(mempath);$readmemh(mempath,column_meta,0,counts[0]-1);
      mempath=$sformatf("%s/column_data.mem",prefix);check_file(mempath);$readmemh(mempath,column_data,0,counts[1]-1);
      mempath=$sformatf("%s/gap_sums.mem",prefix);check_file(mempath);$readmemh(mempath,gap_sums,0,(counts[2]-STREAM_LAG)*32-1);
      mempath=$sformatf("%s/pcm_fixture/feature.mem",fixture);check_file(mempath);$readmemh(mempath,input_mem,0,counts[2]*40-1);
      mempath=$sformatf("%s/pcm_fixture/logits.mem",fixture);check_file(mempath);$readmemh(mempath,logit_mem,0,counts[3]*12-1);
      mempath=$sformatf("%s/pcm_fixture/pcm.mem",fixture);check_file(mempath);$readmemh(mempath,pcm_mem,0,pcm_counts[0]-1);
      validate_fixture();
      for(integer i=0;i<int'(pcm_counts[0]);i=i+1)if((^pcm_mem[i])===1'bx)$fatal(1,"unknown PCM sample %0d",i);
    end
  endtask
  task automatic send_pcm(input integer samples);
    begin
      for(integer i=0;i<samples;i=i+1)begin
        @(negedge clk_i);pcm_valid_i=1;pcm_i=pcm_mem[i];
        do @(posedge clk_i);while(!pcm_ready_o);
        @(negedge clk_i);pcm_valid_i=0;
      end
    end
  endtask
  task automatic prepare_score(input logic[7:0] terminal_status);
    begin
      for(integer i=0;i<int'(counts[1]);i=i+1)seen[i]=0;
      for(integer i=0;i<$size(gap_seen);i=i+1)gap_seen[i]=0;
      for(integer i=0;i<69;i=i+1)macro_seen[i]=0;
      checked_bytes=0;checked_gap=0;output_beats=0;feature_beats=0;feature_last_cycle=0;max_feature_interval=0;
      session_pcm_samples=0;first_pcm_cycle=-1;first_frontier_cycle=-1;first_feature_cycle=-1;
      first_logit_valid_cycle=-1;first_logit_handshake_cycle=-1;first_logit_complete_cycle=-1;
      last_logit_complete_cycle=-1;min_logit_interval=32'h7fffffff;max_logit_interval=0;
      startup_results=0;full_context_results=0;first_full_context_cycle=-1;
      session_macro_compute=0;session_macro_program=0;scored_status_expect=terminal_status;score_enable=1;
    end
  endtask
  task automatic finish_score(input integer samples,input integer frames,input integer begin_cycle);
    integer expected_bytes;
    begin
      expected_bytes=0;
      for(integer i=0;i<int'(counts[0]);i=i+1)if(column_meta[i][127:96]<frames)expected_bytes=expected_bytes+int'(column_meta[i][31:0]);
      if(checked_bytes!=expected_bytes||feature_beats!=5*frames||frames_committed_o!=frames||fe_frames_emitted_o!=frames||
         output_beats!=2*((frames>STREAM_FIRST_DECISION_INPUT_FRAME)?frames-STREAM_FIRST_DECISION_INPUT_FRAME:0)||decisions_o!=output_beats/2||checked_gap!=((frames>STREAM_LAG)?(frames-STREAM_LAG)*32:0)||
         startup_results+full_context_results!=decisions_o||
         full_context_results!=((frames>STREAM_FIRST_FULL_CONTEXT_INPUT_FRAME)?frames-STREAM_FIRST_FULL_CONTEXT_INPUT_FRAME:0))
        $fatal(1,"PCM chain comparison counts checked=%0d/%0d feature=%0d frames=%0d FE=%0d out=%0d",checked_bytes,expected_bytes,feature_beats,frames_committed_o,fe_frames_emitted_o,output_beats);
      $display("PCM_SESSION samples=%0d frames=%0d decisions=%0d column_bytes=%0d gap_values=%0d cycles=%0d max_feature_interval=%0d npu_max_frame_cycles=%0d macro_program=%0d macro_compute=%0d",samples,frames,output_beats/2,checked_bytes,checked_gap,cycles-begin_cycle,max_feature_interval,max_frame_cycles_o,session_macro_program,session_macro_compute);
      if(decisions_o>0)begin
        if(first_pcm_cycle<0||first_frontier_cycle<0||first_feature_cycle<first_frontier_cycle||
           first_logit_valid_cycle<first_feature_cycle||first_logit_handshake_cycle<first_logit_valid_cycle||
           first_logit_complete_cycle<first_logit_handshake_cycle)
          $fatal(1,"PCM observed latency ordering");
        $display("PCM_TIMING startup_results=%0d full_context_results=%0d first_pcm_to_valid_cycles=%0d frontier_to_feature_cycles=%0d feature_to_valid_cycles=%0d first_valid_to_handshake_cycles=%0d first_packet_cycles=%0d min_logit_interval_cycles=%0d max_logit_interval_cycles=%0d first_full_context_from_pcm_cycles=%0d",
          startup_results,full_context_results,first_logit_valid_cycle-first_pcm_cycle,
          first_feature_cycle-first_frontier_cycle,first_logit_valid_cycle-first_feature_cycle,
          first_logit_handshake_cycle-first_logit_valid_cycle,first_logit_complete_cycle-first_logit_handshake_cycle,
          (decisions_o>1)?min_logit_interval:0,max_logit_interval,
          (full_context_results>0)?first_full_context_cycle-first_pcm_cycle:-1);
      end
      total_checked=total_checked+checked_bytes;total_gap=total_gap+checked_gap;total_decisions=total_decisions+output_beats/2;score_enable=0;
    end
  endtask
  task automatic run_pcm(input integer samples,input integer frames);
    integer begin_cycle;
    begin
      prepare_score(0);start_session();begin_cycle=cycles;
      send_pcm(samples);
      @(negedge clk_i);stop_i=1;@(negedge clk_i);stop_i=0;consume_done(0);
      finish_score(samples,frames,begin_cycle);
    end
  endtask
  task automatic run_quiet_pcm;
    integer wake_result,threshold_file;
    begin
      mempath=$sformatf("%s/quiet_pcm_thresholds.mem",fixture);
      threshold_file=$fopen(mempath,"r");
      if(threshold_file!=0) begin
        $fclose(threshold_file);
        $readmemh(mempath,quiet_thresholds);
        if(quiet_thresholds[0]!==16'(QUIET_TEST_ON_SUM)||quiet_thresholds[1]!==16'(QUIET_TEST_OFF_SUM))
          $fatal(1,"quiet PCM threshold mismatch fixture=%0d/%0d selected=%0d/%0d",
            quiet_thresholds[0],quiet_thresholds[1],QUIET_TEST_ON_SUM,QUIET_TEST_OFF_SUM);
      end else if(QUIET_THRESHOLDS_REQUIRED)$fatal(1,"missing quiet PCM threshold fixture");
      $display("QUIET_PCM thresholds on_sum=%0d off_sum=%0d",QUIET_TEST_ON_SUM,QUIET_TEST_OFF_SUM);
      mempath=$sformatf("%s/quiet_pcm_counts.mem",fixture);check_file(mempath);$readmemh(mempath,quiet_counts);
      for(integer i=0;i<$size(quiet_counts);i=i+1)
        if((^quiet_counts[i])===1'bx)$fatal(1,"invalid quiet PCM count %0d",i);
      if(quiet_counts[0]==0||quiet_counts[0]>$size(pcm_mem)||
         quiet_counts[1]>$size(input_mem)/40||quiet_counts[3]>$size(quiet_windows)||
         quiet_counts[1]!=quiet_counts[2]+quiet_counts[4]||
         quiet_counts[3]!=quiet_counts[2]-STREAM_FIRST_DECISION_INPUT_FRAME||
         quiet_counts[5]!=1||quiet_counts[6]!=267||quiet_counts[7]<=quiet_counts[6])
        $fatal(1,"quiet PCM counts");
      counts[1]=0;
      counts[3]=quiet_counts[3];
      mempath=$sformatf("%s/quiet_pcm_samples.mem",fixture);check_file(mempath);$readmemh(mempath,pcm_mem,0,quiet_counts[0]-1);
      mempath=$sformatf("%s/quiet_pcm_features.mem",fixture);check_file(mempath);$readmemh(mempath,input_mem,0,quiet_counts[1]*40-1);
      mempath=$sformatf("%s/quiet_pcm_windows.mem",fixture);check_file(mempath);$readmemh(mempath,quiet_windows,0,quiet_counts[3]-1);
      mempath=$sformatf("%s/quiet_pcm_startup.mem",fixture);check_file(mempath);$readmemh(mempath,quiet_startup,0,quiet_counts[3]-1);
      mempath=$sformatf("%s/quiet_pcm_logits.mem",fixture);check_file(mempath);$readmemh(mempath,logit_mem,0,quiet_counts[3]*12-1);
      for(integer i=0;i<int'(quiet_counts[0]);i=i+1)
        if((^pcm_mem[i])===1'bx)$fatal(1,"invalid PCM sample %0d",i);
      for(integer i=0;i<int'(quiet_counts[1])*40;i=i+1)
        if((^input_mem[i])===1'bx)$fatal(1,"invalid feature byte %0d",i);
      for(integer i=0;i<int'(quiet_counts[3])*12;i=i+1)
        if((^logit_mem[i])===1'bx)$fatal(1,"invalid logit byte %0d",i);
      wake_result=int'(quiet_counts[6])-STREAM_FIRST_DECISION_INPUT_FRAME;
      for(integer i=0;i<int'(quiet_counts[3]);i=i+1) begin
        if((^quiet_windows[i])===1'bx||quiet_startup[i]>1||(^quiet_startup[i])===1'bx||
           quiet_windows[i]!==32'(STREAM_FIRST_DECISION_INPUT_FRAME+i+
                            ((i>=wake_result)?int'(quiet_counts[4]):0)))
          $fatal(1,"invalid sparse window %0d",i);
      end
      if(quiet_windows[wake_result]!==quiet_counts[7]||quiet_startup[wake_result]!==0)
        $fatal(1,"quiet PCM fixture omits the wake decision");
      quiet_counters_captured=0;quiet_skipped=0;quiet_restores=0;quiet_restore_cycles=0;
      prepare_score(0);start_session();
      send_pcm(quiet_counts[0]);
      @(negedge clk_i);stop_i=1;@(negedge clk_i);stop_i=0;
      wait(done_valid_o);@(negedge clk_i);
      if(session_pcm_samples!=quiet_counts[0]||feature_beats!=5*quiet_counts[1]||
         fe_frames_emitted_o!==quiet_counts[1]||frames_committed_o!==quiet_counts[2]||
         output_beats!=2*quiet_counts[3]||decisions_o!==quiet_counts[3]||output_stalls==0||
         !quiet_counters_captured||quiet_skipped!==quiet_counts[4]||
         quiet_restores!==quiet_counts[5]||quiet_restore_cycles==0)
        $fatal(1,"quiet PCM coverage samples=%0d FE=%0d committed=%0d decisions=%0d skipped=%0d restores=%0d",
          session_pcm_samples,fe_frames_emitted_o,frames_committed_o,decisions_o,quiet_skipped,quiet_restores);
      consume_done(0);
      score_enable=0;
      $display("kws_pcm_stream_tb PASS quiet=1 samples=%0d FE=%0d committed=%0d decisions=%0d skipped=%0d restores=%0d first_skip=%0d wake=%0d restore_cycles=%0d output_stalls=%0d cycles=%0d on_sum=%0d off_sum=%0d",
        session_pcm_samples,quiet_counts[1],quiet_counts[2],quiet_counts[3],quiet_counts[4],quiet_counts[5],
        quiet_counts[6],quiet_counts[7],quiet_restore_cycles,output_stalls,cycles,QUIET_TEST_ON_SUM,QUIET_TEST_OFF_SUM);
    end
  endtask
  task automatic run_pcm_realtime;
    integer begin_cycle,accepted_before,sample_epoch,arm_cycles,sampling_cycles;
    integer sample_deadline,next_deadline,sample_wait;
    bit accepted;
    begin
      prepare_score(0);start_session();begin_cycle=cycles;accepted_before=pcm_accepts;
      sample_deadline_miss=0;max_sample_wait_cycles=0;realtime_samples=0;
      // The host arms continuous sampling only after preflight has opened the
      // PCM ingress. Record that startup blind interval separately; do not hide
      // it in the paced source or move the epoch for any later backpressure.
      wait(pcm_ready_o);@(negedge clk_i);
      sample_epoch=cycles;arm_cycles=sample_epoch-begin_cycle;
      // Absolute release deadlines are floor(n*25_000_000/16_000) cycles
      // after the sampling epoch, for n=1..fixture samples. They do not move when the
      // one-sample source register stalls.
      // Release is on a falling edge; acceptance is on a subsequent rising edge.
      sample_deadline=sample_epoch+1562;
      for(integer i=0;i<int'(pcm_counts[0]);i=i+1)begin
        while(cycles<sample_deadline)@(negedge clk_i);
        if(cycles!=sample_deadline)$fatal(1,"realtime source missed release deadline sample=%0d cycle=%0d deadline=%0d",i,cycles,sample_deadline);
        pcm_valid_i=1;pcm_i=pcm_mem[i];
        next_deadline=sample_deadline+((i%2==0)?1563:1562);
        accepted=0;
        while(!accepted)begin
          @(posedge clk_i);accepted=(pcm_ready_o===1'b1);
          // Read the monitor's cycle counter at the falling edge to avoid a
          // race with its rising-edge update. Data/valid stay held while stalled.
          @(negedge clk_i);
          if(accepted)begin
            sample_wait=cycles-sample_deadline-1;
            if(sample_wait>max_sample_wait_cycles)max_sample_wait_cycles=sample_wait;
            realtime_samples=realtime_samples+1;pcm_valid_i=0;
          end else if(cycles>=next_deadline)begin
            sample_deadline_miss=sample_deadline_miss+1;
            $fatal(1,"PCM realtime overrun sample=%0d cycle=%0d next_deadline=%0d sample_deadline_miss=%0d",i,cycles,next_deadline,sample_deadline_miss);
          end
        end
        sample_deadline=next_deadline;
      end
      sampling_cycles=cycles-sample_epoch;
      @(negedge clk_i);stop_i=1;@(negedge clk_i);stop_i=0;consume_done(0);
      if(sample_deadline_miss!=0||realtime_samples!=pcm_counts[0]||pcm_accepts-accepted_before!=pcm_counts[0]||
         sample_deadline-sample_epoch!=((int'(pcm_counts[0])+1)*3125/2)||clock_half_period!=20)
        $fatal(1,"realtime sample/deadline/clock coverage gate");
      finish_score(pcm_counts[0],counts[2],begin_cycle);
      $display("PCM_REALTIME clock_hz=25000000 sample_hz=16000 interval_low=1562 interval_high=1563 samples=%0d frames=%0d decisions=%0d feature_bytes=%0d column_bytes=%0d gap_values=%0d logit_bytes=%0d sample_deadline_miss=%0d max_sample_wait_cycles=%0d arm_cycles=%0d sampling_cycles=%0d session_cycles=%0d",realtime_samples,frames_committed_o,decisions_o,feature_beats*8,checked_bytes,checked_gap,decisions_o*12,sample_deadline_miss,max_sample_wait_cycles,arm_cycles,sampling_cycles,cycles-begin_cycle);
    end
  endtask
  task automatic check_empty_session(input integer expected_pcm_level);
    begin
      if(frames_committed_o!==0||decisions_o!==0||max_frame_cycles_o!==0||
         fe_frames_emitted_o!==0||pcm_level_o!==11'(expected_pcm_level))
        $fatal(1,"empty-session statistics frames=%0d decisions=%0d cycles=%0d FE=%0d pcm=%0d expected_pcm=%0d",frames_committed_o,decisions_o,max_frame_cycles_o,fe_frames_emitted_o,pcm_level_o,expected_pcm_level);
    end
  endtask
  task automatic run_packet_abort;
    integer discarded_before;
    begin
      discarded_before=discarded_beats;
      start_session();send_pcm(257);
      // Observe an actual beat-1 handshake, then cancel before beat 2.
      do @(posedge clk_i);while(!(trace_feature_to_npu_o&&trace_feature_beat_o==1));
      @(negedge clk_i);abort_i=1;@(negedge clk_i);abort_i=0;consume_done(2);
      if(discarded_beats-discarded_before!=3||frames_committed_o!==0||decisions_o!==0||fe_frames_emitted_o!==1)
        $fatal(1,"FE packet abort drain delta=%0d frames=%0d decisions=%0d FE=%0d",discarded_beats-discarded_before,frames_committed_o,decisions_o,fe_frames_emitted_o);
      packet_abort_cases=packet_abort_cases+1;
      $display("PCM_BOUNDARY partial_feature_abort PASS discarded=3");
    end
  endtask
  task automatic run_held_pcm_stop;
    integer accepted_before;
    begin
      accepted_before=pcm_accepts;start_session();send_pcm(256);
      // Sample 257 would create frame 0. STOP owns this same edge, so it must
      // remain unaccepted even while its valid stays high through system DONE.
      @(negedge clk_i);pcm_valid_i=1;pcm_i=pcm_mem[256];stop_i=1;forbid_pcm_accept=1;
      @(posedge clk_i);if(pcm_ready_o)$fatal(1,"STOP accepted the held 257th PCM sample");
      @(negedge clk_i);stop_i=0;consume_done(0);
      check_empty_session(256);
      if(pcm_accepts-accepted_before!=256)$fatal(1,"held PCM STOP accepted an extra sample");
      pcm_valid_i=0;forbid_pcm_accept=0;boundary_cases=boundary_cases+1;
      $display("PCM_BOUNDARY held_pcm_stop PASS samples=256 frames=0");
    end
  endtask
  task automatic run_start_control(input bit request_abort);
    integer accepted_before;
    begin
      accepted_before=pcm_accepts;
      @(negedge clk_i);start_valid_i=1;stop_i=!request_abort;abort_i=request_abort;
      do @(posedge clk_i);while(!start_ready_o);
      @(negedge clk_i);start_valid_i=0;stop_i=0;abort_i=0;
      check_empty_session(0);
      consume_done(request_abort?8'h02:8'h00);check_empty_session(0);
      if(pcm_accepts!=accepted_before)$fatal(1,"START control accepted unexpected PCM");
      boundary_cases=boundary_cases+1;
      $display("PCM_BOUNDARY start_same_edge_%s PASS",request_abort?"abort":"stop");
    end
  endtask
  task automatic run_phase_abort(input bit during_fe_start);
    begin
      start_session();
      if(during_fe_start)wait(phase_o==6'd3);
      else wait(phase_o==6'd2&&npu_phase_o==6'd2);
      @(negedge clk_i);
      if((during_fe_start&&phase_o!=6'd3)||(!during_fe_start&&(phase_o!=6'd2||npu_phase_o!=6'd2)))
        $fatal(1,"ABORT stimulus missed intended startup phase");
      abort_i=1;
      @(posedge clk_i);
      if(during_fe_start&&!(u_dut.fe_begin_valid&&u_dut.fe_begin_ready))
        $fatal(1,"FE_START abort did not coincide with real FE begin handshake");
      @(negedge clk_i);abort_i=0;consume_done(2);check_empty_session(0);
      boundary_cases=boundary_cases+1;
      $display("PCM_BOUNDARY %s_abort PASS",during_fe_start?"fe_start":"preflight");
    end
  endtask
  task automatic run_logit_abort;
    integer begin_cycle,accepted_before,stalls_before;
    begin
      // Supply exactly the current FE frontier for the first generated decision.
      // No artificial future tail is supplied for either selected profile.
      prepare_score(2);output_manual_control=1;output_manual_ready=0;
      accepted_before=pcm_accepts;stalls_before=output_stalls;
      start_session();begin_cycle=cycles;send_pcm((160*STREAM_FIRST_DECISION_INPUT_FRAME+224));
      wait(output_valid_o);
      repeat(3)begin
        @(posedge clk_i);
        if(!output_valid_o||output_ready_i||output_last_o||output_beats!=0)
          $fatal(1,"first logit beat was not held before ABORT");
      end
      @(negedge clk_i);abort_i=1;
      @(posedge clk_i);
      if(!output_valid_o||output_ready_i||output_last_o)$fatal(1,"ABORT withdrew a published logit beat");
      @(negedge clk_i);abort_i=0;output_manual_ready=1;
      wait(output_beats==1);
      @(negedge clk_i);output_manual_ready=0;
      repeat(3)begin
        @(posedge clk_i);
        if(!output_valid_o||output_ready_i||!output_last_o||output_beats!=1)
          $fatal(1,"terminal logit beat was not held after ABORT");
      end
      @(negedge clk_i);output_manual_ready=1;consume_done(2);
      if(pcm_accepts-accepted_before!=(160*STREAM_FIRST_DECISION_INPUT_FRAME+224)||output_beats!=2||decisions_o!==1||
         frames_committed_o!==(STREAM_FIRST_DECISION_INPUT_FRAME+1)||output_stalls-stalls_before<6)
        $fatal(1,"published-logit abort counts PCM=%0d beats=%0d decisions=%0d frames=%0d stalls=%0d",pcm_accepts-accepted_before,output_beats,decisions_o,frames_committed_o,output_stalls-stalls_before);
      finish_score((160*STREAM_FIRST_DECISION_INPUT_FRAME+224),STREAM_FIRST_DECISION_INPUT_FRAME+1,begin_cycle);
      output_manual_control=0;logit_abort_cases=logit_abort_cases+1;
      $display("PCM_BOUNDARY held_logits_abort PASS frames=%0d decisions=1 beats=2",STREAM_FIRST_DECISION_INPUT_FRAME+1);
    end
  endtask
  initial begin
    clk_i=0;rst_ni=0;flush_i=0;start_valid_i=0;session_id_i=32'h12345678;model_ready_i=0;model_image_sha256_i=STREAM_IMAGE_SHA256;
    stop_i=0;abort_i=0;done_ready_i=0;input_valid_i=0;input_data_i=0;input_last_i=0;input_frame_i=0;
    output_manual_control=0;output_manual_ready=0;output_auto_ready=1;forbid_pcm_accept=0;scored_status_expect=0;
    weight_load_valid_i=0;weight_load_bank_i=0;weight_load_row_i=0;weight_load_data_i=0;weight_load_strb_i=15;
    parameter_load_valid_i=0;parameter_load_bank_i=0;parameter_load_row_i=0;parameter_load_data_i=0;
    lut_load_valid_i=0;lut_load_addr_i=0;lut_load_data_i=0;score_enable=0;checked_bytes=0;output_beats=0;
    total_checked=0;total_gap=0;checked_gap=0;total_decisions=0;cycles=0;output_stalls=0;mode=0;seed=1;
    held_output=0;held_payload=0;bad_expect=0;session_macro_compute=0;session_macro_program=0;
    pcm_valid_i=0;pcm_i=0;feature_beats=0;discarded_beats=0;feature_last_cycle=0;max_feature_interval=0;pcm_stalls=0;pcm_accepts=0;
    boundary_cases=0;packet_abort_cases=0;logit_abort_cases=0;
    sample_deadline_miss=0;max_sample_wait_cycles=0;realtime_samples=0;
    if(!$value$plusargs("FIXTURE=%s",fixture))$fatal(1,"FIXTURE required");
    if($value$plusargs("MODE=%d",mode))begin end
    if($value$plusargs("SEED=%d",seed))begin end
    if($value$plusargs("BAD_EXPECT=%d",bad_expect))begin end
    if(mode<0||mode>3)$fatal(1,"unsupported PCM mode %0d",mode);
    clock_half_period=(mode==3)?20:5;
    repeat(5)@(negedge clk_i);rst_ni=1;load_model();
    if(QUIET_TEST)begin
      run_quiet_pcm();
      $finish;
    end
    load_pcm_fixture();
    if(mode==3)begin
      run_pcm_realtime();
      if(total_decisions!=counts[3]||total_checked!=counts[1]||total_gap!=(counts[2]-STREAM_LAG)*32||output_stalls==0)
        $fatal(1,"realtime full numerical coverage gate");
    end else if(mode==2)begin
      run_logit_abort();
      if(logit_abort_cases!=1||total_decisions!=1)$fatal(1,"published-logit abort coverage gate");
    end else begin
      run_pcm((mode==1)?1200:pcm_counts[0],(mode==1)?7:counts[2]);
      run_packet_abort();
      run_pcm(1200,7);
      // FE was active in the preceding session; preflight rejection must expose
      // zero statistics for the newly accepted session, not its retained SRAM.
      model_image_sha256_i=0;start_session();consume_done(1);check_empty_session(0);
      model_image_sha256_i=STREAM_IMAGE_SHA256;boundary_cases=boundary_cases+1;
      $display("PCM_BOUNDARY bad_model_zero_statistics PASS");
      run_held_pcm_stop();run_start_control(0);run_start_control(1);
      run_phase_abort(0);run_phase_abort(1);
      start_session();wait(pcm_ready_o);@(negedge clk_i);abort_i=1;@(negedge clk_i);abort_i=0;
      consume_done(2);check_empty_session(0);boundary_cases=boundary_cases+1;
      $display("PCM_BOUNDARY ready_without_pcm_abort PASS");
      run_pcm(257,1);
      if(boundary_cases!=7||packet_abort_cases!=1||(mode==0&&(total_decisions!=counts[3]||output_stalls==0)))
        $fatal(1,"PCM boundary coverage gate");
    end
    if(total_checked==0)$fatal(1,"PCM numerical coverage gate");
    $display("kws_pcm_stream_tb PASS mode=%0d column_bytes=%0d gap_values=%0d decisions=%0d discarded_beats=%0d pcm_stalls=%0d boundaries=%0d packet_abort=%0d logit_abort=%0d cycles=%0d",mode,total_checked,total_gap,total_decisions,discarded_beats,pcm_stalls,boundary_cases,packet_abort_cases,logit_abort_cases,cycles);$finish;
  end
  initial begin
    wait(clock_half_period>0);
    // MODE 3 allows up to four seconds of paced PCM, plus bounded setup/drain.
    if(mode==3) #(64'd4500000000); else #2000000000;
    $fatal(1,"watchdog phase=%0d frame=%0d node=%0d",phase_o,trace_frame_o,trace_node_o);
  end
endmodule
