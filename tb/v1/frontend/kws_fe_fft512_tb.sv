`timescale 1ns/1ps
module kws_fe_fft512_tb;
  logic clk=0;always #5 clk=~clk;
  logic rst_n=0,flush=0,abort_job=0,cmd=0,cmd_ready,busy,done,done_ready=0;
  logic [15:0] epoch=1,done_epoch;logic [6:0] frame=0,done_frame;
  logic bank=0,result_bank;logic [1:0] status;
  logic fq,fr,fw,fb,fv,fa,fe;logic [8:0] faddr;logic [63:0] fwd,frd;logic [39:0] ft,frt;
  logic wcmd=0,wready,wbusy,wdone,wdone_ready=0;logic [1:0] wstatus;logic [15:0] wepoch;logic [6:0] wframe;
  logic sq,sr,sv,sa,se;logic [13:0] pcm_addr;logic [8:0] coeff_addr;
  logic [15:0] pcm_data,coeff_data;logic [31:0] st,srt;
  logic wq,wr,wv,wa;logic [8:0] waddr;logic [63:0] wdata;logic [31:0] wt;
  logic load=0,load_ready,load_error;logic [13:0] load_addr;logic [15:0] load_data;
  integer owner=0; // 0 bench access, 1 FRAME_WIN, 2 FFT
  logic hq=0,hw=0,hbank=0,ha=0;logic [8:0] haddr;logic [63:0] hdata;
  logic q,qready,write_mem,select_bank,rv,rr,error_mem;
  logic [8:0] addr;logic [63:0] data,rdata;logic [39:0] tag,rtag;
  logic [1:0] bank_ready,bank_valid,bank_error;logic [63:0] bank_data[0:1];logic [39:0] bank_tag[0:1];
  logic [31:0] rng,counts[0:1],cases[0:255];logic [15:0] pcm[0:191999];
  logic [63:0] inputs[0:131071],expected[0:1179647];
  bit random_stalls=0,stop_req=0,stop_rsp=0,inject_error=0,inject_tag=0;
  bit read_poison_guard=0,read_poison_recovery_pending=0;
  bit [3:0] read_poison_hits=0;
  integer read_poison_responses=0,read_poison_done=0,read_poison_recoveries=0;
  wire read_poison=owner==2&&abort_job&&(inject_error||inject_tag)&&
                   (dut.state_q==3||dut.state_q==5);
  integer seed=1,ticks=0,current_case=0,current_wave=-1;
  wire allow_req=!stop_req && (!random_stalls || rng[0] || rng[3] || ticks%8==0);
  wire allow_rsp=!stop_rsp && (!random_stalls || rng[2] || rng[5] || ticks%8==0);
  integer requests=0,responses=0,writes=0,window_writes=0,frames_ok=0,readbacks=0;
  integer aborts=0,flushes=0,resets=0,errors=0,req_stalls=0,rsp_stalls=0;
  integer next_cancel_checks=0,next_cancel_recoveries=0,next_cancel_requests=0,next_cancel_writes=0;
  integer next_cancel_stage=0;
  bit next_cancel_guard=0;
  logic next_cancel_result_bank,next_cancel_source_bank;
  integer min_cycles=2147483647,max_cycles=0,latency_start;
  bit held=0;logic [114:0] saved_req;
kws_fe_fft512 dut(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.abort_i(abort_job),
    .cmd_valid_i(cmd),.cmd_ready_o(cmd_ready),.epoch_i(epoch),.frame_i(frame),.input_bank_i(bank),
    .busy_o(busy),.done_valid_o(done),.done_ready_i(done_ready),.status_o(status),
    .epoch_o(done_epoch),.frame_o(done_frame),.result_bank_o(result_bank),
    .mem_req_valid_o(fq),.mem_req_ready_i(fr),.mem_write_o(fw),.mem_bank_o(fb),.mem_addr_o(faddr),
    .mem_wdata_o(fwd),.mem_tag_o(ft),.mem_rsp_valid_i(fv),.mem_rsp_ready_o(fa),
    .mem_rdata_i(frd),.mem_tag_i(frt),.mem_error_i(fe),
    .mul_req_valid_o(),.mul_req_ready_i(1'b0),.mul_a_o(),.mul_b_o(),.mul_signed_o(),.mul_tag_o(),
    .mul_rsp_valid_i(1'b0),.mul_rsp_ready_o(),.mul_product_i(64'd0),.mul_tag_i('0));
  kws_fe_sample_store samples(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.locked_i(wbusy),
    .load_valid_i(load),.load_ready_o(load_ready),.load_addr_i(load_addr),.load_data_i(load_data),.load_error_o(load_error),
    .req_valid_i(sq),.req_ready_o(sr),.pcm_addr_i(pcm_addr),.coeff_addr_i(coeff_addr),.tag_i(st),
    .rsp_valid_o(sv),.rsp_ready_i(sa),.pcm_o(pcm_data),.coeff_o(coeff_data),.error_o(se),.tag_o(srt));
kws_fe_frame_win window_op(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.abort_i(1'b0),
    .cmd_valid_i(wcmd),.cmd_ready_o(wready),.epoch_i(epoch),.frame_i(frame),.busy_o(wbusy),
    .done_valid_o(wdone),.done_ready_i(wdone_ready),.status_o(wstatus),.epoch_o(wepoch),.frame_o(wframe),
    .sample_req_valid_o(sq),.sample_req_ready_i(sr),.pcm_addr_o(pcm_addr),.coeff_addr_o(coeff_addr),.sample_tag_o(st),
    .sample_rsp_valid_i(sv),.sample_rsp_ready_o(sa),.pcm_i(pcm_data),.coeff_i(coeff_data),.sample_tag_i(srt),.sample_error_i(se),
    .write_req_valid_o(wq),.write_req_ready_i(wr),.write_addr_o(waddr),.write_data_o(wdata),.write_tag_o(wt),
    .write_rsp_valid_i(wv),.write_rsp_ready_o(wa),.write_tag_i(rtag[31:0]),.write_error_i(error_mem),
    .mul_req_valid_o(),.mul_req_ready_i(1'b0),.mul_a_o(),.mul_b_o(),.mul_signed_o(),.mul_tag_o(),
    .mul_rsp_valid_i(1'b0),.mul_rsp_ready_o(),.mul_product_i(64'd0),.mul_tag_i('0));
  assign q=owner==2 ? fq : owner==1 ? wq : hq;
  assign write_mem=owner==2 ? fw : owner==1 ? 1'b1 : hw;
  assign select_bank=owner==2 ? fb : owner==1 ? bank : hbank;
  assign addr=owner==2 ? faddr : owner==1 ? waddr : haddr;
  assign data=owner==2 ? fwd : owner==1 ? wdata : hdata;
  assign tag=owner==2 ? ft : owner==1 ? {8'b0,wt} : 40'h55;
  assign qready=allow_req && bank_ready[select_bank];
  assign rv=allow_rsp && (|bank_valid);
  assign rr=owner==2 ? fa : owner==1 ? wa : ha;
  assign rdata=bank_valid[1] ? bank_data[1] : bank_data[0];
  assign rtag=bank_valid[1] ? bank_tag[1] : bank_tag[0];
  assign error_mem=bank_valid[1] ? bank_error[1] : bank_error[0];
  assign fr=owner==2 && qready;assign fv=owner==2 && rv;
  // Poison only the selected rejected READ response at the DUT input; physical
  // SRAM and golden arrays are unchanged. Pure ABORT and write ACKs stay intact.
  assign frd=read_poison?64'hx:rdata;assign frt=rtag ^ (inject_tag ? 40'd1 : 40'd0);assign fe=error_mem||inject_error;
  assign wr=owner==1 && qready;assign wv=owner==1 && rv;
  for(genvar g=0;g<2;g++) begin: mems
    kws_fe_sram_sp #(.TAG_W(40)) mem(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),
      .req_valid_i(q && allow_req && select_bank==g),.req_ready_o(bank_ready[g]),
      .write_i(write_mem),.addr_i(addr),.wdata_i(data),.tag_i(tag),
      .rsp_valid_o(bank_valid[g]),.rsp_ready_i(rr&&allow_rsp),.rdata_o(bank_data[g]),.error_o(bank_error[g]),.tag_o(bank_tag[g]));
  end
  always @(negedge clk) begin rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};ticks++;end
  always @(posedge clk)begin: read_poison_monitor
    integer hit;
    if(!rst_n||flush)begin
      if(read_poison_guard||read_poison_recovery_pending)$fatal(1,"FFT poisoned read escaped through reset/flush");
    end else begin
      if(fv&&fa&&read_poison)begin
        hit=(inject_tag?2:0)+(dut.state_q==5?1:0);
        if(read_poison_guard||read_poison_recovery_pending||read_poison_hits[hit]||
           frd!==64'hx||abort_job!==1||(inject_error^inject_tag)!==1)
          $fatal(1,"FFT rejected read poison alignment");
        read_poison_hits[hit]=1;read_poison_responses++;read_poison_guard=1;
      end
      // Checking VALID (not just VALID&&READY) prohibits offering a new
      // butterfly even if downstream happens to be blocked, including X VALID.
      if(read_poison_guard)begin
        if(dut.bf_valid!==0)$fatal(1,"FFT consumed rejected poisoned read");
        if(done&&done_ready)begin
          if(status!==2)$fatal(1,"FFT poisoned read lost error priority");
          read_poison_guard=0;read_poison_done++;read_poison_recovery_pending=1;
        end
      end
    end
  end
  always @(posedge clk) begin: score
    integer stage,index,half,a,b,slot;logic [39:0] want_tag;
    if(!rst_n||flush) held=0;
    else begin
      if(bank_valid==2'b11) $fatal(1,"two responses outstanding");
      // A cancelled NEXT has no remaining memory response or legal successor
      // request. Iteration temporaries may change, but publication/ownership
      // must not advance while the aborted DONE is held or retired.
      if(next_cancel_guard&&(fq||fv||(|bank_valid)||requests!=next_cancel_requests||
         responses!=next_cancel_requests||writes!=next_cancel_writes||
         result_bank!==next_cancel_result_bank||dut.stage_q!==4'(next_cancel_stage)||
         dut.source_bank_q!==next_cancel_source_bank))
        $fatal(1,"FFT NEXT cancellation issued traffic or published successor");
      if(owner==2) begin
        if(held && (!fq || {fw,fb,faddr,fwd,ft}!==saved_req)) $fatal(1,"FFT offered request changed");
        held=fq&&!fr;saved_req={fw,fb,faddr,fwd,ft};
        if(held) req_stalls++;
        if((|bank_valid)&&!allow_rsp) rsp_stalls++;
        if(fq&&fr) begin
          if(requests!=responses) $fatal(1,"FFT advanced before acknowledgement");
          stage=requests/1024+1;index=(requests%1024)/4;slot=requests%4;
          half=1<<(stage-1);a=(index/half)*(2*half)+index%half;b=a+half;
          want_tag={epoch,frame,4'(stage),8'(index),1'(slot%2),1'(slot>=2),3'b0};
          if(stage>9 || fw!==(slot>=2) || faddr!==9'(slot%2 ? b : a) || ft!==want_tag ||
             fb!==(bank ^ 1'((stage-1)%2) ^ 1'(slot>=2))) $fatal(1,"FFT address/tag/order mismatch request=%0d",requests);
          if(fw) begin
            if(fwd!==expected[current_case*4608+(stage-1)*512+faddr])
              $fatal(1,"FFT stage oracle mismatch case=%0d stage=%0d addr=%0d got=%h expected=%h",current_case,stage,faddr,fwd,expected[current_case*4608+(stage-1)*512+faddr]);
            writes++;
          end
          requests++;
        end
        if(fv&&fa) begin responses++;if(responses>requests) $fatal(1,"orphan FFT response");end
      end else begin
        held=0;
        if(owner==1 && wq&&wr) begin
          if(wdata!==inputs[current_case*512+waddr]) $fatal(1,"window to FFT mismatch");window_writes++;
        end
      end
    end
  end
  task automatic host(input bit is_write,input bit which_bank,input integer address,input logic [63:0] value,output logic [63:0] result);
    integer guard;
    begin
      @(negedge clk);owner=0;hq=1;hw=is_write;hbank=which_bank;haddr=9'(address);hdata=value;ha=0;guard=0;
      do begin @(posedge clk);guard++;if(guard>100) $fatal(1,"host request timeout");end while(!qready);
      @(negedge clk);hq=0;ha=1;guard=0;
      do begin @(posedge clk);guard++;if(guard>100) $fatal(1,"host response timeout");end while(!rv);
      if(error_mem || rtag!==40'h55) $fatal(1,"host memory error");result=rdata;
      @(negedge clk);ha=0;
    end
  endtask
  task automatic prepare(input integer c,input bit use_window);
    integer wave,guard;logic [63:0] unused;
    begin
      @(negedge clk);current_case=c;frame=cases[c][6:0];epoch++;bank=epoch[0];owner=0;
      requests=0;responses=0;writes=0;window_writes=0;abort_job=0;stop_req=0;stop_rsp=0;inject_error=0;inject_tag=0;
      if(use_window) begin
        wave=cases[c]>>8;
        if(current_wave!=wave) begin
          for(integer k=0;k<16000;k++) begin
            @(negedge clk);load=1;load_addr=14'(k);load_data=pcm[wave*16000+k];
            @(posedge clk);if(!load_ready||load_error) $fatal(1,"PCM load failed");
          end
          @(negedge clk);load=0;current_wave=wave;
        end
        @(negedge clk);owner=1;wcmd=1;
        @(posedge clk);if(!wready) $fatal(1,"window not ready");
        @(negedge clk);wcmd=0;guard=0;
        while(!wdone) begin @(negedge clk);guard++;if(guard>25000) $fatal(1,"window timeout");end
        if(wstatus!==0 || wepoch!==epoch || wframe!==frame || window_writes!=512 || (|bank_valid)) $fatal(1,"window retirement mismatch");
        wdone_ready=1;@(negedge clk);wdone_ready=0;owner=0;
      end else for(integer k=0;k<512;k++) host(1,bank,k,inputs[c*512+k],unused);
    end
  endtask
  task automatic start_fft;
    begin
      @(negedge clk);owner=2;cmd=1;latency_start=ticks;
      @(posedge clk);if(!cmd_ready) $fatal(1,"FFT start not ready");
      @(negedge clk);cmd=0;
    end
  endtask
  task automatic retire(input integer expected_status,input bit read_result);
    integer guard,cycles;logic [63:0] actual;logic [25:0] held_done;
    begin
      guard=0;
      while(!done) begin @(negedge clk);guard++;if(guard>120000) $fatal(1,"FFT completion timeout");end
      cycles=ticks-latency_start;
      if(status!==2'(expected_status)||done_epoch!==epoch||done_frame!==frame||(|bank_valid)) $fatal(1,"FFT result/pending mismatch status=%0d expected=%0d",status,expected_status);
      if(expected_status==0) begin
        if(requests!=9216 || responses!=9216 || writes!=4608 || result_bank!==!bank) $fatal(1,"FFT nonconserving completion");
        frames_ok++;if(cycles<min_cycles) min_cycles=cycles;if(cycles>max_cycles) max_cycles=cycles;
      end
      held_done={status,done_epoch,done_frame,result_bank};
      // Completion is immutable; busy START and late abort must not reissue.
      abort_job=1;cmd=1;
      repeat(4) begin @(negedge clk);if(!done||cmd_ready||{status,done_epoch,done_frame,result_bank}!==held_done||fq) $fatal(1,"held completion changed");end
      abort_job=0;cmd=0;done_ready=1;@(negedge clk);done_ready=0;
      if(busy||done) $fatal(1,"FFT failed to become idle");
      if(read_result) for(integer k=0;k<512;k++) begin
        host(0,result_bank,k,0,actual);
        if(actual!==expected[current_case*4608+4096+k]) $fatal(1,"FFT final readback mismatch");readbacks++;
      end
      @(negedge clk);owner=0;
    end
  endtask
  task automatic reach(input integer target);
    integer guard;
    begin
      guard=0;
      while(dut.state_q!=target) begin @(negedge clk);guard++;if(guard>100) $fatal(1,"FFT target state missing %0d",target);end
    end
  endtask
  task automatic recover;
    begin prepare(18,0);start_fft();retire(0,1);end // random PCM, not the all-zero case
  endtask
  task automatic cancel_at_next(input integer target_stage,target_butterfly);
    integer guard,finished_pairs,old_frames,old_readbacks;
    bit reached;
    begin
      prepare(18,0);
      next_cancel_result_bank=result_bank;
      // The previous successful recovery and this newly prepared input use
      // opposite banks. A wrongly published success would change the bit,
      // rather than silently rewriting the retained value with itself.
      if(next_cancel_result_bank!==bank)$fatal(1,"FFT NEXT result-bank observation is not discriminating");
      start_fft();guard=0;reached=0;
      // Sample into a scalar flag to avoid the XSim 2021.1 while-expression
      // lowering issue; postassert the full boundary before driving abort.
      while(!reached)begin
        @(negedge clk);guard++;
        reached=(dut.state_q===4'd12&&dut.stage_q===4'(target_stage)&&
                 dut.butterfly_q===8'(target_butterfly));
        if(guard>120000)$fatal(1,"FFT NEXT target timeout stage=%0d butterfly=%0d",target_stage,target_butterfly);
      end
      finished_pairs=(target_stage-1)*256+target_butterfly+1;
      next_cancel_requests=4*finished_pairs;next_cancel_writes=2*finished_pairs;
      next_cancel_stage=target_stage;next_cancel_source_bank=bank^1'((target_stage-1)%2);
      if(dut.state_q!==4'd12||dut.stage_q!==4'(target_stage)||dut.butterfly_q!==8'(target_butterfly)||
         requests!=next_cancel_requests||responses!=next_cancel_requests||writes!=next_cancel_writes||
         fq||fv||(|bank_valid)||done||abort_job||dut.cancel_q||
         result_bank!==next_cancel_result_bank||dut.source_bank_q!==next_cancel_source_bank)
        $fatal(1,"FFT NEXT cancellation boundary mismatch stage=%0d butterfly=%0d",target_stage,target_butterfly);
      next_cancel_guard=1;abort_job=1;
      @(negedge clk);
      if(!done||status!==1||dut.state_q!==4'd13||result_bank!==next_cancel_result_bank||
         requests!=next_cancel_requests||responses!=next_cancel_requests||writes!=next_cancel_writes||
         fq||fv||(|bank_valid))
        $fatal(1,"FFT NEXT cancellation lost to successor/completion");
      retire(1,0); // Includes held-DONE stability, busy START and late ABORT.
      if(requests!=next_cancel_requests||responses!=next_cancel_requests||writes!=next_cancel_writes||
         result_bank!==next_cancel_result_bank||busy||done||fq||fv||(|bank_valid))
        $fatal(1,"FFT NEXT cancellation failed to retire cleanly");
      next_cancel_guard=0;aborts++;next_cancel_checks++;
      old_frames=frames_ok;old_readbacks=readbacks;
      recover(); // No reset/flush: full nonzero input, all nine stages/golden.
      if(frames_ok!=old_frames+1||readbacks!=old_readbacks+512||requests!=9216||responses!=9216||writes!=4608)
        $fatal(1,"FFT NEXT cancellation recovery incomplete");
      next_cancel_recoveries++;
    end
  endtask
  initial begin
    if($value$plusargs("SEED=%d",seed)) begin end
    rng=seed;$readmemh("fft_counts.mem",counts);
    if((^counts[0]===1'bx)||counts[0]==0||counts[0]>256) $fatal(1,"invalid FFT counts");
    $readmemh("fft_cases.mem",cases,0,counts[0]-1);$readmemh("fft_input.mem",inputs,0,counts[0]*512-1);
    $readmemh("fft_stages.mem",expected,0,counts[0]*4608-1);$readmemh("pcm.mem",pcm);
    repeat(3) @(negedge clk);rst_n=1;
    for(integer c=0;c<counts[0];c++) begin
      random_stalls=c!=0;prepare(c,1);start_fft();retire(0,1);
      if(c%50==0) $display("FFT_PROGRESS frames=%0d",c+1);
    end
    // Soft abort at every active scheduler state; request/response holds included.
    for(integer s=1;s<=12;s++) begin
      prepare(18,0);start_fft();reach(s);
      if(s==2||s==4||s==8||s==10) stop_req=1;
      if(s==3||s==5||s==9||s==11) stop_rsp=1;
      abort_job=1;repeat(4) @(negedge clk);abort_job=0;stop_req=0;stop_rsp=0;
      retire(1,0);aborts++;recover();
    end
    // NEXT recurrence: increment, group rollover, two stage boundaries and
    // final-stage completion collision. Each pair preserves real arithmetic.
    cancel_at_next(2,0);cancel_at_next(2,1);cancel_at_next(1,255);
    cancel_at_next(8,255);cancel_at_next(9,255);
    // Common flush in each state drops the owner and memory response together.
    for(integer s=1;s<=12;s++) begin
      prepare(18,0);start_fft();reach(s);flush=1;
      @(negedge clk);flush=0;
      repeat(6) begin @(negedge clk);if(done||fq||(|bank_valid)||busy) $fatal(1,"stale after FFT flush");end
      flushes++;recover();
    end
    // Reset while arithmetic is active and while a write acknowledgement exists.
    for(integer s=7;s<=11;s+=4) begin
      prepare(18,0);start_fft();reach(s);rst_n=0;
      @(negedge clk);rst_n=1;
      repeat(6) begin @(negedge clk);if(done||fq||(|bank_valid)||busy) $fatal(1,"stale after FFT reset");end
      resets++;recover();
    end
    // Both read/write slots: bus error and wrong tag, including error+abort priority.
    for(integer kind=0;kind<2;kind++) for(integer slot=0;slot<4;slot++) begin
      prepare(18,0);start_fft();reach(slot==0?3:slot==1?5:slot==2?9:11);
      inject_error=kind==0;inject_tag=kind==1;abort_job=1;
      retire(2,0);errors++;
      if(slot<2&&(read_poison_responses!=2*kind+slot+1||read_poison_done!=read_poison_responses||
         read_poison_guard||!read_poison_recovery_pending))$fatal(1,"FFT poisoned read did not retire");
      recover();
      if(slot<2)begin read_poison_recoveries++;read_poison_recovery_pending=0;end
    end
    prepare(18,0);frame=101;start_fft();retire(3,0);errors++;
    if(requests!=0||responses!=0||writes!=0) $fatal(1,"bad frame issued traffic");recover();
    if(req_stalls==0||rsp_stalls==0) $fatal(1,"FFT stall coverage absent");
    if(next_cancel_checks!=5||next_cancel_recoveries!=5||next_cancel_guard)
      $fatal(1,"FFT NEXT cancellation matrix incomplete");
    if(read_poison_hits!=4'b1111||read_poison_responses!=4||read_poison_done!=4||read_poison_recoveries!=4||
       read_poison_guard||read_poison_recovery_pending)$fatal(1,"FFT poisoned read matrix incomplete");
    $display("FE_FFT_READ_POISON responses=4 errors=2 bad_tags=2 wait_a=2 wait_b=2 new_issues=0 recoveries=4 pending=0");
    $display("FE_FFT_NEXT_CANCEL checks=5 recoveries=5 pending=0");
    $display("FE_FFT_PASS frames=%0d abort=%0d flush=%0d reset=%0d errors=%0d readbacks=%0d req_stalls=%0d rsp_stalls=%0d cycles_min=%0d cycles_max=%0d pending=0",
      frames_ok,aborts,flushes,resets,errors,readbacks,req_stalls,rsp_stalls,min_cycles,max_cycles);$finish;
  end
  initial begin #400000000;$fatal(1,"FFT watchdog");end
endmodule
