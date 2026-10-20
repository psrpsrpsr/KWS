`timescale 1ns/1ps
module kws_fe_local_top_tb;
  logic clk=0;always #5 clk=~clk;
  logic rst_n=0,flush=0,abort_job=0,cv=0,cr,ce,pv=0,pr,pe,pc,cmd=0,ready,busy,done,dr=0,feature_valid;
  logic [2:0] ci;logic [127:0] cd,program_mem[0:4];logic [13:0] paddr;logic [15:0] pdata,epoch=16'hfffe,out_epoch,job_epoch;
  logic [3:0] nd=5;logic [7:0] nf=101;logic [31:0] mult=1233805362;logic [5:0] shift=47;logic [1:0] status;logic [8:0] retired;
  logic q,qr,w,rv,rr;logic [2:0] bank;logic [11:0] addr;logic [63:0] data;logic [47:0] tag;
  logic host_mode=0,hq=0,hr=0;logic [11:0] ha;logic rq,rready,ww;logic [2:0] mb;logic [11:0] ma;logic [63:0] md,rd;
  logic [47:0] mt,rt;logic err;logic [4:0] mready,mvalid,merror;logic [63:0] mdata[0:4];logic [47:0] mtag[0:4];logic [7:0] byte_data;
  logic [15:0] pcm[0:191999];logic [63:0] power_ref[0:311483],mel_ref[0:48479];logic [7:0] features[0:48479];logic [31:0] counts[0:2],rng;
  integer seed=1,ticks=0,wave=0,launched=0,requests=0,responses=0,op_requests=0,op_responses=0;
  integer jobs=0,bytes_checked=0,aborts=0,flushes=0,resets=0,errors=0,stall_hits=0,last_holds=0,hold_q=0;
  integer mul_requests=0,mul_responses=0,op_mul_requests=0,op_mul_responses=0,mul_jobs=0;
  bit stalls=0,stop_req=0,stop_rsp=0,inject_error=0,inject_tag=0,hold_last=0,held=0;
  logic [127:0] saved;logic [2:0] prior_owner;
  wire permit_req=!stop_req&&(!stalls||rng[0]||rng[3]||ticks%8==0);
  wire permit_rsp=!stop_rsp&&hold_q==0&&(!stalls||rng[2]||rng[5]||ticks%8==0);
  kws_fe_local_top dut(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.abort_i(abort_job),
    .stream_begin_valid_i(1'b0),.stream_begin_ready_o(),.stream_begin_epoch_i(16'b0),.stream_discard_i(1'b0),
    .pcm_raw_free_o(),.stream_primed_o(),.stream_service_fault_o(),
    .cfg_valid_i(cv),.cfg_ready_o(cr),.cfg_index_i(ci),.cfg_data_i(cd),.cfg_error_o(ce),
    .pcm_valid_i(pv),.pcm_ready_o(pr),.pcm_addr_i(paddr),.pcm_data_i(pdata),.pcm_error_o(pe),.pcm_complete_o(pc),
    .cmd_valid_i(cmd),.cmd_ready_o(ready),.epoch_i(epoch),.descriptor_count_i(nd),.frame_count_i(nf),.multiplier_i(mult),.shift_i(shift),
    .busy_o(busy),.done_valid_o(done),.done_ready_i(dr),.status_o(status),.epoch_o(out_epoch),.retired_o(retired),.feature_valid_o(feature_valid),
    .mem_req_valid_o(q),.mem_req_ready_i(qr),.mem_write_o(w),.mem_bank_o(bank),.mem_addr_o(addr),.mem_wdata_o(data),.mem_tag_o(tag),
    .mem_rsp_valid_i(rv),.mem_rsp_ready_o(rr),.mem_rdata_i(rd),.mem_tag_i(rt^(inject_tag?48'h010000000000:48'b0)),.mem_error_i(err||inject_error));
  assign rq=host_mode? hq:q;assign ww=!host_mode&&w;assign mb=host_mode?3'd4:bank;assign ma=host_mode?ha:addr;assign md=data;assign mt=host_mode?48'h1234:tag;
  assign rready=permit_req&&mready[mb];assign qr=!host_mode&&rready;
  assign rv=!host_mode&&permit_rsp&&(|mvalid);
  assign rd=mvalid[4]?mdata[4]:mvalid[3]?mdata[3]:mvalid[2]?mdata[2]:mvalid[1]?mdata[1]:mdata[0];
  assign rt=mvalid[4]?mtag[4]:mvalid[3]?mtag[3]:mvalid[2]?mtag[2]:mvalid[1]?mtag[1]:mtag[0];
  assign err=mvalid[4]?merror[4]:mvalid[3]?merror[3]:mvalid[2]?merror[2]:mvalid[1]?merror[1]:merror[0];
  for(genvar g=0;g<4;g++) begin: banks
    kws_fe_sram_sp #(.ADDR_W(12),.DEPTH(g==2?257:g==3?40:512),.TAG_W(48)) mem(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),
      .req_valid_i(rq&&permit_req&&mb==g),.req_ready_o(mready[g]),.write_i(ww),.addr_i(ma),.wdata_i(md),.tag_i(mt),
      .rsp_valid_o(mvalid[g]),.rsp_ready_i(permit_rsp&&(host_mode?hr:rr)),.rdata_o(mdata[g]),.error_o(merror[g]),.tag_o(mtag[g]));
  end
  kws_fe_sram_sp #(.DATA_W(8),.ADDR_W(12),.DEPTH(4040),.TAG_W(48)) feature_mem(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),
    .req_valid_i(rq&&permit_req&&mb==4),.req_ready_o(mready[4]),.write_i(ww),.addr_i(ma),.wdata_i(md[7:0]),.tag_i(mt),
    .rsp_valid_o(mvalid[4]),.rsp_ready_i(permit_rsp&&(host_mode?hr:rr)),.rdata_o(byte_data),.error_o(merror[4]),.tag_o(mtag[4]));
  assign mdata[4]={56'b0,byte_data};
  always @(negedge clk) begin ticks++;rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};end
  always @(posedge clk) begin: score
    integer need,mul_need;
    if(!rst_n||flush) begin held=0;hold_q<=0;end
    else begin
      if(hold_q>0) begin hold_q<=hold_q-1;if(done||feature_valid) $fatal(1,"job completed before last write ack");end
      if((mvalid&(mvalid-5'd1))!=0) $fatal(1,"multiple SRAM responses");
      if(busy&&(cr||pr||ready)) $fatal(1,"job failed to lock configuration/PCM/start");
      if(!host_mode) begin
        if(held&&(!q||{w,bank,addr,data,tag}!==saved)) $fatal(1,"top stalled memory request changed");
        held=q&&!qr;saved={w,bank,addr,data,tag};if(held) stall_hits++;
        if(dut.ov&&dut.oready) begin
          if(requests!=responses||launched!=retired||dut.frame!==7'(launched/5)||dut.opcode!==3'(launched%5+1)||out_epoch!==job_epoch)
            $fatal(1,"job operator ordering/ownership mismatch");
          if(mul_requests!=mul_responses||dut.mul_pending!=0||!dut.mul_idle||dut.mul_error)
            $fatal(1,"shared multiplier not drained before operator issue");
          launched++;op_requests=0;op_responses=0;op_mul_requests=0;op_mul_responses=0;prior_owner=dut.opcode;
        end
        if((dut.mul_qv&dut.mul_qr)!=0) begin
          if(((dut.mul_qv&dut.mul_qr)&((dut.mul_qv&dut.mul_qr)-4'd1))!=0)
            $fatal(1,"multiple shared multiplier clients accepted");
          mul_requests++;op_mul_requests++;
        end
        if((dut.mul_rv&dut.mul_rr)!=0) begin
          if(((dut.mul_rv&dut.mul_rr)&((dut.mul_rv&dut.mul_rr)-4'd1))!=0)
            $fatal(1,"multiple shared multiplier clients responded");
          mul_responses++;op_mul_responses++;
          if(mul_responses>mul_requests) $fatal(1,"shared multiplier orphan response");
        end
        if(dut.mul_error) $fatal(1,"shared multiplier integration protocol error");
        if(q&&qr) begin
          if(requests!=responses||dut.opcode!==prior_owner||tag[47:40]!=={5'b0,dut.opcode}) $fatal(1,"top pending/owner/tag mismatch");
          if(w&&bank==2&&data!==power_ref[(wave*101+dut.frame)*257+addr]) $fatal(1,"JOB power oracle mismatch");
          if(w&&bank==3&&data!==mel_ref[wave*4040+dut.frame*40+addr]) $fatal(1,"JOB Mel oracle mismatch");
          if(w&&bank==4) begin
            if(addr/40!=dut.frame||data!=={56'b0,features[wave*4040+addr]}) $fatal(1,"JOB feature oracle mismatch");
            if(addr==4039&&hold_last) begin hold_q<=32;last_holds++;end
          end
          requests++;op_requests++;
        end
        if(rv&&rr) begin responses++;op_responses++;if(responses>requests) $fatal(1,"top orphan response");end
        if(dut.od&&dut.odready&&dut.rs==0) begin
          case(dut.opcode) 1:need=512;2:need=9216;3:need=514;4:need=533;default:need=80;endcase
          if(op_requests!=need||op_responses!=need||requests!=responses||(|mvalid)||dut.sample_pending_q) $fatal(1,"job operator retired before drain");
          case(dut.opcode) 1:mul_need=480;2:mul_need=9216;3:mul_need=514;4:mul_need=986;default:mul_need=40;endcase
          if(op_mul_requests!=mul_need||op_mul_responses!=mul_need)
            $fatal(1,"job shared multiplier operation count mismatch op=%0d req=%0d rsp=%0d expected=%0d",dut.opcode,op_mul_requests,op_mul_responses,mul_need);
        end
        if(dut.od&&dut.odready&&(mul_requests!=mul_responses||dut.mul_pending!=0||!dut.mul_idle))
          $fatal(1,"operator retired before shared multiplier drain");
      end else held=0;
    end
  end
  task automatic configure;
    begin
      for(integer i=0;i<5;i++) begin
        @(negedge clk);cv=1;ci=3'(i);cd=program_mem[i];
        @(posedge clk);if(!cr) $fatal(1,"config not ready");
        @(negedge clk);cv=0;if(ce) $fatal(1,"canonical config rejected");
      end
    end
  endtask
  task automatic load_pcm(input integer which);
    begin
      @(negedge clk);wave=which;
      for(integer k=0;k<16000;k++) begin
        @(negedge clk);pv=1;paddr=14'(k);pdata=pcm[which*16000+k];
        @(posedge clk);if(!pr) $fatal(1,"PCM load not ready");
        @(negedge clk);pv=0;
        if(pe||feature_valid||pc!==(k==15999)) $fatal(1,"PCM load/error/completeness/publication mismatch");
      end
      pv=0;if(!pc) $fatal(1,"PCM completeness missing");
    end
  endtask
  task automatic start_job;
    begin
      @(negedge clk);host_mode=0;requests=0;responses=0;launched=0;mul_requests=0;mul_responses=0;epoch++;job_epoch=epoch;
      nd=5;nf=101;mult=1233805362;shift=47;cmd=1;
      @(posedge clk);if(!ready) $fatal(1,"job start not ready");
      @(negedge clk);cmd=0;
      // In-flight configuration inputs are not the job snapshot.
      epoch=~job_epoch;nd=0;nf=0;mult=0;shift=0;
      if(feature_valid) $fatal(1,"new job retained old publication");
    end
  endtask
  task automatic finish_job(input integer code,input bit read_features);
    integer guard;logic [27:0] snapshot;
    begin
      guard=0;while(!done) begin @(negedge clk);guard++;if(guard>10000000) $fatal(1,"job watchdog");end
      if(status!==2'(code)||out_epoch!==job_epoch||(|mvalid)||requests!=responses||feature_valid!==(code==0)) $fatal(1,"job completion mismatch status=%0d expected=%0d",status,code);
      if(mul_requests!=mul_responses||dut.mul_pending!=0||!dut.mul_idle||dut.mul_error) $fatal(1,"job completed before shared multiplier drain");
      if(code==0) begin
        if(retired!=505||launched!=505||requests!=1096355) $fatal(1,"job total conservation");
        if(mul_requests!=1134836||mul_responses!=1134836) $fatal(1,"job shared multiplier total conservation");
        jobs++;mul_jobs++;
        $display("FE_JOB_MUL job=%0d requests=%0d responses=%0d pending=0",mul_jobs,mul_requests,mul_responses);
      end
      snapshot={status,out_epoch,retired,feature_valid};cmd=1;abort_job=1;
      repeat(4) begin @(negedge clk);if(!done||{status,out_epoch,retired,feature_valid}!==snapshot||q) $fatal(1,"held job DONE changed");end
      cmd=0;abort_job=0;dr=1;@(negedge clk);dr=0;
      if(busy||done||feature_valid!==(code==0)) $fatal(1,"job idle/publication mismatch");
      if(read_features) begin
        host_mode=1;
        for(integer k=0;k<4040;k++) begin
          @(negedge clk);hq=1;ha=12'(k);hr=0;
          do @(posedge clk);while(!rready);
          @(negedge clk);hq=0;hr=1;
          do @(posedge clk);while(!(permit_rsp&&(|mvalid)));
          if(!feature_valid||err||rt!==48'h1234||rd!=={56'b0,features[wave*4040+k]}) $fatal(1,"JOB full feature readback mismatch");bytes_checked++;
          @(negedge clk);hr=0;
        end
        host_mode=0;
      end
    end
  endtask
  task automatic reach_request(input integer op);
    integer guard;
    begin guard=0;while(!(dut.opcode==op&&q)) begin @(negedge clk);guard++;if(guard>110000) $fatal(1,"target operator request missing");end end
  endtask
  initial begin
    if($value$plusargs("SEED=%d",seed)) begin end
    rng=seed;$readmemh("job_counts.mem",counts);if(counts[0]!==12||counts[1]!==101||counts[2]!==4040) $fatal(1,"invalid JOB counts");
    $readmemh("program.mem",program_mem);$readmemh("pcm.mem",pcm);$readmemh("job_power.mem",power_ref);$readmemh("job_mel.mem",mel_ref);$readmemh("job_features.mem",features);
    repeat(3) @(negedge clk);rst_n=1;configure();
    start_job();finish_job(3,0);errors++;if(requests!=0) $fatal(1,"incomplete PCM issued memory traffic");
    @(negedge clk);pv=1;paddr=1;pdata=0;@(negedge clk);pv=0;if(!pe||pc) $fatal(1,"out-of-order PCM accepted");
    for(integer j=0;j<3;j++) begin
      load_pcm(j==0?0:j==1?6:8);stalls=j!=0;hold_last=1;
      start_job();finish_job(0,1);$display("JOB_PROGRESS successful=%0d wave=%0d",jobs,wave);
    end
    load_pcm(9);
    for(integer op=1;op<=5;op++) begin
      start_job();reach_request(op);stop_req=1;abort_job=1;repeat(5) @(negedge clk);abort_job=0;stop_req=0;
      finish_job(1,0);aborts++;
    end
    for(integer op=1;op<=5;op++) for(integer kind=0;kind<2;kind++) begin
      start_job();reach_request(op);inject_error=kind==0;inject_tag=kind==1;abort_job=1;
      finish_job(2,0);inject_error=0;inject_tag=0;errors++;
    end
    start_job();finish_job(0,1);$display("JOB_PROGRESS successful=%0d recovery after abort/errors",jobs);
    start_job();reach_request(2);flush=1;@(negedge clk);flush=0;
    repeat(5) begin @(negedge clk);if(done||busy||q||feature_valid||(|mvalid)) $fatal(1,"top stale after flush");end
    if(!pc) $fatal(1,"flush lost completed PCM");flushes++;
    start_job();reach_request(4);rst_n=0;@(negedge clk);rst_n=1;
    if(pc||feature_valid) $fatal(1,"reset retained publication");resets++;
    start_job();finish_job(3,0);errors++;configure();load_pcm(6);
    start_job();finish_job(0,1);
    if(jobs!=5||mul_jobs!=5||bytes_checked!=20200||aborts!=5||errors!=12||stall_hits==0||last_holds!=5) $fatal(1,"JOB coverage incomplete");
    $display("FE_JOB_PASS jobs=%0d frames=505 bytes=%0d abort=%0d flush=%0d reset=%0d errors=%0d last_ack_holds=%0d stalls=%0d pending=0",
      jobs,bytes_checked,aborts,flushes,resets,errors,last_holds,stall_hits);$finish;
  end
  initial begin #650000000;$fatal(1,"global job watchdog");end
endmodule
