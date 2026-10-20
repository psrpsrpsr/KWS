`timescale 1ns/1ps
module kws_fe_pcm_int8_tb;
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
  integer owner=0; // 0 bench, 1 FRAME_WIN, 2 FFT, 3 POWER/Mel, 4 log/requant
  logic hq=0,hw=0,ha=0;logic [2:0] hbank=0;logic [11:0] haddr;logic [63:0] hdata;
  logic q,qready,write_mem,rv,rr,error_mem;logic [2:0] select_bank;
  logic [11:0] addr;logic [63:0] data,rdata;logic [39:0] tag,rtag;
  logic [4:0] bank_ready,bank_valid,bank_error;logic [63:0] bank_data[0:4];logic [39:0] bank_tag[0:4];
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
  integer prequests=0,presponses=0,pwrites=0,power_jobs=0,mel_jobs=0,preadbacks=0;
  integer paborts=0,pflushes=0,presets=0,perrors=0,pstalls=0;
  bit pheld=0;logic [115:0] psaved;
  logic [63:0] power_ref[0:65791],mel_ref[0:10239];logic [31:0] term_ref[0:492],ecounts[0:1];
  logic lcmd=0,lready,lbusy,ldone,ldone_ready=0,labort=0;
  logic [1:0] lstatus;logic [15:0] lepoch;logic [6:0] lframe;
  logic lq,lr,lw,ls,lv,la,le;logic [11:0] laddr;logic [7:0] lwd,feature_read;
  logic [39:0] lt,lrt;bit linject_error=0,linject_tag=0;
  logic [63:0] log_rdata;
  bit read_poison_guard=0,read_poison_recovery_pending=0;
  bit [1:0] read_poison_hits=0;
  integer read_poison_responses=0,read_poison_done=0,read_poison_recoveries=0;
  wire read_poison=owner==4&&labort&&(linject_error||linject_tag)&&log_op.state_q==2;
  integer lrequests=0,lresponses=0,lwrites=0,log_jobs=0,byte_readbacks=0,layout_bytes=0;
  integer laborts=0,lflushes=0,lresets=0,lerrors=0,lstalls=0;
  bit lheld=0;logic [61:0] lsaved;
  logic [31:0] log_ref[0:10239],lcounts[0:1];logic [7:0] feature_ref[0:10239];
kws_fe_log_frame log_op(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.abort_i(labort),
    .cmd_valid_i(lcmd),.cmd_ready_o(lready),.epoch_i(epoch),.frame_i(frame),
    .busy_o(lbusy),.done_valid_o(ldone),.done_ready_i(ldone_ready),.status_o(lstatus),.epoch_o(lepoch),.frame_o(lframe),
    .mem_req_valid_o(lq),.mem_req_ready_i(lr),.mem_write_o(lw),.mem_space_o(ls),.mem_addr_o(laddr),.mem_wdata_o(lwd),.mem_tag_o(lt),
    .mem_rsp_valid_i(lv),.mem_rsp_ready_o(la),.mem_rdata_i(log_rdata),.mem_tag_i(lrt),.mem_error_i(le),
    .mul_req_valid_o(),.mul_req_ready_i(1'b0),.mul_a_o(),.mul_b_o(),.mul_signed_o(),.mul_tag_o(),
    .mul_rsp_valid_i(1'b0),.mul_rsp_ready_o(),.mul_product_i(64'd0),.mul_tag_i('0));
  assign lr=owner==4&&qready;assign lv=owner==4&&rv;
  // Only error/tag+ABORT WAIT_READ responses are X-poisoned at this DUT input.
  // The physical Mel SRAM and numerical reference remain untouched.
  assign log_rdata=read_poison?64'hx:rdata;
  assign lrt=rtag^(linject_tag?40'd1:40'd0);assign le=error_mem||linject_error;
  kws_fe_sram_sp #(.DATA_W(8),.ADDR_W(12),.DEPTH(4040),.TAG_W(40)) features(
    .clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.req_valid_i(q&&allow_req&&select_bank==4),.req_ready_o(bank_ready[4]),
    .write_i(write_mem),.addr_i(addr),.wdata_i(data[7:0]),.tag_i(tag),
    .rsp_valid_o(bank_valid[4]),.rsp_ready_i(rr&&allow_rsp),.rdata_o(feature_read),.error_o(bank_error[4]),.tag_o(bank_tag[4]));
  assign bank_data[4]={56'b0,feature_read};
kws_fe_power_mel energy_op(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.abort_i(pabort),
    .cmd_valid_i(pcmd),.cmd_ready_o(pready),.op_i(pop),.epoch_i(epoch),.frame_i(frame),
    .busy_o(pbusy),.done_valid_o(pdone),.done_ready_i(pdone_ready),.status_o(pstatus),.epoch_o(pepoch),.frame_o(pframe),.op_o(pdone_op),
    .mem_req_valid_o(pq),.mem_req_ready_i(pr),.mem_write_o(pw),.mem_space_o(pspace),.mem_addr_o(paddr),
    .mem_wdata_o(pwd),.mem_tag_o(pt),.mem_rsp_valid_i(pv),.mem_rsp_ready_o(pa),.mem_rdata_i(rdata),.mem_tag_i(prt),.mem_error_i(pe),
    .mul_req_valid_o(),.mul_req_ready_i(1'b0),.mul_a_o(),.mul_b_o(),.mul_signed_o(),.mul_tag_o(),
    .mul_rsp_valid_i(1'b0),.mul_rsp_ready_o(),.mul_product_i(64'd0),.mul_tag_i('0));
  assign pr=owner==3&&qready;assign pv=owner==3&&rv;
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
  assign q=owner==4 ? lq : owner==3 ? pq : owner==2 ? fq : owner==1 ? wq : hq;
  assign write_mem=owner==4 ? lw : owner==3 ? pw : owner==2 ? fw : owner==1 ? 1'b1 : hw;
  assign select_bank=owner==4 ? (ls?3'd4:3'd3) : owner==3 ? (pspace==0 ? {1'b0,result_bank} : pspace+2'd1) : owner==2 ? {1'b0,fb} : owner==1 ? {1'b0,bank} : hbank;
  assign addr=owner==4 ? laddr : owner==3 ? paddr : owner==2 ? faddr : owner==1 ? waddr : haddr;
  assign data=owner==4 ? {56'b0,lwd} : owner==3 ? pwd : owner==2 ? fwd : owner==1 ? wdata : hdata;
  assign tag=owner==4 ? lt : owner==3 ? pt : owner==2 ? ft : owner==1 ? {8'b0,wt} : 40'h55;
  assign qready=allow_req && bank_ready[select_bank];
  assign rv=allow_rsp && (|bank_valid);
  assign rr=owner==4 ? la : owner==3 ? pa : owner==2 ? fa : owner==1 ? wa : ha;
  assign rdata=bank_valid[4] ? bank_data[4] : bank_valid[3] ? bank_data[3] : bank_valid[2] ? bank_data[2] : bank_valid[1] ? bank_data[1] : bank_data[0];
  assign rtag=bank_valid[4] ? bank_tag[4] : bank_valid[3] ? bank_tag[3] : bank_valid[2] ? bank_tag[2] : bank_valid[1] ? bank_tag[1] : bank_tag[0];
  assign error_mem=bank_valid[4] ? bank_error[4] : bank_valid[3] ? bank_error[3] : bank_valid[2] ? bank_error[2] : bank_valid[1] ? bank_error[1] : bank_error[0];
  assign fr=owner==2 && qready;assign fv=owner==2 && rv;
  assign frd=rdata;assign frt=rtag ^ (inject_tag ? 40'd1 : 40'd0);assign fe=error_mem||inject_error;
  assign wr=owner==1 && qready;assign wv=owner==1 && rv;
  for(genvar g=0;g<4;g++) begin: mems
    kws_fe_sram_sp #(.TAG_W(40)) mem(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),
      .req_valid_i(q && allow_req && select_bank==g),.req_ready_o(bank_ready[g]),
      .write_i(write_mem),.addr_i(addr[8:0]),.wdata_i(data),.tag_i(tag),
      .rsp_valid_o(bank_valid[g]),.rsp_ready_i(rr&&allow_rsp),.rdata_o(bank_data[g]),.error_o(bank_error[g]),.tag_o(bank_tag[g]));
  end
  always @(negedge clk) begin rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};ticks++;end
  always @(posedge clk)begin: read_poison_monitor
    integer hit;
    if(!rst_n||flush)begin
      if(read_poison_guard||read_poison_recovery_pending)$fatal(1,"LOG poisoned read escaped through reset/flush");
    end else begin
      if(lv&&la&&read_poison)begin
        hit=linject_tag?1:0;
        if(read_poison_guard||read_poison_recovery_pending||read_poison_hits[hit]||
           log_rdata!==64'hx||labort!==1||(linject_error^linject_tag)!==1)
          $fatal(1,"LOG rejected read poison alignment");
        read_poison_hits[hit]=1;read_poison_responses++;read_poison_guard=1;
      end
      if(read_poison_guard)begin
        if(log_op.qv!==0)$fatal(1,"LOG consumed rejected poisoned read");
        if(ldone&&ldone_ready)begin
          if(lstatus!==2)$fatal(1,"LOG poisoned read lost error priority");
          read_poison_guard=0;read_poison_done++;read_poison_recovery_pending=1;
        end
      end
    end
  end
  always @(posedge clk) begin: score
    integer stage,index,half,a,b,slot;logic [39:0] want_tag;
    if(!rst_n||flush) held=0;
    else begin
      if((bank_valid & (bank_valid-5'd1))!=0) $fatal(1,"two responses outstanding");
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
  task automatic host(input bit is_write,input logic [2:0] which_bank,input integer address,input logic [63:0] value,output logic [63:0] result);
    integer guard;
    begin
      @(negedge clk);owner=0;hq=1;hw=is_write;hbank=which_bank;haddr=12'(address);hdata=value;ha=0;guard=0;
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


  always @(posedge clk) begin: log_score
    integer band;bit write_expected;logic [39:0] tag_expected;
    if(!rst_n||flush||owner!=4) lheld=0;
    else begin
      if(lheld&&(!lq||{lw,ls,laddr,lwd,lt}!==lsaved)) $fatal(1,"LOG request changed while stalled");
      lheld=lq&&!lr;lsaved={lw,ls,laddr,lwd,lt};if(lheld) lstalls++;
      if(lq&&lr) begin
        if(lrequests!=lresponses) $fatal(1,"LOG advanced before acknowledgement");
        band=lrequests/2;write_expected=lrequests%2;
        tag_expected={epoch,frame,6'(band),write_expected,10'b0};
        if(lw!==write_expected||ls!==write_expected||laddr!==12'(write_expected?40*frame+band:band)||lt!==tag_expected)
          $fatal(1,"LOG address/tag/order mismatch");
        if(lw) begin
          if(lwd!==feature_ref[current_case*40+band]) $fatal(1,"FEATURE oracle mismatch case=%0d band=%0d",current_case,band);
          lwrites++;
        end
        lrequests++;
      end
      if(lv&&la) begin lresponses++;if(lresponses>lrequests) $fatal(1,"LOG orphan response");end
      if(log_op.rv&&log_op.state_q==4&&!log_op.re) begin
        if(log_op.log_value!==log_ref[current_case*40+log_op.band_q]) $fatal(1,"FRAME LOG oracle mismatch");
      end
    end
  end
  task automatic log_start;
    begin
      @(negedge clk);owner=4;lrequests=0;lresponses=0;lwrites=0;lcmd=1;
      @(posedge clk);if(!lready) $fatal(1,"LOG frame not ready");
      @(negedge clk);lcmd=0;
    end
  endtask
  task automatic log_retire(input integer status_expected,input bit read_result);
    integer guard;logic [24:0] snapshot;logic [63:0] actual;
    begin
      guard=0;while(!ldone) begin @(negedge clk);guard++;if(guard>3000) $fatal(1,"LOG frame timeout");end
      if(lstatus!==2'(status_expected)||lepoch!==epoch||lframe!==frame||(|bank_valid)) $fatal(1,"LOG frame result/pending mismatch");
      if(status_expected==0) begin
        if(lrequests!=80||lresponses!=80||lwrites!=40) $fatal(1,"LOG frame conservation");log_jobs++;
      end
      snapshot={lstatus,lepoch,lframe};labort=1;lcmd=1;
      repeat(4) begin @(negedge clk);if(!ldone||lready||lq||{lstatus,lepoch,lframe}!==snapshot) $fatal(1,"LOG held done changed");end
      labort=0;lcmd=0;ldone_ready=1;@(negedge clk);ldone_ready=0;
      if(lbusy||ldone) $fatal(1,"LOG frame not idle");
      if(read_result) for(integer k=0;k<40;k++) begin
        host(0,4,40*frame+k,0,actual);
        if(actual!=={56'b0,feature_ref[current_case*40+k]}) $fatal(1,"FEATURE readback mismatch");byte_readbacks++;
      end
      @(negedge clk);owner=0;
    end
  endtask
  task automatic log_prepare;
    logic [63:0] unused;
    begin
      @(negedge clk);current_case=18;frame=cases[18][6:0];epoch++;owner=0;labort=0;
      linject_error=0;linject_tag=0;stop_req=0;stop_rsp=0;
      for(integer k=0;k<40;k++) host(1,3,k,mel_ref[18*40+k],unused);
    end
  endtask
  task automatic log_recover;
    begin log_prepare();log_start();log_retire(0,1);end
  endtask
  task automatic log_reach(input integer state_target);
    integer guard;
    begin
      guard=0;while(log_op.state_q!=state_target) begin @(negedge clk);guard++;if(guard>100) $fatal(1,"LOG frame state missing");end
    end
  endtask
  task automatic check_full_layout;
    logic [63:0] actual;
    begin
      for(integer k=0;k<4040;k++) begin
        host(0,4,k,0,actual);
        if(actual!=={56'b0,feature_ref[(current_case-100)*40+k]}) $fatal(1,"FEATURE complete 101-frame layout mismatch");
        layout_bytes++;
      end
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
    $readmemh("log_counts.mem",lcounts);if(lcounts[0]!==counts[0]) $fatal(1,"invalid LOG frame counts");
    $readmemh("log_frame.mem",log_ref,0,counts[0]*40-1);$readmemh("feature.mem",feature_ref,0,counts[0]*40-1);
    repeat(3) @(negedge clk);rst_n=1;
    for(integer c=0;c<counts[0];c++) begin
      random_stalls=c!=0;prepare(c,1);start_fft();retire(0,1);
      pop=0;pm_start();pm_retire(0,1);pop=1;pm_start();pm_retire(0,1);
      log_start();log_retire(0,1);
      if(frame==100&&(current_wave==6||current_wave==8)) check_full_layout();
      if(c%50==0) $display("PCM_INT8_PROGRESS frames=%0d",c+1);
    end


    for(integer s=1;s<=7;s++) begin
      log_prepare();log_start();log_reach(s);
      if(s==1||s==5) stop_req=1;if(s==2||s==6) stop_rsp=1;
      labort=1;repeat(4) @(negedge clk);labort=0;stop_req=0;stop_rsp=0;
      log_retire(1,0);laborts++;log_recover();
    end
    for(integer s=1;s<=7;s++) begin
      log_prepare();log_start();log_reach(s);flush=1;
      @(negedge clk);flush=0;
      repeat(6) begin @(negedge clk);if(ldone||lq||lbusy||(|bank_valid)) $fatal(1,"LOG stale after flush");end
      lflushes++;log_recover();
    end
    for(integer s=4;s<=6;s+=2) begin
      log_prepare();log_start();log_reach(s);rst_n=0;
      @(negedge clk);rst_n=1;
      repeat(6) begin @(negedge clk);if(ldone||lq||lbusy||(|bank_valid)) $fatal(1,"LOG stale after reset");end
      lresets++;log_recover();
    end
    for(integer kind=0;kind<2;kind++) for(integer slot=0;slot<2;slot++) begin
      log_prepare();log_start();log_reach(slot?6:2);linject_error=kind==0;linject_tag=kind==1;labort=1;
      log_retire(2,0);lerrors++;
      if(slot==0&&(read_poison_responses!=kind+1||read_poison_done!=read_poison_responses||
         read_poison_guard||!read_poison_recovery_pending))$fatal(1,"LOG poisoned read did not retire");
      log_recover();
      if(slot==0)begin read_poison_recoveries++;read_poison_recovery_pending=0;end
    end
    for(integer kind=0;kind<2;kind++) begin: invalid_input
      logic [63:0] unused;
      log_prepare();host(1,3,0,kind?64'h7fffffffffffffff:64'hffffffffffffffff,unused);
      log_start();log_retire(2,0);
      if(lwrites!=0) $fatal(1,"LOG invalid data wrote feature");lerrors++;log_recover();
    end
    log_prepare();frame=101;log_start();log_retire(3,0);
    if(lrequests!=0||lresponses!=0) $fatal(1,"LOG bad frame issued traffic");lerrors++;log_recover();
    if(log_jobs!=counts[0]+23||lstalls==0||layout_bytes!=8080) $fatal(1,"LOG frame coverage failure");
    if(read_poison_hits!=2'b11||read_poison_responses!=2||read_poison_done!=2||read_poison_recoveries!=2||
       read_poison_guard||read_poison_recovery_pending)$fatal(1,"LOG poisoned read matrix incomplete");
    $display("FE_LOG_READ_POISON responses=2 errors=1 bad_tags=1 new_issues=0 recoveries=2 pending=0");
    $display("FE_PCM_INT8_PASS chain_frames=%0d log_jobs=%0d abort=%0d flush=%0d reset=%0d errors=%0d byte_readbacks=%0d layout_bytes=%0d stalls=%0d pending=0",
      frames_ok,log_jobs,laborts,lflushes,lresets,lerrors,byte_readbacks,layout_bytes,lstalls);$finish;
  end
  initial begin #400000000;$fatal(1,"PCM INT8 watchdog");end
endmodule
