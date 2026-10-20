`timescale 1ns/1ps
module kws_fe_power_mel_tb;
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
  logic hq=0,hw=0,ha=0;logic [1:0] hbank=0;logic [8:0] haddr;logic [63:0] hdata;
  logic q,qready,write_mem,rv,rr,error_mem;logic [1:0] select_bank;
  logic [8:0] addr;logic [63:0] data,rdata;logic [39:0] tag,rtag;
  logic [3:0] bank_ready,bank_valid,bank_error;logic [63:0] bank_data[0:3];logic [39:0] bank_tag[0:3];
  logic [31:0] rng,counts[0:1],cases[0:255];logic [15:0] pcm[0:191999];
  logic [63:0] inputs[0:131071],expected[0:1179647];
  bit random_stalls=0,stop_req=0,stop_rsp=0,inject_error=0,inject_tag=0;
  integer seed=1,ticks=0,current_case=0,current_wave=-1;
  wire allow_req=!stop_req && (!random_stalls || rng[0] || rng[3] || ticks%8==0);
  wire allow_rsp=!stop_rsp && (!random_stalls || rng[2] || rng[5] || ticks%8==0);
  integer requests=0,responses=0,writes=0,window_writes=0,frames_ok=0,readbacks=0;
  integer aborts=0,flushes=0,resets=0,errors=0,req_stalls=0,rsp_stalls=0;
  integer min_cycles=2147483647,max_cycles=0,latency_start;
  bit held=0;logic [114:0] saved_req;
  logic pcmd=0,pready,pbusy,pdone,pdone_ready=0,pop=0,pdone_op,pabort=0;
  logic [1:0] pstatus;logic [15:0] pepoch;logic [6:0] pframe;
  logic pq,pr,pw,pv,pa,pe;logic [1:0] pspace;logic [8:0] paddr;
  logic [63:0] pwd;logic [39:0] pt,prt;
  bit pinject_error=0,pinject_tag=0;
  logic [63:0] pm_rdata;
  bit read_poison_guard=0,read_poison_recovery_pending=0;
  bit [3:0] read_poison_hits=0;
  integer read_poison_responses=0,read_poison_done=0,read_poison_recoveries=0;
  wire read_poison=owner==3&&pabort&&(pinject_error||pinject_tag)&&energy_op.state_q==5;
  integer prequests=0,presponses=0,pwrites=0,power_jobs=0,mel_jobs=0,preadbacks=0;
  integer paborts=0,pflushes=0,presets=0,perrors=0,pstalls=0;
  bit pm_index_pair_active=0,pm_index_armed=0,pm_index_guard=0;
  bit [1:0] pm_index_hits=0;
  integer pm_index_target=0,pm_index_requests=0,pm_index_writes=0;
  integer pm_index_checks=0,pm_index_retired=0,pm_index_recoveries=0,pm_index_readbacks=0;
  bit pheld=0;logic [115:0] psaved;
  logic [63:0] power_ref[0:65791],mel_ref[0:10239];logic [31:0] term_ref[0:492],ecounts[0:1];
kws_fe_power_mel energy_op(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.abort_i(pabort),
    .cmd_valid_i(pcmd),.cmd_ready_o(pready),.op_i(pop),.epoch_i(epoch),.frame_i(frame),
    .busy_o(pbusy),.done_valid_o(pdone),.done_ready_i(pdone_ready),.status_o(pstatus),.epoch_o(pepoch),.frame_o(pframe),.op_o(pdone_op),
    .mem_req_valid_o(pq),.mem_req_ready_i(pr),.mem_write_o(pw),.mem_space_o(pspace),.mem_addr_o(paddr),
    .mem_wdata_o(pwd),.mem_tag_o(pt),.mem_rsp_valid_i(pv),.mem_rsp_ready_o(pa),.mem_rdata_i(pm_rdata),.mem_tag_i(prt),.mem_error_i(pe),
    .mul_req_valid_o(),.mul_req_ready_i(1'b0),.mul_a_o(),.mul_b_o(),.mul_signed_o(),.mul_tag_o(),
    .mul_rsp_valid_i(1'b0),.mul_rsp_ready_o(),.mul_product_i(64'd0),.mul_tag_i('0));
  assign pr=owner==3&&qready;assign pv=owner==3&&rv;
  // Rejected WAIT_READ payload only: no RAM/fixture mutation and no poisoning
  // of ordinary ABORT, write responses, FFT or the following recovery task.
  assign pm_rdata=read_poison?64'hx:rdata;
  assign prt=rtag^(pinject_tag?40'd1:40'd0);assign pe=error_mem||pinject_error;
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
  assign q=owner==3 ? pq : owner==2 ? fq : owner==1 ? wq : hq;
  assign write_mem=owner==3 ? pw : owner==2 ? fw : owner==1 ? 1'b1 : hw;
  assign select_bank=owner==3 ? (pspace==0 ? {1'b0,result_bank} : pspace+2'd1) : owner==2 ? {1'b0,fb} : owner==1 ? {1'b0,bank} : hbank;
  assign addr=owner==3 ? paddr : owner==2 ? faddr : owner==1 ? waddr : haddr;
  assign data=owner==3 ? pwd : owner==2 ? fwd : owner==1 ? wdata : hdata;
  assign tag=owner==3 ? pt : owner==2 ? ft : owner==1 ? {8'b0,wt} : 40'h55;
  assign qready=allow_req && bank_ready[select_bank];
  assign rv=allow_rsp && (|bank_valid);
  assign rr=owner==3 ? pa : owner==2 ? fa : owner==1 ? wa : ha;
  assign rdata=bank_valid[3] ? bank_data[3] : bank_valid[2] ? bank_data[2] : bank_valid[1] ? bank_data[1] : bank_data[0];
  assign rtag=bank_valid[3] ? bank_tag[3] : bank_valid[2] ? bank_tag[2] : bank_valid[1] ? bank_tag[1] : bank_tag[0];
  assign error_mem=bank_valid[3] ? bank_error[3] : bank_valid[2] ? bank_error[2] : bank_valid[1] ? bank_error[1] : bank_error[0];
  assign fr=owner==2 && qready;assign fv=owner==2 && rv;
  assign frd=rdata;assign frt=rtag ^ (inject_tag ? 40'd1 : 40'd0);assign fe=error_mem||inject_error;
  assign wr=owner==1 && qready;assign wv=owner==1 && rv;
  for(genvar g=0;g<4;g++) begin: mems
    kws_fe_sram_sp #(.TAG_W(40)) mem(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),
      .req_valid_i(q && allow_req && select_bank==g),.req_ready_o(bank_ready[g]),
      .write_i(write_mem),.addr_i(addr),.wdata_i(data),.tag_i(tag),
      .rsp_valid_o(bank_valid[g]),.rsp_ready_i(rr&&allow_rsp),.rdata_o(bank_data[g]),.error_o(bank_error[g]),.tag_o(bank_tag[g]));
  end
  always @(negedge clk) begin rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};ticks++;end
  always @(posedge clk)begin: read_poison_monitor
    integer hit;
    if(!rst_n||flush)begin
      if(read_poison_guard||read_poison_recovery_pending)$fatal(1,"PM poisoned read escaped through reset/flush");
    end else begin
      if(pv&&pa&&read_poison)begin
        hit=(pop?2:0)+(pinject_tag?1:0);
        if(read_poison_guard||read_poison_recovery_pending||read_poison_hits[hit]||
           pm_rdata!==64'hx||pabort!==1||(pinject_error^pinject_tag)!==1)
          $fatal(1,"PM rejected read poison alignment");
        read_poison_hits[hit]=1;read_poison_responses++;read_poison_guard=1;
      end
      if(read_poison_guard)begin
        if(energy_op.mv!==0)$fatal(1,"PM consumed rejected poisoned read");
        if(pdone&&pdone_ready)begin
          if(pstatus!==2)$fatal(1,"PM poisoned read lost error priority");
          read_poison_guard=0;read_poison_done++;read_poison_recovery_pending=1;
        end
      end
    end
  end
  always @(posedge clk)begin: pm_index_cancel_monitor
    integer hit;
    if(!rst_n||flush)begin
      if(pm_index_pair_active||pm_index_armed||pm_index_guard)
        $fatal(1,"PM NEXT cancellation/recovery used reset or flush");
    end else begin
      if(pm_index_armed)begin
        hit=pm_index_target-255;
        if(hit<0||hit>1)$fatal(1,"PM NEXT cancellation unexpected target");
        if(pm_index_hits[hit]||owner!=3||pop!==0||pabort!==1||energy_op.cancel_q!==0||
           energy_op.state_q!==4'd11||energy_op.index_q!==9'(pm_index_target)||
           prequests!=pm_index_requests||presponses!=pm_index_requests||pwrites!=pm_index_writes||
           pq!==0||pv!==0||energy_op.mv!==0||energy_op.rv!==0||bank_valid!==4'b0||pdone!==0)
          $fatal(1,"PM NEXT new ABORT missed exact accepted-edge boundary index=%0d",pm_index_target);
        pm_index_hits[hit]=1;pm_index_checks++;pm_index_armed=0;pm_index_guard=1;
      end
      // Private iteration values may change on the canceled edge. No memory
      // offer or MAC offer may escape, including while DONE is held/retired.
      if(pm_index_guard)begin
        if(owner!=3||pq!==0||pv!==0||energy_op.mv!==0||energy_op.rv!==0||bank_valid!==4'b0||
           prequests!=pm_index_requests||presponses!=pm_index_requests||pwrites!=pm_index_writes)
          $fatal(1,"PM NEXT cancellation issued successor traffic");
        if(pdone&&pdone_ready)begin
          if(pstatus!==1||pepoch!==epoch||pframe!==frame||pdone_op!==0)
            $fatal(1,"PM NEXT cancellation lost terminal identity/priority");
          pm_index_guard=0;pm_index_retired++;
        end
      end
    end
  end
  always @(posedge clk) begin: score
    integer stage,index,half,a,b,slot;logic [39:0] want_tag;
    if(!rst_n||flush) held=0;
    else begin
      if((bank_valid & (bank_valid-4'd1))!=0) $fatal(1,"two responses outstanding");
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
  task automatic host(input bit is_write,input logic [1:0] which_bank,input integer address,input logic [63:0] value,output logic [63:0] result);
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

  always @(posedge clk) begin: power_mel_score
    integer idx,want_addr;bit want_write;logic [1:0] want_space;logic [39:0] want_tag;
    if(!rst_n||flush||owner!=3) pheld=0;
    else begin
      if(pheld&&(!pq||{pw,pspace,paddr,pwd,pt}!==psaved)) $fatal(1,"PM offered request changed");
      pheld=pq&&!pr;psaved={pw,pspace,paddr,pwd,pt};if(pheld) pstalls++;
      if(pq&&pr) begin
        if(prequests!=presponses) $fatal(1,"PM advanced before acknowledgement");
        if(!pop) begin idx=prequests/2;want_write=prequests%2;want_addr=idx;want_space=want_write?1:0;end
        else if(prequests<493) begin idx=prequests;want_write=0;want_addr=term_ref[idx][29:21];want_space=1;end
        else begin idx=prequests-493;want_write=1;want_addr=idx;want_space=2;end
        want_tag={epoch,frame,pop,9'(idx),want_write,6'b0};
        if(pw!==want_write||pspace!==want_space||paddr!==9'(want_addr)||pt!==want_tag)
          $fatal(1,"PM address/tag/order mismatch request=%0d",prequests);
        if(pw) begin
          if(pwd!==(pop ? mel_ref[current_case*40+paddr] : power_ref[current_case*257+paddr]))
            $fatal(1,"PM oracle mismatch op=%0d case=%0d addr=%0d",pop,current_case,paddr);
          pwrites++;
        end
        prequests++;
      end
      if(pv&&pa) begin presponses++;if(presponses>prequests) $fatal(1,"PM orphan response");end
    end
  end
  task automatic pm_start;
    begin
      @(negedge clk);owner=3;prequests=0;presponses=0;pwrites=0;pcmd=1;
      @(posedge clk);if(!pready) $fatal(1,"PM not ready");
      @(negedge clk);pcmd=0;
    end
  endtask
  task automatic pm_retire(input integer code,input bit read_result);
    integer guard,n;logic [25:0] snapshot;logic [63:0] actual;
    begin
      guard=0;
      while(!pdone) begin @(negedge clk);guard++;if(guard>20000) $fatal(1,"PM completion timeout");end
      if(pstatus!==2'(code)||pepoch!==epoch||pframe!==frame||pdone_op!==pop||(|bank_valid))
        $fatal(1,"PM result/pending mismatch status=%0d expected=%0d",pstatus,code);
      if(code==0) begin
        if(prequests!=(pop?533:514)||presponses!=prequests||pwrites!=(pop?40:257)) $fatal(1,"PM nonconserving completion");
        if(pop) mel_jobs++;else power_jobs++;
      end
      snapshot={pstatus,pepoch,pframe,pdone_op};pabort=1;pcmd=1;
      repeat(4) begin @(negedge clk);if(!pdone||pready||pq||{pstatus,pepoch,pframe,pdone_op}!==snapshot) $fatal(1,"PM held completion changed");end
      pabort=0;pcmd=0;pdone_ready=1;@(negedge clk);pdone_ready=0;
      if(pbusy||pdone) $fatal(1,"PM not idle after retirement");
      n=pop?40:257;
      if(read_result) for(integer k=0;k<n;k++) begin
        host(0,pop?2'd3:2'd2,k,0,actual);
        if(actual!==(pop?mel_ref[current_case*40+k]:power_ref[current_case*257+k])) $fatal(1,"PM readback mismatch");preadbacks++;
      end
      @(negedge clk);owner=0;
    end
  endtask
  task automatic pm_prepare(input bit operation);
    logic [63:0] unused;
    begin
      @(negedge clk);current_case=18;frame=cases[18][6:0];epoch++;pop=operation;
      pabort=0;pinject_error=0;pinject_tag=0;stop_req=0;stop_rsp=0;owner=0;
      if(operation) begin
        for(integer k=0;k<257;k++) host(1,2,k,power_ref[18*257+k],unused);
      end else for(integer k=0;k<257;k++) host(1,{1'b0,result_bank},k,expected[18*4608+4096+k],unused);
    end
  endtask
  task automatic pm_recover(input bit operation);
    begin pm_prepare(operation);pm_start();pm_retire(0,1);end
  endtask
  task automatic pm_reach(input integer target);
    integer guard;
    begin
      guard=0;while(energy_op.state_q!=target) begin @(negedge clk);guard++;if(guard>20000) $fatal(1,"PM state missing %0d",target);end
    end
  endtask
  task automatic pm_cancel_at_next(input integer target_index);
    integer guard,old_jobs,old_readbacks,nonzero_values;
    bit reached;
    logic [25:0] snapshot;
    begin
      pm_index_pair_active=1;pm_index_target=target_index;
      pm_index_requests=2*(target_index+1);pm_index_writes=target_index+1;
      pm_prepare(0);
      nonzero_values=0;
      for(integer k=0;k<257;k++)begin
        if(^power_ref[18*257+k]===1'bx)$fatal(1,"PM NEXT recovery fixture unknown");
        if(power_ref[18*257+k]!=0)nonzero_values++;
      end
      if(nonzero_values==0)$fatal(1,"PM NEXT recovery fixture vacuously zero");
      pm_start();guard=0;reached=0;
      // Sample the combined predicate into a scalar for XSim 2021.1, then
      // postassert it before offering a new ABORT on the following edge.
      while(!reached)begin
        @(negedge clk);guard++;
        reached=(energy_op.state_q===4'd11&&energy_op.index_q===9'(target_index));
        if(guard>20000)$fatal(1,"PM NEXT target timeout index=%0d",target_index);
      end
      if(energy_op.state_q!==4'd11||energy_op.index_q!==9'(target_index)||
         pop!==0||pdone_op!==0||pabort!==0||energy_op.cancel_q!==0||
         prequests!=pm_index_requests||presponses!=pm_index_requests||pwrites!=pm_index_writes||
         pq!==0||pv!==0||energy_op.mv!==0||energy_op.rv!==0||bank_valid!==4'b0||pdone!==0)
        $fatal(1,"PM NEXT cancellation prefix mismatch index=%0d",target_index);
      pm_index_armed=1;pabort=1;
      @(negedge clk);
      if(pm_index_armed||!pm_index_guard||pdone!==1||pstatus!==1||energy_op.state_q!==4'd12||
         pepoch!==epoch||pframe!==frame||pdone_op!==0)
        $fatal(1,"PM NEXT cancellation lost to successor or success index=%0d",target_index);
      snapshot={pstatus,pepoch,pframe,pdone_op};
      // Do not display and retract an unaccepted START while DONE is held.
      repeat(4)begin
        @(negedge clk);
        if(pdone!==1||pready!==0||pcmd!==0||{pstatus,pepoch,pframe,pdone_op}!==snapshot)
          $fatal(1,"PM NEXT held DONE changed");
      end
      pabort=0;pdone_ready=1;@(negedge clk);pdone_ready=0;
      if(pm_index_guard||pbusy!==0||pdone!==0||pq!==0||pv!==0||energy_op.mv!==0||bank_valid!==4'b0||
         prequests!=pm_index_requests||presponses!=pm_index_requests||pwrites!=pm_index_writes)
        $fatal(1,"PM NEXT cancellation retirement incomplete");
      paborts++;old_jobs=power_jobs;old_readbacks=preadbacks;
      pm_recover(0); // Reload nonzero FFT input; full POWER + 257 golden readbacks, no reset/flush.
      if(power_jobs!=old_jobs+1||preadbacks!=old_readbacks+257||prequests!=514||presponses!=514||pwrites!=257||
         pbusy!==0||pdone!==0||pq!==0||pv!==0||energy_op.mv!==0||bank_valid!==4'b0)
        $fatal(1,"PM NEXT nonzero recovery incomplete");
      pm_index_recoveries++;pm_index_readbacks+=257;pm_index_pair_active=0;
      $display("FE_PM_INDEX_CANCEL_CASE index=%0d requests=%0d responses=%0d writes=%0d aligned=1 status=1 recovery_requests=514 recovery_responses=514 recovery_writes=257 readbacks=257 pending=0",
        target_index,pm_index_requests,pm_index_requests,pm_index_writes);
    end
  endtask

  initial begin
    if($value$plusargs("SEED=%d",seed)) begin end
    rng=seed;$readmemh("fft_counts.mem",counts);
    if((^counts[0]===1'bx)||counts[0]==0||counts[0]>256) $fatal(1,"invalid FFT counts");
    $readmemh("fft_cases.mem",cases,0,counts[0]-1);$readmemh("fft_input.mem",inputs,0,counts[0]*512-1);
    $readmemh("fft_stages.mem",expected,0,counts[0]*4608-1);$readmemh("pcm.mem",pcm);
    $readmemh("energy_counts.mem",ecounts);if(ecounts[0]!==counts[0]) $fatal(1,"invalid PM counts");
    $readmemh("power.mem",power_ref,0,counts[0]*257-1);$readmemh("mel.mem",mel_ref,0,counts[0]*40-1);$readmemh("mel_terms.mem",term_ref);
    repeat(3) @(negedge clk);rst_n=1;
    for(integer c=0;c<counts[0];c++) begin
      random_stalls=c!=0;prepare(c,1);start_fft();retire(0,1);
      pop=0;pm_start();pm_retire(0,1);pop=1;pm_start();pm_retire(0,1);
      if(c%50==0) $display("FFT_PROGRESS frames=%0d",c+1);
    end

    for(integer s=1;s<=11;s++) begin
      pm_prepare(1);pm_start();pm_reach(s);
      if(s==4||s==9) stop_req=1;if(s==5||s==10) stop_rsp=1;
      pabort=1;repeat(4) @(negedge clk);pabort=0;stop_req=0;stop_rsp=0;
      pm_retire(1,0);paborts++;pm_recover(1);
    end
    for(integer s=1;s<=11;s++) begin
      pm_prepare(1);pm_start();pm_reach(s);flush=1;
      @(negedge clk);flush=0;
      repeat(6) begin @(negedge clk);if(pdone||pq||pbusy||(|bank_valid)) $fatal(1,"PM stale after flush");end
      pflushes++;pm_recover(1);
    end
    for(integer op=0;op<2;op++) begin
      pm_prepare(1'(op));pm_start();pm_reach(op?10:7);rst_n=0;
      @(negedge clk);rst_n=1;
      repeat(6) begin @(negedge clk);if(pdone||pq||pbusy||(|bank_valid)) $fatal(1,"PM stale after reset");end
      presets++;pm_recover(1'(op));
    end
    for(integer op=0;op<2;op++) for(integer kind=0;kind<2;kind++) for(integer slot=0;slot<2;slot++) begin
      pm_prepare(1'(op));pm_start();pm_reach(slot?10:5);
      pinject_error=kind==0;pinject_tag=kind==1;pabort=1;
      pm_retire(2,0);perrors++;
      if(slot==0&&(read_poison_responses!=2*op+kind+1||read_poison_done!=read_poison_responses||
         read_poison_guard||!read_poison_recovery_pending))$fatal(1,"PM poisoned read did not retire");
      pm_recover(1'(op));
      if(slot==0)begin read_poison_recoveries++;read_poison_recovery_pending=0;end
    end
    for(integer op=0;op<2;op++) begin: range_errors
      logic [63:0] unused;
      pm_prepare(1'(op));
      host(1,op?2'd2:{1'b0,result_bank},op?term_ref[0][29:21]:0,op?64'h8000000000000000:64'h8000000080000000,unused);
      pm_start();pm_retire(2,0);if(pwrites!=0) $fatal(1,"PM range failure wrote output");
      perrors++;pm_recover(1'(op));
    end
    for(integer op=0;op<2;op++) begin
      pm_prepare(1'(op));frame=101;pm_start();pm_retire(3,0);
      if(prequests!=0||presponses!=0) $fatal(1,"PM invalid frame traffic");perrors++;pm_recover(1'(op));
    end
    pm_cancel_at_next(255);pm_cancel_at_next(256);
    if(pstalls==0||power_jobs!=counts[0]+9||mel_jobs!=counts[0]+29) $fatal(1,"PM coverage/count failure");
    if(pm_index_hits!=2'b11||pm_index_checks!=2||pm_index_retired!=2||pm_index_recoveries!=2||pm_index_readbacks!=514||
       pm_index_pair_active||pm_index_armed||pm_index_guard)$fatal(1,"PM NEXT cancellation matrix incomplete");
    if(read_poison_hits!=4'b1111||read_poison_responses!=4||read_poison_done!=4||read_poison_recoveries!=4||
       read_poison_guard||read_poison_recovery_pending)$fatal(1,"PM poisoned read matrix incomplete");
    $display("FE_PM_READ_POISON responses=4 errors=2 bad_tags=2 power=2 mel=2 new_issues=0 recoveries=4 pending=0");
    $display("FE_PM_INDEX_CANCEL checks=2 recoveries=2 aligned=2 readbacks=514 new_requests=0 new_mac=0 pending=0");
    $display("FE_PM_PASS chain_frames=%0d power_jobs=%0d mel_jobs=%0d abort=%0d flush=%0d reset=%0d errors=%0d readbacks=%0d stalls=%0d pending=0",
      frames_ok,power_jobs,mel_jobs,paborts,pflushes,presets,perrors,preadbacks,pstalls);$finish;
  end
  initial begin #400000000;$fatal(1,"FFT watchdog");end
endmodule
