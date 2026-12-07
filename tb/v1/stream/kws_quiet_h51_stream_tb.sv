`timescale 1ns/1ps
`ifndef USE_SDCIM_CORE
`include "tb/v1/models/abi2_cim_macro_model.sv"
`endif
module kws_quiet_h51_stream_tb;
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

  logic [7:0] lut_mem[3072];
  logic [7:0] input_mem[16680], activity_mem[417], startup_mem[307], logit_mem[3684];
  logic [31:0] window_mem[307], gap_mem[9824], counts[5];
  logic quiet_override_i, quiet_sleeping_o;
  logic [1:0] quiet_activity_i;
  logic [31:0] quiet_skipped_frames_o, quiet_restores_o, quiet_restore_max_cycles_o;
  integer cycles, received, output_beat, restore_writes, stalled;
  logic held;
  logic [97:0] held_result;
  string fixture, mempath;
  task automatic check_file(input string file);
    integer fd;
    begin
      fd=$fopen(file,"r");
      if(fd==0)$fatal(1,"missing fixture %s",file);
      $fclose(fd);
    end
  endtask
`ifdef USE_SDCIM_CORE
  kws_npu_stream_top #(.QUIET_ENABLE(1'b1), .K_PRUNE_PROG(1'b1)) u_dut(.*);
  abi2_sdcim_core #(
    .ARCH_BASELINE_PAR(1'b0),
    .SPARSE_OPT_EN(1'b1),
    .USE_LATCH_SCM(1'b0)
  ) u_macro_model (
`else
  kws_npu_stream_top #(.QUIET_ENABLE(1'b1)) u_dut(.*);
  abi2_cim_macro_model u_macro_model (
`endif
    .clk_i(clk_i),.rst_ni(rst_ni),.cim_en_i(macro_cim_en_o),
    .cim_row_addr_i(macro_cim_row_addr_o),.xin_i(macro_xin_o),
    .wsignd_cfg_i(macro_wsignd_cfg_o),.reuse_count_cfg_i(macro_reuse_count_cfg_o),
    .compute_ready_o(macro_compute_ready_i),.acc_out_o(macro_acc_out_i),.acc_valid_o(macro_acc_valid_i),
    .global_rw_en_i(macro_global_rw_en_o),.global_rw_mode_i(macro_global_rw_mode_o),
    .global_row_addr_i(macro_global_row_addr_o),.global_wdata_i(macro_global_wdata_o),
    .global_bwen_i(macro_global_bwen_o),.global_ready_o(macro_global_ready_i),
    .global_done_o(macro_global_done_i),.err_valid_o(macro_err_valid_i),.err_code_o(macro_err_code_i));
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

  always #5 clk_i=~clk_i;
  always @(negedge clk_i) if(rst_ni) output_ready_i=(cycles%19<10);
  always @(posedge clk_i) if(rst_ni) begin
    cycles=cycles+1;
    if (held && (!output_valid_o || {output_data_o,output_last_o,output_window_end_o,output_startup_context_o}!==held_result))
      $fatal(1,"result changed under backpressure");
    held=output_valid_o&&!output_ready_i;
    held_result={output_data_o,output_last_o,output_window_end_o,output_startup_context_o};
    if (held) stalled=stalled+1;
    if (u_dut.restore_owner && u_dut.s_wr_valid && u_dut.s_wr_ready) begin
      if (u_dut.cmd_valid || u_dut.execute_busy || macro_cim_en_o || output_valid_o)
        $fatal(1,"operator/result overlapped template write");
      if (u_dut.restore_addr!==13'(restore_writes%2419) || u_dut.s_wr_lanes!==4'hf)
        $fatal(1,"template write address/lane ordering");
      restore_writes=restore_writes+1;
    end
    if (output_valid_o&&output_ready_i) begin
      if (received>=counts[2] || output_window_end_o!==window_mem[received] ||
          output_startup_context_o!==startup_mem[received][0] || output_last_o!==(output_beat==1))
        $fatal(1,"result meta index=%0d source=%0d expected=%0d startup=%0b",received,output_window_end_o,window_mem[received],output_startup_context_o);
      for(int lane=0;lane<(output_beat==0?8:4);lane++)
        if(output_data_o[8*lane+:8]!==logit_mem[12*received+8*output_beat+lane])
          $fatal(1,"logit index=%0d lane=%0d beat=%0d",received,lane,output_beat);
      if(output_beat==1) begin
        if(output_data_o[63:32]!==32'b0) $fatal(1,"result padding");
        for(int ch=0;ch<32;ch++)
          if(u_dut.u_execute.u_nfu.gap_sum_q[ch]!==gap_mem[32*received+ch])
            $fatal(1,"GAP index=%0d channel=%0d",received,ch);
        received=received+1;
        output_beat=0;
      end else output_beat=1;
    end
  end
  initial begin
    clk_i=0;rst_ni=0;flush_i=0;cycles=0;received=0;output_beat=0;restore_writes=0;stalled=0;held=0;
    start_valid_i=0;session_id_i=32'h4671;model_ready_i=0;model_image_sha256_i=STREAM_IMAGE_SHA256;
    stop_i=0;abort_i=0;done_ready_i=0;input_valid_i=0;input_data_i=0;input_last_i=0;input_frame_i=0;
    output_ready_i=0;quiet_override_i=1;quiet_activity_i=0;
    weight_load_valid_i=0;weight_load_bank_i=0;weight_load_row_i=0;weight_load_data_i=0;weight_load_strb_i=4'hf;
    parameter_load_valid_i=0;parameter_load_bank_i=0;parameter_load_row_i=0;parameter_load_data_i=0;
    lut_load_valid_i=0;lut_load_addr_i=0;lut_load_data_i=0;
    if(!$value$plusargs("FIXTURE=%s",fixture))$fatal(1,"FIXTURE required");
    mempath={fixture,"/quiet_input.mem"};check_file(mempath);$readmemh(mempath,input_mem);
    mempath={fixture,"/quiet_activity.mem"};check_file(mempath);$readmemh(mempath,activity_mem);
    mempath={fixture,"/quiet_windows.mem"};check_file(mempath);$readmemh(mempath,window_mem);
    mempath={fixture,"/quiet_startup.mem"};check_file(mempath);$readmemh(mempath,startup_mem);
    mempath={fixture,"/quiet_logits.mem"};check_file(mempath);$readmemh(mempath,logit_mem);
    mempath={fixture,"/quiet_gap.mem"};check_file(mempath);$readmemh(mempath,gap_mem);
    mempath={fixture,"/quiet_counts.mem"};check_file(mempath);$readmemh(mempath,counts);
    if((^{counts[0],counts[1],counts[2],counts[3],counts[4]})===1'bx||counts[0]>417||counts[2]>307)
      $fatal(1,"fixture count range");
    repeat(5)@(negedge clk_i);rst_ni=1;load_model();
    @(negedge clk_i);start_valid_i=1;
    do @(posedge clk_i);while(!start_ready_o);
    @(negedge clk_i);start_valid_i=0;
    for(int frame=0;frame<counts[0];frame++) begin
      for(int beat=0;beat<5;beat++) begin
        @(negedge clk_i);
        input_valid_i=1;input_frame_i=32'(frame);input_last_i=(beat==4);
        quiet_activity_i=activity_mem[frame][1:0];
        for(int lane=0;lane<8;lane++)input_data_i[8*lane+:8]=input_mem[40*frame+8*beat+lane];
        do begin
          @(posedge clk_i);
          if(done_valid_o)$fatal(1,"early terminal status=%h source=%0d",status_o,frame);
        end while(!input_ready_o);
      end
    end
    @(negedge clk_i);input_valid_i=0;input_last_i=0;stop_i=1;
    do @(posedge clk_i);while(!done_valid_o);
    if(status_o!==0 || frames_committed_o!==counts[1] || decisions_o!==counts[2] || received!=counts[2] ||
       quiet_skipped_frames_o!==counts[3] || quiet_restores_o!==counts[4] || restore_writes!=2419*counts[4] ||
       quiet_restore_max_cycles_o==0 || stalled==0)
      $fatal(1,"terminal status=%h frames=%0d decisions=%0d received=%0d skipped=%0d restores=%0d writes=%0d",
        status_o,frames_committed_o,decisions_o,received,quiet_skipped_frames_o,quiet_restores_o,restore_writes);
    $display("kws_quiet_h51_stream_tb PASS frames=%0d decisions=%0d skipped=%0d restores=%0d restore_cycles=%0d stall_edges=%0d macro_program=%0d macro_compute=%0d",
      frames_committed_o,decisions_o,quiet_skipped_frames_o,quiet_restores_o,quiet_restore_max_cycles_o,stalled,macro_program_count_o,macro_compute_count_o);
    $finish;
  end
  initial begin
    repeat(45000000)@(posedge clk_i);
    $fatal(1,"timeout source=%0d, actual=%0d, phase=%0d, results=%0d",input_frame_i,frames_committed_o,phase_o,received);
  end
endmodule
