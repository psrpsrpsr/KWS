`timescale 1ns/1ps
`ifndef USE_SDCIM_CORE
`include "tb/v1/models/abi2_cim_macro_model.sv"
`endif
module kws_npu_stream_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;
  `include "rtl/kws/stream/kws_stream_profile.svh"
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
  logic [31:0] counts[4];
  logic [31:0] gap_sums[11520];
  integer column_index[360][69];
  bit seen[2000000],gap_seen[11520];
  logic [31:0] pre_lut_counts[2];
  logic [127:0] pre_lut_meta[5000];
  logic [7:0] pre_lut_data[200000];
  integer pre_lut_index[360][69];
  bit pre_lut_seen[200000],pre_lut_enabled;
  integer checked_pre_lut,total_pre_lut,bad_pre_lut,total_expected_decisions;
  integer checked_bytes,checked_gap,output_beats,total_checked,total_gap,total_decisions,mode,seed,cycles,output_stalls;
  bit score_enable;
  bit held_output,macro_seen[69];
  logic [97:0] held_payload;
  integer session_macro_compute,session_macro_program,bad_expect;
  integer parameter_reads,weight_reads,lut_reads,state_read_bytes,state_write_bytes,execute_cycles;
  string fixture,mempath;
  task automatic check_file(input string path);
    integer fd;
    begin fd=$fopen(path,"r");if(fd==0)$fatal(1,"missing fixture %s",path);$fclose(fd);end
  endtask
`ifdef USE_SDCIM_CORE
  `ifndef SDCIM_ARCH_BASELINE_PAR
    `define SDCIM_ARCH_BASELINE_PAR 1'b0
  `endif
  `ifndef SDCIM_SPARSE_OPT_EN
    `define SDCIM_SPARSE_OPT_EN 1'b1
  `endif
  `ifndef SDCIM_USE_LATCH_SCM
    `define SDCIM_USE_LATCH_SCM 1'b0
  `endif
  `ifndef SDCIM_K_PRUNE_PROG
    `define SDCIM_K_PRUNE_PROG 1'b0
  `endif
  kws_npu_stream_top #(.K_PRUNE_PROG(`SDCIM_K_PRUNE_PROG)) u_dut(.quiet_override_i(1'b0),.quiet_activity_i(2'd0),
    .quiet_sleeping_o(),.quiet_skipped_frames_o(),.quiet_restores_o(),.quiet_restore_max_cycles_o(),.*);
  abi2_sdcim_core #(
    .ARCH_BASELINE_PAR(`SDCIM_ARCH_BASELINE_PAR),
    .SPARSE_OPT_EN(`SDCIM_SPARSE_OPT_EN),
    .USE_LATCH_SCM(`SDCIM_USE_LATCH_SCM),
    .PERF_COUNTERS_EN(1'b1)
  ) u_macro_model (
    .clk_i(clk_i),.rst_ni(rst_ni),.cim_en_i(macro_cim_en_o),
    .cim_row_addr_i(macro_cim_row_addr_o),.xin_i(macro_xin_o),
    .wsignd_cfg_i(macro_wsignd_cfg_o),.reuse_count_cfg_i(macro_reuse_count_cfg_o),
    .compute_ready_o(macro_compute_ready_i),.acc_out_o(macro_acc_out_i),.acc_valid_o(macro_acc_valid_i),
    .global_rw_en_i(macro_global_rw_en_o),.global_rw_mode_i(macro_global_rw_mode_o),
    .global_row_addr_i(macro_global_row_addr_o),.global_wdata_i(macro_global_wdata_o),
    .global_bwen_i(macro_global_bwen_o),.global_ready_o(macro_global_ready_i),
    .global_done_o(macro_global_done_i),.err_valid_o(macro_err_valid_i),.err_code_o(macro_err_code_i));
`else
  kws_npu_stream_top u_dut(.quiet_override_i(1'b0),.quiet_activity_i(2'd0),
    .quiet_sleeping_o(),.quiet_skipped_frames_o(),.quiet_restores_o(),.quiet_restore_max_cycles_o(),.*);
  abi2_cim_macro_model u_macro_model (
    .clk_i(clk_i),.rst_ni(rst_ni),.cim_en_i(macro_cim_en_o),
    .cim_row_addr_i(macro_cim_row_addr_o),.xin_i(macro_xin_o),
    .wsignd_cfg_i(macro_wsignd_cfg_o),.reuse_count_cfg_i(macro_reuse_count_cfg_o),
    .compute_ready_o(macro_compute_ready_i),.acc_out_o(macro_acc_out_i),.acc_valid_o(macro_acc_valid_i),
    .global_rw_en_i(macro_global_rw_en_o),.global_rw_mode_i(macro_global_rw_mode_o),
    .global_row_addr_i(macro_global_row_addr_o),.global_wdata_i(macro_global_wdata_o),
    .global_bwen_i(macro_global_bwen_o),.global_ready_o(macro_global_ready_i),
    .global_done_o(macro_global_done_i),.err_valid_o(macro_err_valid_i),.err_code_o(macro_err_code_i));
`endif
  always #5 clk_i=~clk_i;
  always @(negedge clk_i) if(rst_ni) output_ready_i=(cycles%7<4);
  always @(posedge clk_i) begin : monitor
    integer m,tid,slot,base,cout,groups,rel,element,idx,b,d,parameter_index,expected_lut_base;
    logic [127:0] raw,parameter_record;
    logic [7:0] expected_byte;
    if(rst_ni) begin
      cycles=cycles+1;
      if(!busy_o&&!start_valid_i&&!flush_i&&
         (macro_cim_en_o||macro_global_rw_en_o||u_dut.wreq||u_dut.m_preq||u_dut.lreq))
        $fatal(1,"compute/model request while session idle");
      if(score_enable)begin
        if(u_dut.m_preq&&u_dut.m_prdy)parameter_reads++;
        if(u_dut.wreq&&u_dut.wrdy)weight_reads++;
        if(u_dut.lreq&&u_dut.lrdy)begin
          lut_reads++;
          if(STREAM_LUT_BYTES==0)$fatal(1,"LUT request in zero-LUT profile");
        end
        if(u_dut.execute_busy)execute_cycles++;
        if(u_dut.s_rd_valid&&u_dut.s_rd_ready)state_read_bytes+=$countones(u_dut.s_rd_lanes);
        if(u_dut.s_wr_valid&&u_dut.s_wr_ready)state_write_bytes+=$countones(u_dut.s_wr_lanes);
      end
      if(held_output&&!flush_i && (!output_valid_o||{output_data_o,output_last_o,output_window_end_o,output_startup_context_o}!==held_payload))
        $fatal(1,"held result payload changed");
      held_output=output_valid_o&&!output_ready_i&&!flush_i;
      held_payload={output_data_o,output_last_o,output_window_end_o,output_startup_context_o};
      if(score_enable&&macro_cim_en_o&&macro_compute_ready_i) begin
        macro_seen[trace_node_o]=1;session_macro_compute=session_macro_compute+1;
      end
      if(score_enable&&macro_global_rw_en_o&&macro_global_ready_i)session_macro_program=session_macro_program+1;
      if(output_valid_o&&!output_ready_i) output_stalls=output_stalls+1;
      if(done_valid_o&&status_o!=0&&score_enable) $fatal(1,"early failure status=%02x phase=%0d frame=%0d node=%0d",status_o,phase_o,trace_frame_o,trace_node_o);
      // Observe the actual LUT address handshake. Decode its base from the
      // independently loaded model bank, and coordinates from the owned packet.
      if(score_enable&&pre_lut_enabled&&u_dut.u_execute.u_postop.lut_req_valid_o&&
         u_dut.u_execute.u_postop.lut_req_ready_i)begin
        d=int'(u_dut.u_execute.u_postop.packet_q.descriptor_index);
        b=int'(u_dut.u_execute.u_postop.current_lane_q);
        if((^{trace_frame_o,u_dut.u_execute.u_postop.packet_q,u_dut.u_execute.u_postop.lut_req_addr_o})===1'bx||
           d<0||d>=69||d!=int'(trace_node_o)||trace_frame_o>=counts[2]||
           !u_dut.u_execute.u_postop.packet_q.lane_valid[b]||
           u_dut.u_execute.u_postop.packet_q.job_id!==session_id_o[15:0]||
           int'(u_dut.u_execute.u_postop.packet_q.op_tag)!=d)
          $fatal(1,"PRE_LUT identity mismatch");
        m=pre_lut_index[trace_frame_o][d];
        if(m<0)$fatal(1,"unexpected PRE_LUT column frame=%0d descriptor=%0d",trace_frame_o,d);
        raw=stream_descriptor(d);cout=(raw>>(DESC_COUT_WORD*32+DESC_COUT_SHIFT))&63;
        parameter_index=((raw>>(DESC_PARAM_BASE_WORD*32+DESC_PARAM_BASE_SHIFT))&2047)+1+cout;
        case(parameter_index%4)
          0:parameter_record=param_bank0[parameter_index/4];
          1:parameter_record=param_bank1[parameter_index/4];
          2:parameter_record=param_bank2[parameter_index/4];
          3:parameter_record=param_bank3[parameter_index/4];
        endcase
        expected_lut_base=int'(parameter_record[PARAM_LUT_META_LUT_BASE_BYTE_LSB+:PARAM_LUT_META_LUT_BASE_BYTE_WIDTH]);
        rel=int'(u_dut.u_execute.u_postop.lut_req_addr_o)-expected_lut_base;
        element=int'(u_dut.u_execute.u_postop.packet_q.h)*cout+
                int'(u_dut.u_execute.u_postop.packet_q.oc[b]);
        idx=int'(pre_lut_meta[m][63:32])+element;
        if(rel<0||rel>255||element<0||element>=int'(pre_lut_meta[m][31:0])||
           int'(u_dut.u_execute.u_postop.packet_q.oc[b])>=cout||
           idx<0||idx>=int'(pre_lut_counts[1])||pre_lut_seen[idx])
          $fatal(1,"PRE_LUT address/duplicate mismatch");
        if((8'(rel)^8'h80)!==pre_lut_data[idx])
          $fatal(1,"PRE_LUT mismatch f=%0d d=%0d el=%0d got=%02x exp=%02x",
                 trace_frame_o,d,element,(8'(rel)^8'h80),pre_lut_data[idx]);
        pre_lut_seen[idx]=1;checked_pre_lut++;
      end
      if(score_enable&&u_dut.u_execute.nfu_packet_valid&&u_dut.u_execute.nfu_packet_ready&&trace_node_o==67) begin
        for(b=0;b<4;b=b+1) if(u_dut.u_execute.nfu_packet.lane_valid[b]) begin
          idx=(int'(trace_frame_o)-STREAM_LAG)*32+int'(u_dut.u_execute.nfu_packet.oc[b]);
          if((^{trace_frame_o,u_dut.u_execute.nfu_packet.oc[b]})===1'bx ||
             trace_frame_o<STREAM_LAG||trace_frame_o>=counts[2]||u_dut.u_execute.nfu_packet.oc[b]>=32||
             idx<0||idx>=(int'(counts[2])-STREAM_LAG)*32||u_dut.u_execute.nfu_packet.lane_data[b]!==gap_sums[idx])
            $fatal(1,"GAP INT32 mismatch frame=%0d channel=%0d",trace_frame_o,u_dut.u_execute.nfu_packet.oc[b]);
          if(gap_seen[idx])$fatal(1,"duplicate GAP sum element %0d",idx);
          gap_seen[idx]=1;checked_gap=checked_gap+1;
        end
      end
      if(score_enable&&trace_write_o) begin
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
      if(score_enable&&output_valid_o&&output_ready_i) begin
        d=output_beats/2;
        if(output_last_o!==(output_beats%2==1)||output_window_end_o!==32'(STREAM_WINDOW-1+d)||output_startup_context_o!==(d<STREAM_FIRST_FULL_CONTEXT_INPUT_FRAME-STREAM_FIRST_DECISION_INPUT_FRAME))
          $fatal(1,"output metadata mismatch beat=%0d end=%0d",output_beats,output_window_end_o);
        if(d>=int'(counts[3])) $fatal(1,"extra result");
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
  task automatic load_pre_lut_fixture(input string prefix);
    integer fd,f,d,offset,size,cursor,previous_frame,previous_step;
    logic [127:0] raw;
    bit required_column;
    begin
      pre_lut_enabled=0;pre_lut_counts[0]=0;pre_lut_counts[1]=0;
      mempath=$sformatf("%s/pre_lut_counts.mem",prefix);
      fd=$fopen(mempath,"r");
      if(fd==0)begin
        if(STREAM_LAG==0||bad_pre_lut)$fatal(1,"causal/checker run requires PRE_LUT fixture");
      end else begin
        $fclose(fd);pre_lut_enabled=1;pre_lut_counts[0]='x;pre_lut_counts[1]='x;
        $readmemh(mempath,pre_lut_counts);
        if((^{pre_lut_counts[0],pre_lut_counts[1]})===1'bx||
           (STREAM_LUT_BYTES!=0&&(pre_lut_counts[0]==0||pre_lut_counts[1]==0))||
           (STREAM_LUT_BYTES==0&&(pre_lut_counts[0]!=0||pre_lut_counts[1]!=0||bad_pre_lut))||
           pre_lut_counts[0]>5000||pre_lut_counts[1]>200000)
          $fatal(1,"invalid PRE_LUT fixture counts");
        for(integer i=0;i<int'(pre_lut_counts[0]);i++)pre_lut_meta[i]='x;
        for(integer i=0;i<int'(pre_lut_counts[1]);i++)begin pre_lut_data[i]='x;pre_lut_seen[i]=0;end
        mempath=$sformatf("%s/pre_lut_meta.mem",prefix);check_file(mempath);
        if(pre_lut_counts[0]!=0)$readmemh(mempath,pre_lut_meta,0,pre_lut_counts[0]-1);
        mempath=$sformatf("%s/pre_lut_data.mem",prefix);check_file(mempath);
        if(pre_lut_counts[1]!=0)$readmemh(mempath,pre_lut_data,0,pre_lut_counts[1]-1);
        for(f=0;f<360;f++)for(d=0;d<69;d++)pre_lut_index[f][d]=-1;
        cursor=0;previous_frame=-1;previous_step=-1;
        for(integer i=0;i<int'(pre_lut_counts[0]);i++)begin
          if((^pre_lut_meta[i])===1'bx)$fatal(1,"unknown PRE_LUT metadata");
          f=int'(pre_lut_meta[i][127:96]);d=int'(pre_lut_meta[i][95:64]);
          offset=int'(pre_lut_meta[i][63:32]);size=int'(pre_lut_meta[i][31:0]);
          if(f<0||f>=int'(counts[2])||d<0||d>=69||offset!=cursor||size<=0||
             size>int'(pre_lut_counts[1])-cursor)$fatal(1,"PRE_LUT metadata bounds/contiguity");
          if(f<previous_frame||(f==previous_frame&&d<=previous_step)||pre_lut_index[f][d]>=0||
             size!=stream_output_count(d))$fatal(1,"PRE_LUT metadata order/shape");
          pre_lut_index[f][d]=i;cursor+=size;previous_frame=f;previous_step=d;
        end
        if(cursor!=int'(pre_lut_counts[1]))$fatal(1,"PRE_LUT total byte mismatch");
        for(f=0;f<int'(counts[2]);f++)for(d=0;d<69;d++)begin
          raw=stream_descriptor(d);
          required_column=(f>=stream_node_lag(d))&&
            raw[DESC_FUSE_SILU_WORD*32+DESC_FUSE_SILU_SHIFT];
          if((pre_lut_index[f][d]>=0)!=required_column)$fatal(1,"missing/unexpected PRE_LUT column");
        end
        for(integer i=0;i<int'(pre_lut_counts[1]);i++)
          if((^pre_lut_data[i])===1'bx)$fatal(1,"unknown PRE_LUT byte");
        if(bad_pre_lut)pre_lut_data[0]^=8'h01;
      end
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
    end
  endtask
  task automatic send_frame(input integer f);
    begin
      for(integer beat=0;beat<5;beat=beat+1) begin
        repeat((f+beat+seed)%3) @(negedge clk_i);
        @(negedge clk_i);input_frame_i=32'(f);input_last_i=(beat==4);input_valid_i=1;
        for(integer b=0;b<8;b=b+1) input_data_i[b*8+:8]=input_mem[f*40+beat*8+b];
        do @(posedge clk_i);while(!input_ready_o);
        @(negedge clk_i);input_valid_i=0;
      end
    end
  endtask
  task automatic consume_done(input logic[7:0] expected_status);
    begin
      wait(done_valid_o);@(negedge clk_i);
      if(status_o!==expected_status||session_id_o!==session_id_i) $fatal(1,"terminal mismatch got=%02x expected=%02x",status_o,expected_status);
      repeat(5) @(negedge clk_i);
      if(!done_valid_o) $fatal(1,"completion not held");
      done_ready_i=1;@(negedge clk_i);done_ready_i=0;
      if(busy_o) $fatal(1,"busy after completion");
    end
  endtask
  task automatic run_session(input integer session_number,input integer limit_frames);
    string prefix;
    integer n,expected_bytes,expected_decisions,expected_pre_bytes;
    begin
      prefix=$sformatf("%s/fixture/session%0d",fixture,session_number);
      for(integer i=0;i<4;i=i+1)counts[i]='x;
      mempath=$sformatf("%s/column_counts.mem",prefix);check_file(mempath);$readmemh(mempath,counts);
      if((^{counts[0],counts[1],counts[2],counts[3]})===1'bx||counts[0]==0||counts[0]>25000||
        counts[1]==0||counts[1]>2000000||counts[2]==0||counts[2]>360||counts[3]>360||
        counts[3]!=((counts[2]>STREAM_FIRST_DECISION_INPUT_FRAME)?counts[2]-STREAM_FIRST_DECISION_INPUT_FRAME:0))$fatal(1,"invalid fixture counts");
      n=(limit_frames==0)?int'(counts[2]):limit_frames;
      if(n<=0||n>int'(counts[2]))$fatal(1,"invalid session frame limit");
      for(integer i=0;i<int'(counts[0]);i=i+1)column_meta[i]='x;
      for(integer i=0;i<int'(counts[1]);i=i+1)column_data[i]='x;
      for(integer i=0;i<int'(counts[2])*40;i=i+1)input_mem[i]='x;
      for(integer i=0;i<int'(counts[3])*12;i=i+1)logit_mem[i]='x;
      for(integer i=0;i<(int'(counts[2])-STREAM_LAG)*32;i=i+1)gap_sums[i]='x;
      mempath=$sformatf("%s/column_meta.mem",prefix);check_file(mempath);$readmemh(mempath,column_meta,0,counts[0]-1);
      mempath=$sformatf("%s/column_data.mem",prefix);check_file(mempath);$readmemh(mempath,column_data,0,counts[1]-1);
      if(counts[2]>STREAM_LAG)begin
        mempath=$sformatf("%s/gap_sums.mem",prefix);check_file(mempath);$readmemh(mempath,gap_sums,0,(counts[2]-STREAM_LAG)*32-1);
      end
      mempath=$sformatf("%s_input.mem",prefix);check_file(mempath);$readmemh(mempath,input_mem,0,counts[2]*40-1);
      if(counts[3]>0)begin
        mempath=$sformatf("%s_logits.mem",prefix);check_file(mempath);$readmemh(mempath,logit_mem,0,counts[3]*12-1);
      end
      validate_fixture();
      load_pre_lut_fixture(prefix);
      if(bad_expect)column_data[0]=column_data[0]^8'h01;
      expected_bytes=0;expected_decisions=(n>STREAM_FIRST_DECISION_INPUT_FRAME)?n-STREAM_FIRST_DECISION_INPUT_FRAME:0;
      for(integer i=0;i<int'(counts[0]);i=i+1)
        if(column_meta[i][127:96]<n)expected_bytes=expected_bytes+int'(column_meta[i][31:0]);
      expected_pre_bytes=0;
      for(integer i=0;i<int'(pre_lut_counts[0]);i++)
        if(pre_lut_meta[i][127:96]<n)expected_pre_bytes+=int'(pre_lut_meta[i][31:0]);
      for(integer i=0;i<int'(counts[1]);i=i+1) seen[i]=0;
      for(integer i=0;i<$size(gap_seen);i=i+1)gap_seen[i]=0;
      checked_bytes=0;checked_gap=0;checked_pre_lut=0;output_beats=0;session_macro_compute=0;session_macro_program=0;
      parameter_reads=0;weight_reads=0;lut_reads=0;state_read_bytes=0;state_write_bytes=0;execute_cycles=0;
      for(integer d=0;d<69;d=d+1)macro_seen[d]=0;
      score_enable=1;start_session();
      for(integer f=0;f<n;f=f+1) begin
        send_frame(f);
        wait(frames_committed_o==f+1);
        if(f%50==49)$display("stream progress session=%0d frame=%0d cycles=%0d",session_number,f+1,cycles);
      end
      @(negedge clk_i);stop_i=1;@(negedge clk_i);stop_i=0;consume_done(0);
      if(checked_bytes!=expected_bytes||output_beats!=2*expected_decisions)
        $fatal(1,"missing prefix comparisons bytes=%0d/%0d output=%0d/%0d",checked_bytes,expected_bytes,output_beats,expected_decisions*2);
      if(limit_frames==0) begin
        for(integer d=0;d<69;d=d+1) begin
          if((((stream_descriptor(d)>>(DESC_ENGINE_WORD*32+DESC_ENGINE_SHIFT))&3)==ABI2_ENGINE_CIM)&&!macro_seen[d])$fatal(1,"dense descriptor skipped macro %0d",d);
        end
      end
      if(frames_committed_o!=n||decisions_o!=((n>STREAM_FIRST_DECISION_INPUT_FRAME)?n-STREAM_FIRST_DECISION_INPUT_FRAME:0))$fatal(1,"commit counts");
      if(checked_gap!=((n>STREAM_LAG)?(n-STREAM_LAG)*32:0))$fatal(1,"missing GAP comparisons");
      if(checked_pre_lut!=expected_pre_bytes)$fatal(1,"missing PRE_LUT comparisons got=%0d exp=%0d",checked_pre_lut,expected_pre_bytes);
      $display("STREAM_SESSION session=%0d frames=%0d decisions=%0d checked=%0d max_frame_cycles=%0d macro_program=%0d macro_compute=%0d",session_number,n,decisions_o,checked_bytes,max_frame_cycles_o,session_macro_program,session_macro_compute);
      $display("STREAM_ACTIVITY session=%0d frames=%0d parameter_reads=%0d weight_line_reads=%0d lut_reads=%0d state_read_bytes=%0d state_write_bytes=%0d execute_cycles=%0d",session_number,n,parameter_reads,weight_reads,lut_reads,state_read_bytes,state_write_bytes,execute_cycles);
      total_checked=total_checked+checked_bytes;total_gap=total_gap+checked_gap;total_decisions=total_decisions+output_beats/2;
      total_pre_lut+=checked_pre_lut;total_expected_decisions+=expected_decisions;score_enable=0;
    end
  endtask
  initial begin
    clk_i=0;rst_ni=0;flush_i=0;start_valid_i=0;session_id_i=32'h12345678;model_ready_i=0;model_image_sha256_i=STREAM_IMAGE_SHA256;
    stop_i=0;abort_i=0;done_ready_i=0;input_valid_i=0;input_data_i=0;input_last_i=0;input_frame_i=0;output_ready_i=1;
    weight_load_valid_i=0;weight_load_bank_i=0;weight_load_row_i=0;weight_load_data_i=0;weight_load_strb_i=15;
    parameter_load_valid_i=0;parameter_load_bank_i=0;parameter_load_row_i=0;parameter_load_data_i=0;
    lut_load_valid_i=0;lut_load_addr_i=0;lut_load_data_i=0;score_enable=0;checked_bytes=0;output_beats=0;
    total_checked=0;total_gap=0;checked_gap=0;total_decisions=0;cycles=0;output_stalls=0;mode=0;seed=1;
    held_output=0;held_payload=0;bad_expect=0;bad_pre_lut=0;pre_lut_enabled=0;checked_pre_lut=0;total_pre_lut=0;total_expected_decisions=0;
    session_macro_compute=0;session_macro_program=0;
    if(!$value$plusargs("FIXTURE=%s",fixture))$fatal(1,"FIXTURE required");
    if($value$plusargs("MODE=%d",mode))begin end
    if($value$plusargs("SEED=%d",seed))begin end
    if($value$plusargs("BAD_EXPECT=%d",bad_expect))begin end
    if($value$plusargs("BAD_PRE_LUT=%d",bad_pre_lut))begin end
    if(mode<0||mode>1)$fatal(1,"unsupported NPU mode");
    repeat(5)@(negedge clk_i);rst_ni=1;load_model();
    run_session(0,(mode==1)?8:0);
    run_session(1,(mode==1)?8:0);
    model_image_sha256_i=0;start_session();consume_done(1);model_image_sha256_i=STREAM_IMAGE_SHA256;
    start_session();wait(input_ready_o);@(negedge clk_i);input_valid_i=1;input_frame_i=99;input_last_i=0;
    @(negedge clk_i);input_valid_i=0;consume_done(4);
    start_session();wait(input_ready_o);@(negedge clk_i);abort_i=1;@(negedge clk_i);abort_i=0;consume_done(2);
    run_session(1,8);
    if(total_checked==0||total_decisions!=total_expected_decisions||
       (mode==0&&(total_decisions==0||output_stalls==0))||(STREAM_LUT_BYTES!=0&&STREAM_LAG==0&&total_pre_lut==0)||
       (STREAM_LUT_BYTES==0&&total_pre_lut!=0))$fatal(1,"coverage gate");
`ifdef USE_SDCIM_CORE
    $display("SDCIM_TELEMETRY arch_par=%0d sparse_opt=%0d latch_scm=%0d k_prune=%0d compute_calls=%0d booth_cycles=%0d skipped_groups=%0d zero_fastpaths=%0d program_writes=%0d",
      `SDCIM_ARCH_BASELINE_PAR, `SDCIM_SPARSE_OPT_EN, `SDCIM_USE_LATCH_SCM, `SDCIM_K_PRUNE_PROG,
      u_macro_model.stat_compute_calls_q, u_macro_model.stat_booth_cycles_q,
      u_macro_model.stat_skipped_groups_q, u_macro_model.stat_zero_fastpaths_q,
      u_macro_model.stat_program_writes_q);
`endif
    $display("kws_npu_stream_tb PASS mode=%0d checked=%0d pre_lut_values=%0d gap_int32=%0d decisions=%0d output_stalls=%0d cycles=%0d",mode,total_checked,total_pre_lut,total_gap,total_decisions,output_stalls,cycles);$finish;
  end
  initial begin #2000000000;$fatal(1,"watchdog phase=%0d frame=%0d node=%0d",phase_o,trace_frame_o,trace_node_o);end
endmodule
