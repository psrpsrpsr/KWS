`timescale 1ns/1ps
// Independent STREAM_PCM integration suite. Authenticated job fixtures only;
// no UVM, AXI, classifier, waveform dump, or cycle-equivalence claim.
// +BAD_EXPECT=1 corrupts one expected feature byte, never DUT/fixture inputs.
module kws_fe_local_stream_tb;
  logic clk=0;always #5 clk=~clk;
  logic rst_n=0,flush=0,abort_job=0;
  logic cv=0,cr,ce;logic [2:0] ci=0;logic [127:0] cd=0,program_mem[0:4];
  logic pv=0,pr,pe,pc;logic [13:0] paddr=0;logic [15:0] pdata=0;
  logic bv=0,br,discard=0;logic [15:0] begin_epoch=16'h4567;
  logic [10:0] free_slots;logic primed,service_fault;
  logic cmd=0,ready,busy,done,dr=0,feature_valid;
  logic [15:0] epoch=16'h4567,out_epoch;logic [3:0] nd=5;logic [7:0] nf=101;
  logic [31:0] mult=1233805362;logic [5:0] shift=47;logic [1:0] status;logic [8:0] retired;
  logic q,qr,w,rv,rr;logic [2:0] bank;logic [11:0] addr;logic [63:0] data,rd;
  logic [47:0] tag,rt;logic err;
  logic host_mode=0,hq=0,hr=0;logic [11:0] ha=0;
  logic rq,ww,rready;logic [2:0] mb;logic [11:0] ma;logic [47:0] mt;
  logic [4:0] mready,mvalid,merror;logic [63:0] mdata[0:4];logic [47:0] mtag[0:4];
  logic [7:0] byte_data;
  logic [15:0] pcm[0:191999];logic [63:0] power_ref[0:311483],mel_ref[0:48479];
  logic [7:0] features[0:48479],negative_original;logic [31:0] counts[0:2],rng;
  integer seed=1,bad_expect=0,ticks=0,wave=8,hold_q=0;
  bit stalls=1,stop_rsp=0,show_rsp=0,hold_last=0,cancel_watch=0;
  integer requests=0,responses=0,mul_requests=0,mul_responses=0;
  integer samples=0,sample_responses=0,dummies=0,launched=0,frame_releases=0;
  integer op_requests=0,op_responses=0,op_mul_requests=0,op_mul_responses=0;
  integer op_samples=0,op_sample_responses=0,power_writes=0,mel_writes=0,feature_writes=0;
  integer jobs=0,bytes_checked=0,begins=0,starts=0,aborts=0,bad_configs=0,flushes=0,resets=0;
  integer total_pcm=0,total_requests=0,total_responses=0,total_mul=0,total_mul_responses=0;
  integer total_samples=0,total_sample_responses=0,total_dummies=0,total_releases=0;
  integer successful_local=0,successful_mul=0,successful_samples=0,successful_pcm=0;
  integer last_holds=0,request_stalls=0,pcm_full_stalls=0,pcm_busy_accepts=0;
  integer future_stalls=0,future_targets=0,begin_stalls=0,producer_delays=0;
  integer reset_mem_drops=0,session_pcm=0,session_floor=0,session_releases=0;
  logic session_active=0,sample_owned=0,sample_dummy=0;
  logic [15:0] sample_expected_pcm=0;logic [31:0] sample_expected_tag=0;
  logic held_req=0,held_pcm=0,held_begin=0,held_cmd=0,held_sample=0,held_rsp=0;
  logic [127:0] saved_req;logic [29:0] saved_pcm;logic [15:0] saved_begin;
  logic [65:0] saved_cmd;logic [54:0] saved_sample;logic [112:0] saved_rsp;
  logic [2:0] prior_owner=0;
  wire permit_req=!stalls||rng[0]||rng[3]||ticks%8==0;
  wire permit_rsp=show_rsp||(!stop_rsp&&hold_q==0&&(!stalls||rng[2]||rng[5]||ticks%8==0));

  kws_fe_local_top #(.STREAM_PCM(1'b1)) dut(
    .clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.abort_i(abort_job),
    .cfg_valid_i(cv),.cfg_ready_o(cr),.cfg_index_i(ci),.cfg_data_i(cd),.cfg_error_o(ce),
    .pcm_valid_i(pv),.pcm_ready_o(pr),.pcm_addr_i(paddr),.pcm_data_i(pdata),
    .pcm_error_o(pe),.pcm_complete_o(pc),
    .stream_begin_valid_i(bv),.stream_begin_ready_o(br),.stream_begin_epoch_i(begin_epoch),
    .stream_discard_i(discard),.pcm_raw_free_o(free_slots),.stream_primed_o(primed),
    .stream_service_fault_o(service_fault),
    .cmd_valid_i(cmd),.cmd_ready_o(ready),.epoch_i(epoch),.descriptor_count_i(nd),
    .frame_count_i(nf),.multiplier_i(mult),.shift_i(shift),
    .busy_o(busy),.done_valid_o(done),.done_ready_i(dr),.status_o(status),
    .epoch_o(out_epoch),.retired_o(retired),.feature_valid_o(feature_valid),
    .mem_req_valid_o(q),.mem_req_ready_i(qr),.mem_write_o(w),.mem_bank_o(bank),
    .mem_addr_o(addr),.mem_wdata_o(data),.mem_tag_o(tag),
    .mem_rsp_valid_i(rv),.mem_rsp_ready_o(rr),.mem_rdata_i(rd),.mem_tag_i(rt),.mem_error_i(err));

  assign rq=host_mode? hq:q;assign ww=!host_mode&&w;
  assign mb=host_mode?3'd4:bank;assign ma=host_mode?ha:addr;
  assign mt=host_mode?48'h1234:tag;
  assign rready=permit_req&&mready[mb];assign qr=!host_mode&&rready;
  assign rv=!host_mode&&permit_rsp&&(|mvalid);
  assign rd=mvalid[4]?mdata[4]:mvalid[3]?mdata[3]:mvalid[2]?mdata[2]:mvalid[1]?mdata[1]:mdata[0];
  assign rt=mvalid[4]?mtag[4]:mvalid[3]?mtag[3]:mvalid[2]?mtag[2]:mvalid[1]?mtag[1]:mtag[0];
  assign err=mvalid[4]?merror[4]:mvalid[3]?merror[3]:mvalid[2]?merror[2]:mvalid[1]?merror[1]:merror[0];
  for(genvar g=0;g<4;g++) begin:banks
    kws_fe_sram_sp #(.ADDR_W(12),.DEPTH(g==2?257:g==3?40:512),.TAG_W(48)) mem(
      .clk_i(clk),.rst_ni(rst_n),.flush_i(flush),
      .req_valid_i(rq&&permit_req&&mb==g),.req_ready_o(mready[g]),
      .write_i(ww),.addr_i(ma),.wdata_i(data),.tag_i(mt),
      .rsp_valid_o(mvalid[g]),.rsp_ready_i(permit_rsp&&(host_mode?hr:rr)),
      .rdata_o(mdata[g]),.error_o(merror[g]),.tag_o(mtag[g]));
  end
  kws_fe_sram_sp #(.DATA_W(8),.ADDR_W(12),.DEPTH(4040),.TAG_W(48)) feature_mem(
    .clk_i(clk),.rst_ni(rst_n),.flush_i(flush),
    .req_valid_i(rq&&permit_req&&mb==4),.req_ready_o(mready[4]),
    .write_i(ww),.addr_i(ma),.wdata_i(data[7:0]),.tag_i(mt),
    .rsp_valid_o(mvalid[4]),.rsp_ready_i(permit_rsp&&(host_mode?hr:rr)),
    .rdata_o(byte_data),.error_o(merror[4]),.tag_o(mtag[4]));
  assign mdata[4]={56'b0,byte_data};

  // Driver code reads the old RNG at negedge; NBA changes cannot race it.
  always @(negedge clk) begin ticks++;rng<={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};end
  function automatic integer reflect_address(input integer frame,input integer index);
    integer j;
    begin
      j=160*frame-256+index;
      reflect_address=j<0?-j:j>=16000?31998-j:j;
    end
  endfunction
  function automatic integer floor_after(input integer frame);
    integer j,a,result;
    begin
      result=16000;
      if(frame<100) for(integer n=0;n<480;n++) begin
        j=160*(frame+1)-256+n;
        a=j<0?-j:j>=16000?31998-j:j;
        if(a<result) result=a;
      end
      floor_after=result;
    end
  endfunction

  // All transfers are sampled before NBA; post-edge metadata checks use #1.
  // Test drivers modify controls only at negedge and inspect counters at #2.
  always @(posedge clk) begin:score
    integer need,mul_need,new_floor;
    if(!rst_n||flush) begin
      held_req=0;held_pcm=0;held_begin=0;held_cmd=0;held_sample=0;held_rsp=0;
      hold_q<=0;show_rsp<=0;sample_owned=0;
      session_active=0;session_pcm=0;session_floor=0;session_releases=0;
    end else begin
      if(hold_q>0) begin
        hold_q<=hold_q-1;
        if(done||feature_valid) $fatal(1,"stream completed before final feature write response");
      end
      if((|mvalid)&&permit_rsp) show_rsp<=!(host_mode?hr:rr);
      if(!( |mvalid)) show_rsp<=0;
      if((mvalid&(mvalid-5'd1))!=0) $fatal(1,"stream multiple SRAM response owners");
      if(busy&&(cr||ready||br)) $fatal(1,"stream configuration/START/begin lock failure");
      if(pe||service_fault||dut.mul_error) $fatal(1,"unexpected stream service diagnostic");
      if(held_req&&(!q||{w,bank,addr,data,tag}!==saved_req)) $fatal(1,"stream stalled local request changed");
      if(held_pcm&&(!pv||{paddr,pdata}!==saved_pcm)) $fatal(1,"stream displayed PCM changed");
      if(held_begin&&(!bv||begin_epoch!==saved_begin)) $fatal(1,"stream displayed begin changed");
      if(held_cmd&&(!cmd||{epoch,nd,nf,mult,shift}!==saved_cmd)) $fatal(1,"stream displayed START changed");
      if(held_sample&&(!dut.sq||{dut.pcm_addr,dut.coeff_addr,dut.st}!==saved_sample))
        $fatal(1,"stream displayed future sample changed");
      if(held_rsp&&(!rv||{rd,rt,err}!==saved_rsp)) $fatal(1,"TB displayed memory response changed");
      held_req=!host_mode&&q&&!qr;saved_req={w,bank,addr,data,tag};
      held_pcm=pv&&!pr;saved_pcm={paddr,pdata};
      held_begin=bv&&!br;saved_begin=begin_epoch;
      held_cmd=cmd&&!ready;saved_cmd={epoch,nd,nf,mult,shift};
      held_sample=dut.sq&&!dut.sr;saved_sample={dut.pcm_addr,dut.coeff_addr,dut.st};
      held_rsp=rv&&!rr;saved_rsp={rd,rt,err};
      if(held_req) request_stalls++;
      if(held_pcm&&free_slots==0) pcm_full_stalls++;
      if(held_begin) begin_stalls++;
      if(held_sample&&dut.pcm_addr>=session_pcm) future_stalls++;

      if(bv&&br) begin
        if(busy||dut.sample_pending_q||dut.pending_q||!dut.mul_idle||dut.mul_pending!=0||pv||dut.sq)
          $fatal(1,"stream begin bypassed an existing owner");
        begins++;session_active=1;session_pcm=0;session_floor=0;session_releases=0;
      end
      if(cmd&&ready) starts++;
      if(!host_mode) begin
        // This watch starts at the naturally stalled future request, after
        // every earlier memory/mul/RNE owner has drained. Even an unaccepted
        // new offer is forbidden; there is no old arithmetic offer to drain.
        if(cancel_watch&&(q||(|dut.mul_qv)||dut.window_op.rne_in_valid))
          $fatal(1,"dummy cancellation generated arithmetic or memory traffic");
        if(dut.ov&&dut.oready) begin
          if(requests!=responses||launched!=retired||dut.frame!==7'(launched/5)||
             dut.opcode!==3'(launched%5+1)||out_epoch!==16'h4567||sample_owned)
            $fatal(1,"stream operator order/owner mismatch");
          if(mul_requests!=mul_responses||dut.mul_pending!=0||!dut.mul_idle)
            $fatal(1,"stream operator issued before multiply drain");
          launched++;prior_owner=dut.opcode;
          op_requests=0;op_responses=0;op_mul_requests=0;op_mul_responses=0;
          op_samples=0;op_sample_responses=0;
        end
        if((dut.mul_qv&dut.mul_qr)!=0) begin
          if(((dut.mul_qv&dut.mul_qr)&((dut.mul_qv&dut.mul_qr)-4'd1))!=0)
            $fatal(1,"stream multiple multiply requests");
          mul_requests++;op_mul_requests++;total_mul++;
        end
        if((dut.mul_rv&dut.mul_rr)!=0) begin
          if(((dut.mul_rv&dut.mul_rr)&((dut.mul_rv&dut.mul_rr)-4'd1))!=0)
            $fatal(1,"stream multiple multiply responses");
          mul_responses++;op_mul_responses++;total_mul_responses++;
          if(mul_responses>mul_requests) $fatal(1,"stream orphan multiply response");
        end
        if(dut.sv!==sample_owned||(dut.sq&&dut.sr&&dut.sv&&dut.sa))
          $fatal(1,"stream sample response latency/turnover");
        if(dut.sq&&dut.sr) begin
          if(sample_owned||dut.opcode!=1||dut.coeff_addr>=480||
             dut.st!=={16'h4567,dut.frame,dut.coeff_addr}) $fatal(1,"stream sample ownership/tag");
          sample_owned=1;sample_expected_tag=dut.st;
          sample_dummy=dut.pcm_addr>=session_pcm;
          if(!sample_dummy&&(dut.coeff_addr!==9'(op_samples)||
             dut.pcm_addr!==14'(reflect_address(dut.frame,op_samples))))
            $fatal(1,"stream independent reflected-address/sample-order mismatch");
          sample_expected_pcm=sample_dummy?16'b0:pcm[wave*16000+dut.pcm_addr];
          if(sample_dummy) begin
            if(!cancel_watch||!dut.oa) $fatal(1,"stream dummy without visible cancellation");
            dummies++;total_dummies++;
          end
          samples++;op_samples++;total_samples++;
        end
        if(dut.sv&&dut.sa) begin
          if(!sample_owned||dut.srt!==sample_expected_tag||dut.se!==0||
             dut.pcm_data!==sample_expected_pcm||(^dut.coeff_data)===1'bx)
            $fatal(1,"stream sample response mismatch");
          if(sample_dummy&&(dut.coeff_data!==0||!dut.oa)) $fatal(1,"stream dummy consumed without cancel");
          sample_owned=0;sample_responses++;op_sample_responses++;total_sample_responses++;
        end
        if(q&&qr) begin
          if(requests!=responses||dut.opcode!==prior_owner||tag[47:40]!=={5'b0,dut.opcode})
            $fatal(1,"stream local owner/tag mismatch");
          if(w&&bank==2) begin
            if(addr>=257||data!==power_ref[(wave*101+dut.frame)*257+addr]) $fatal(1,"STREAM power oracle mismatch");
            power_writes++;
          end
          if(w&&bank==3) begin
            if(addr>=40||data!==mel_ref[wave*4040+dut.frame*40+addr]) $fatal(1,"STREAM Mel oracle mismatch");
            mel_writes++;
          end
          if(w&&bank==4) begin
            if(addr>=4040||addr/40!=dut.frame||tag[39:24]!==16'h4567)
              $fatal(1,"stream feature address/tag mismatch");
            if(data!=={56'b0,features[wave*4040+addr]}) begin
              if(bad_expect&&jobs==0&&wave==8&&dut.frame==0&&addr==0&&
                 tag==={8'd5,16'h4567,7'd0,6'd0,1'b1,10'd0}&&
                 features[8*4040]===(negative_original^8'h01)&&data==={56'b0,negative_original})
                $fatal(1,"FE_LOCAL_STREAM_CHECKER_FAIL BAD_EXPECT wave=8 frame=0 byte=0");
              $fatal(1,"STREAM feature oracle mismatch");
            end
            feature_writes++;
            if(addr==4039&&hold_last) begin hold_q<=32;last_holds++;end
          end
          requests++;op_requests++;total_requests++;
        end
        if(rv&&rr) begin
          responses++;op_responses++;total_responses++;
          if(responses>requests) $fatal(1,"stream orphan local response");
        end
        if(dut.od&&dut.odready) begin
          if(requests!=responses||(|mvalid)||sample_owned||dut.sample_pending_q||
             mul_requests!=mul_responses||dut.mul_pending!=0||!dut.mul_idle)
            $fatal(1,"stream operator retired before drain");
          if(dut.rs==0) begin
            case(dut.opcode) 1:need=512;2:need=9216;3:need=514;4:need=533;default:need=80;endcase
            case(dut.opcode) 1:mul_need=480;2:mul_need=9216;3:mul_need=514;4:mul_need=986;default:mul_need=40;endcase
            if(op_requests!=need||op_responses!=need||op_mul_requests!=mul_need||op_mul_responses!=mul_need||
               op_samples!=(dut.opcode==1?480:0)||op_sample_responses!=op_samples)
              $fatal(1,"stream successful operator conservation op=%0d",dut.opcode);
            if(dut.opcode==1&&!dut.oa) begin
              if(dut.frame!=session_releases) $fatal(1,"stream FRAME release order");
              new_floor=floor_after(dut.frame);
              if(new_floor>session_pcm) $fatal(1,"stream release passed old loaded frontier");
              session_floor=new_floor;session_releases++;frame_releases++;total_releases++;
            end
          end
        end
      end
      if(pv&&pr) begin
        if(!session_active||paddr!=session_pcm||pdata!==pcm[wave*16000+paddr]||abort_job||discard)
          $fatal(1,"stream producer address/data/disposition");
        session_pcm++;total_pcm++;
        if(busy) pcm_busy_accepts++;
      end
      if(samples!=sample_responses+integer'(sample_owned)) $fatal(1,"stream sample conservation");
    end
    #1;
    if(free_slots!==11'(1024-(session_pcm-session_floor))||
       primed!==(session_active&&session_pcm>=257)||pc!==(session_active&&session_pcm==16000))
      $fatal(1,"stream lifecycle/credit mismatch loaded=%0d floor=%0d",session_pcm,session_floor);
    if(session_floor>session_pcm||session_pcm-session_floor>1024) $fatal(1,"stream capacity invariant");
  end

  task automatic configure;
    begin
      for(integer i=0;i<5;i++) begin
        @(negedge clk);cv=1;ci=3'(i);cd=program_mem[i];
        @(posedge clk);if(cr!==1) $fatal(1,"stream configure not ready");#2;
        if(ce) $fatal(1,"stream canonical program rejected");
        @(negedge clk);cv=0;
      end
    end
  endtask
  task automatic begin_session(input integer which);
    begin
      @(negedge clk);wave=which;bv=1;begin_epoch=16'h4567;
      @(posedge clk);if(br!==1) $fatal(1,"stream new begin blocked");#2;
      @(negedge clk);bv=0;
      if(session_pcm!=0||session_floor!=0||primed||pc||service_fault) $fatal(1,"stream begin kept old generation");
    end
  endtask
  task automatic load_to(input integer limit,input bit random_delay);
    integer guard,delay_cycles;logic accepted;
    begin
      while(session_pcm<limit) begin
        delay_cycles=random_delay?integer'(rng[9:8]):0;
        repeat(delay_cycles) @(negedge clk);
        producer_delays+=delay_cycles;
        @(negedge clk);pv=1;paddr=14'(session_pcm);pdata=pcm[wave*16000+session_pcm];
        guard=0;accepted=0;
        while(!accepted) begin
          @(posedge clk);accepted=pr;#2;guard++;
          if(guard>1000000) $fatal(1,"stream producer timeout at %0d",paddr);
        end
        if(pe) $fatal(1,"stream legal PCM rejected");
        @(negedge clk);pv=0;
      end
    end
  endtask
  task automatic start_job;
    begin
      @(negedge clk);host_mode=0;
      requests=0;responses=0;mul_requests=0;mul_responses=0;samples=0;sample_responses=0;
      dummies=0;launched=0;frame_releases=0;power_writes=0;mel_writes=0;feature_writes=0;
      epoch=16'h4567;nd=5;nf=101;mult=1233805362;shift=47;cmd=1;
      @(posedge clk);if(ready!==1) $fatal(1,"stream START not ready");#2;
      @(negedge clk);cmd=0;epoch=16'hba98;nd=0;nf=0;mult=0;shift=0;
      if(feature_valid) $fatal(1,"stream START retained old publication");
    end
  endtask
  task automatic wait_future;
    integer guard;
    begin
      guard=0;
      while(!(dut.sq&&!dut.sr&&dut.frame==1&&dut.pcm_addr==257&&dut.coeff_addr==353)) begin
        @(negedge clk);guard++;if(guard>1000000) $fatal(1,"stream natural future boundary missing");
      end
      #2;
      if(session_pcm!=257||requests!=11208||responses!=11208||mul_requests!=11589||mul_responses!=11589||
         samples!=833||sample_responses!=833||retired!=5||launched!=6||frame_releases!=1||sample_owned)
        $fatal(1,"stream future boundary exact conservation");
      future_targets++;
    end
  endtask
  task automatic finish_job(input integer code,input bit read_features);
    integer guard;logic [27:0] snapshot;
    begin
      guard=0;
      while(!done) begin @(negedge clk);guard++;if(guard>15000000) $fatal(1,"stream job testbench watchdog");end
      #2;
      if(status!==2'(code)||out_epoch!==16'h4567||(|mvalid)||requests!=responses||sample_owned||
         samples!=sample_responses||feature_valid!==(code==0)||mul_requests!=mul_responses||
         dut.mul_pending!=0||!dut.mul_idle||dut.sample_pending_q||dut.pending_q)
        $fatal(1,"stream completion status/ownership mismatch code=%0d status=%0d",code,status);
      if(code==0) begin
        if(retired!=505||launched!=505||requests!=1096355||mul_requests!=1134836||
           samples!=48480||dummies!=0||session_pcm!=16000||frame_releases!=101||session_floor!=16000||
           power_writes!=25957||mel_writes!=4040||feature_writes!=4040||!pc||free_slots!=1024)
          $fatal(1,"stream full job exact conservation");
        jobs++;successful_local+=requests;successful_mul+=mul_requests;
        successful_samples+=samples;successful_pcm+=session_pcm;
        $display("FE_LOCAL_STREAM_JOB job=%0d wave=%0d epoch=4567 frames=101 pcm=16000 samples=48480 local=1096355 mul=1134836 power=25957 mel=4040 features=4040 releases=101 pending=0",jobs,wave);
      end
      // Do not display and then withdraw a new START while DONE is held.
      // Late ABORT must leave this completed result unchanged.
      @(negedge clk);snapshot={status,out_epoch,retired,feature_valid};abort_job=1;
      repeat(4) begin
        @(posedge clk);#2;
        if(!done||{status,out_epoch,retired,feature_valid}!==snapshot||q||ready||br)
          $fatal(1,"stream held DONE changed or released ownership early");
      end
      @(negedge clk);cmd=0;abort_job=0;dr=1;
      @(posedge clk);#2;
      @(negedge clk);dr=0;
      if(busy||done||feature_valid!==(code==0)) $fatal(1,"stream DONE acknowledgement/publication");
      if(read_features) begin
        host_mode=1;
        for(integer k=0;k<4040;k++) begin
          @(negedge clk);hq=1;ha=12'(k);hr=0;
          do @(posedge clk);while(!rready);
          #2;@(negedge clk);hq=0;hr=1;
          do @(posedge clk);while(!(permit_rsp&&(|mvalid)));
          if(!feature_valid||err||rt!==48'h1234||rd!=={56'b0,features[wave*4040+k]})
            $fatal(1,"STREAM full feature readback mismatch");
          bytes_checked++;
          #2;@(negedge clk);hr=0;
        end
        host_mode=0;
      end
    end
  endtask
  task automatic complete_stream(input bit pause_future);
    begin
      load_to(257,0);if(!primed||pc) $fatal(1,"stream 257-point priming boundary");
      hold_last=1;start_job();
      if(pause_future) begin
        wait_future();
        repeat(8) begin @(posedge clk);if(dut.sr!==0) $fatal(1,"future data fabricated before producer resume");#2;end
      end
      fork
        load_to(16000,1);
        finish_job(0,1);
      join
      hold_last=0;
    end
  endtask
  task automatic check_cleared;
    begin
      repeat(4) begin
        @(negedge clk);#2;
        if(busy||done||q||feature_valid||(|mvalid)||dut.sq||dut.sv||dut.sample_pending_q||
           dut.pending_q||dut.mul_pending!=0||!dut.mul_idle||primed||pc||free_slots!=1024||service_fault)
          $fatal(1,"stream common clear leaked an old generation");
      end
    end
  endtask

  initial begin
    if($value$plusargs("SEED=%d",seed)) begin end
    if($value$plusargs("BAD_EXPECT=%d",bad_expect)) begin end
    rng=32'(seed);if(rng==0) rng=1;
    $readmemh("job_counts.mem",counts);
    if(counts[0]!==12||counts[1]!==101||counts[2]!==4040) $fatal(1,"invalid STREAM fixture counts");
    $readmemh("program.mem",program_mem);$readmemh("pcm.mem",pcm);
    $readmemh("job_power.mem",power_ref);$readmemh("job_mel.mem",mel_ref);$readmemh("job_features.mem",features);
    negative_original=features[8*4040];
    if((^negative_original)===1'bx) $fatal(1,"missing stream feature fixture");
    if(bad_expect) features[8*4040]=negative_original^8'h01;
    repeat(3) @(negedge clk);rst_n=1;configure();

    begin_session(8);complete_stream(0);
    start_job();finish_job(3,0);bad_configs++;
    if(requests||mul_requests||samples||launched||retired) $fatal(1,"consumed generation reused without begin");

    // Natural future request: one complete frame plus 353 data samples of the
    // next FRAME, with no unaccepted producer lane and no other pending owner.
    begin_session(8);load_to(257,0);start_job();wait_future();
    @(negedge clk);bv=1;begin_epoch=16'h4567;
    repeat(4) begin @(posedge clk);if(br!==0) $fatal(1,"busy begin accepted");#2;end
    @(negedge clk);abort_job=1;cancel_watch=1;
    finish_job(1,0);aborts++;
    if(requests!=11208||responses!=11208||mul_requests!=11589||mul_responses!=11589||
       samples!=834||sample_responses!=834||dummies!=1||retired!=5||launched!=6||frame_releases!=1)
      $fatal(1,"stream future cancel exact conservation");
    cancel_watch=0;wave=9;
    // The already displayed begin is accepted only after old DONE retires.
    @(posedge clk);if(br!==1) $fatal(1,"held begin failed to release after cancel drain");#2;
    @(negedge clk);bv=0;
    if(session_pcm||session_floor||primed||pc||service_fault) $fatal(1,"same-epoch recovery retained old generation");
    $display("FE_LOCAL_STREAM_CANCEL local=11208 mul=11589 samples=834 dummy=1 retired=5 released=1 same_epoch_rebegin=1 pending=0");
    complete_stream(1);

    begin_session(8);load_to(257,0);start_job();wait_future();
    @(negedge clk);flush=1;
    @(posedge clk);#2;flushes++;
    @(negedge clk);flush=0;
    check_cleared();
    begin_session(8);complete_stream(0);

    // Real pending local write response, not a forced internal state. PCM
    // and the first multiply have retired; reset drops exactly this one ack.
    begin_session(9);load_to(257,0);stop_rsp=1;start_job();
    begin:wait_reset_owner
      integer guard;guard=0;
      while(!((|mvalid)&&dut.pending_q)) begin
        @(negedge clk);guard++;if(guard>100000) $fatal(1,"stream reset write owner missing");
      end
      #2;
      if(requests!=1||responses!=0||mul_requests!=1||mul_responses!=1||samples!=1||sample_responses!=1||
         launched!=1||retired!=0||frame_releases!=0||!w||bank!=0)
        $fatal(1,"stream reset exact owner boundary");
    end
    @(negedge clk);rst_n=0;reset_mem_drops++;
    repeat(2) @(posedge clk);#2;resets++;
    @(negedge clk);rst_n=1;stop_rsp=0;
    check_cleared();configure();begin_session(9);complete_stream(0);

    repeat(2) @(negedge clk);
    if(bad_expect) $fatal(1,"stream checker-negative corruption escaped detection");
    if(jobs!=4||begins!=7||starts!=8||bytes_checked!=16160||aborts!=1||bad_configs!=1||flushes!=1||resets!=1||last_holds!=4)
      $fatal(1,"stream scenario totals");
    if(successful_local!=4385420||successful_mul!=4539344||successful_samples!=193920||successful_pcm!=64000)
      $fatal(1,"stream successful job aggregate totals");
    if(total_pcm!=64771||total_requests!=4407837||total_responses!=4407836||reset_mem_drops!=1||
       total_mul!=4562523||total_mul_responses!=4562523||total_samples!=195588||total_sample_responses!=195588||
       total_dummies!=1||total_releases!=406) $fatal(1,"stream all-scenario transfer conservation");
    if(request_stalls==0||pcm_full_stalls==0||pcm_busy_accepts==0||future_stalls==0||future_targets!=3||begin_stalls==0||producer_delays==0)
      $fatal(1,"stream required bounded-backpressure coverage missing");
    if(busy||done||q||pv||bv||cmd||hq||(|mvalid)||sample_owned||dut.pending_q||dut.sample_pending_q||dut.mul_pending!=0||!dut.mul_idle)
      $fatal(1,"stream suite ended with pending ownership");
    $display("FE_LOCAL_STREAM_COVER seed=%0d local_stalls=%0d full_stalls=%0d pcm_busy=%0d future_stalls=%0d future_targets=3 begin_stalls=%0d producer_delays=%0d last_ack_holds=4",seed,request_stalls,pcm_full_stalls,pcm_busy_accepts,future_stalls,begin_stalls,producer_delays);
    $display("FE_LOCAL_STREAM_TOTAL pcm=64771 local_req=4407837 local_rsp=4407836 reset_drops=1 mul_req=4562523 mul_rsp=4562523 sample_req=195588 sample_rsp=195588 dummy=1 releases=406 pending=0");
    $display("FE_LOCAL_STREAM_PASS jobs=4 frames=404 bytes=16160 begins=7 starts=8 abort=1 bad_config=1 flush=1 reset=1 local=4385420 mul=4539344 samples=193920 pcm=64000 pending=0");
    $finish;
  end
  initial begin #1600000000;$fatal(1,"global stream testbench watchdog");end
endmodule
