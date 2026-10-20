`timescale 1ns/1ps
// Real STREAM_PCM local engine and SRAM services; diagnostic/control coverage,
// not a numerical FFT/log oracle and not an AXI/controller integration test.
// Only external illegal PCM loads cause faults. No force or private-state edits.
// The shared-mul sticky diagnostic is NOT injected by this suite.
module kws_fe_local_stream_fault_tb;
  logic clk=0;always #5 clk=~clk;
  logic rst_n=0,flush=0,abort_job=0;
  logic cv=0,cr,ce;logic [2:0] ci=0;logic [127:0] cd=0,program_mem[0:4];
  logic pv=0,pr,pe,pc;logic [13:0] paddr=0;logic [15:0] pdata=0;
  logic bv=0,br;logic [10:0] free_slots;logic primed,service_fault;
  logic cmd=0,ready,busy,done,dr=0,feature_valid;
  logic [1:0] status;logic [15:0] out_epoch;logic [8:0] retired;
  logic q,qr,w,rv,rr;logic [2:0] bank;logic [11:0] addr;logic [63:0] data,rd;
  logic [47:0] tag,rt;logic err;
  logic [4:0] mready,mvalid,merror;logic [63:0] mdata[0:4];logic [47:0] mtag[0:4];
  logic [7:0] feature_data;
  logic [31:0] rng;integer seed=1,bad_expect=0,bad_drain=0,ticks=0;
  integer begins=0,starts=0,normal_loads=0,illegal_loads=0,releases=0;
  integer local_req=0,local_rsp=0,mul_req=0,mul_rsp=0,sample_req=0,sample_rsp=0,dummies=0;
  integer op_local=0,op_local_rsp=0,op_mul=0,op_mul_rsp=0,op_samples=0,op_sample_rsp=0,op_dummies=0,op_releases=0;
  integer loaded=0,floor=0,case_id=0,stalls=0,held_done=0,begin_blocks=0;
  logic sample_owned=0,sample_dummy=0;logic [31:0] sample_tag=0;
  logic req_held=0,sample_held=0,pcm_held=0,begin_held=0;
  logic [127:0] saved_req;logic [54:0] saved_sample;logic [29:0] saved_pcm;
  bit quiet_watch=0;
  wire permit_req=rng[0]||rng[3]||ticks%8==0;

  kws_fe_local_top #(.STREAM_PCM(1'b1)) dut(
    .clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.abort_i(abort_job),
    .cfg_valid_i(cv),.cfg_ready_o(cr),.cfg_index_i(ci),.cfg_data_i(cd),.cfg_error_o(ce),
    .pcm_valid_i(pv),.pcm_ready_o(pr),.pcm_addr_i(paddr),.pcm_data_i(pdata),.pcm_error_o(pe),.pcm_complete_o(pc),
    .stream_begin_valid_i(bv),.stream_begin_ready_o(br),.stream_begin_epoch_i(16'h4567),.stream_discard_i(1'b0),
    .pcm_raw_free_o(free_slots),.stream_primed_o(primed),.stream_service_fault_o(service_fault),
    .cmd_valid_i(cmd),.cmd_ready_o(ready),.epoch_i(16'h4567),.descriptor_count_i(4'd5),
    .frame_count_i(8'd101),.multiplier_i(32'd1233805362),.shift_i(6'd47),
    .busy_o(busy),.done_valid_o(done),.done_ready_i(dr),.status_o(status),.epoch_o(out_epoch),
    .retired_o(retired),.feature_valid_o(feature_valid),
    .mem_req_valid_o(q),.mem_req_ready_i(qr),.mem_write_o(w),.mem_bank_o(bank),.mem_addr_o(addr),
    .mem_wdata_o(data),.mem_tag_o(tag),.mem_rsp_valid_i(rv),.mem_rsp_ready_o(rr),
    .mem_rdata_i(rd),.mem_tag_i(rt),.mem_error_i(err));

  assign qr=permit_req&&mready[bank];assign rv=|mvalid;
  assign rd=mvalid[4]?mdata[4]:mvalid[3]?mdata[3]:mvalid[2]?mdata[2]:mvalid[1]?mdata[1]:mdata[0];
  assign rt=mvalid[4]?mtag[4]:mvalid[3]?mtag[3]:mvalid[2]?mtag[2]:mvalid[1]?mtag[1]:mtag[0];
  assign err=mvalid[4]?merror[4]:mvalid[3]?merror[3]:mvalid[2]?merror[2]:mvalid[1]?merror[1]:merror[0];
  for(genvar g=0;g<4;g++) begin:banks
    kws_fe_sram_sp #(.ADDR_W(12),.DEPTH(g==2?257:g==3?40:512),.TAG_W(48)) mem(
      .clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.req_valid_i(q&&permit_req&&bank==g),.req_ready_o(mready[g]),
      .write_i(w),.addr_i(addr),.wdata_i(data),.tag_i(tag),.rsp_valid_o(mvalid[g]),.rsp_ready_i(rr),
      .rdata_o(mdata[g]),.error_o(merror[g]),.tag_o(mtag[g]));
  end
  kws_fe_sram_sp #(.DATA_W(8),.ADDR_W(12),.DEPTH(4040),.TAG_W(48)) features(
    .clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.req_valid_i(q&&permit_req&&bank==4),.req_ready_o(mready[4]),
    .write_i(w),.addr_i(addr),.wdata_i(data[7:0]),.tag_i(tag),.rsp_valid_o(mvalid[4]),.rsp_ready_i(rr),
    .rdata_o(feature_data),.error_o(merror[4]),.tag_o(mtag[4]));
  assign mdata[4]={56'b0,feature_data};

  always @(negedge clk) begin ticks++;rng<={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};end
  function automatic integer reflected(input integer frame,input integer index);
    integer j;
    begin j=160*frame-256+index;reflected=j<0?-j:j>=16000?31998-j:j;end
  endfunction

  // Event counts are independent handshake observations. The only allowed
  // future responses follow the actual diagnostic/host-close event below.
  always @(posedge clk) begin:observe
    integer expected_index;
    if(!rst_n||flush) begin
      sample_owned=0;req_held=0;sample_held=0;pcm_held=0;begin_held=0;loaded=0;floor=0;
    end else begin
      if(dut.mul_error) $fatal(1,"local fault suite unexpectedly caused shared-mul diagnostic");
      if((mvalid&(mvalid-5'd1))!=0) $fatal(1,"local fault multiple SRAM owners");
      if(req_held&&(!q||{w,bank,addr,data,tag}!==saved_req)) $fatal(1,"local fault held request changed");
      if(sample_held&&(!dut.sq||{dut.pcm_addr,dut.coeff_addr,dut.st}!==saved_sample))
        $fatal(1,"local fault future request changed");
      if(pcm_held&&(!pv||{paddr,pdata}!==saved_pcm)) $fatal(1,"local fault PCM offer changed");
      if(begin_held&&!bv) $fatal(1,"local fault BEGIN offer withdrawn");
      req_held=q&&!qr;saved_req={w,bank,addr,data,tag};
      sample_held=dut.sq&&!dut.sr;saved_sample={dut.pcm_addr,dut.coeff_addr,dut.st};
      pcm_held=pv&&!pr;saved_pcm={paddr,pdata};begin_held=bv&&!br;
      if(req_held) stalls++;
      if(begin_held) begin_blocks++;
      if(bv&&br) begin
        if(busy||dut.pending_q||dut.sample_pending_q||!dut.mul_idle||dut.mul_pending!=0||pv||dut.sq)
          $fatal(1,"local fault BEGIN bypassed ownership");
        begins++;loaded=0;floor=0;
      end
      if(cmd&&ready) starts++;
      if(pv&&pr) begin
        if(paddr!=loaded) illegal_loads++;
        else begin
          if(service_fault||abort_job||pdata!==16'b0) $fatal(1,"local fault unexpected normal load disposition");
          normal_loads++;loaded++;
        end
      end
      if(quiet_watch&&(q||(|dut.mul_qv)||dut.window_op.rne_in_valid))
        $fatal(1,"local fault cleanup generated new arithmetic or local traffic");
      if(dut.sv!==sample_owned) $fatal(1,"local fault sample ownership mismatch");
      if(dut.sq&&dut.sr) begin
        if(sample_owned||dut.opcode!=1||dut.coeff_addr>=480||
           dut.st!=={16'h4567,dut.frame,dut.coeff_addr}) $fatal(1,"local fault sample request identity");
        expected_index=op_samples<480?op_samples:op_samples-480;
        if(dut.coeff_addr!==9'(expected_index)||dut.pcm_addr!==14'(reflected(dut.frame,expected_index)))
          $fatal(1,"local fault independent reflected address mismatch");
        sample_owned=1;sample_tag=dut.st;sample_dummy=dut.pcm_addr>=loaded;
        if(sample_dummy) begin
          if(!quiet_watch||!(dut.operator_abort&&dut.g_stream_pcm.ring.close_now))
            $fatal(1,"local fault dummy without visible close and cancellation");
          dummies++;op_dummies++;
        end
        sample_req++;op_samples++;
      end
      if(dut.sv&&dut.sa) begin
        if(!sample_owned||dut.srt!==sample_tag||dut.se!==0||dut.pcm_data!==16'b0||(^dut.coeff_data)===1'bx)
          $fatal(1,"local fault sample payload/tag/error mismatch");
        if(sample_dummy) begin
          if(dut.coeff_data!==0||!dut.operator_abort) $fatal(1,"local fault dummy escaped abort protection");
          // Negative perturbs only the independent expected PCM bit, after
          // the response identity and real cancellation guards were checked.
          if(bad_drain&&case_id==3&&dut.pcm_data!==(16'b0^16'd1))
            $fatal(1,"FE_LOCAL_STREAM_FAULT_CHECKER_FAIL BAD_DRAIN case=3 frame=1 index=353 pcm=257");
        end
        sample_owned=0;sample_rsp++;op_sample_rsp++;
      end
      if(q&&qr) begin
        if(local_req!=local_rsp||bank>4||tag[47:40]!=={5'b0,dut.opcode})
          $fatal(1,"local fault local request identity/conservation");
        local_req++;op_local++;
      end
      if(rv&&rr) begin
        if(err||rt!==dut.pending_tag_q) $fatal(1,"local fault unexpected SRAM response error");
        local_rsp++;op_local_rsp++;
        if(local_rsp>local_req) $fatal(1,"local fault orphan SRAM response");
      end
      if((dut.mul_qv&dut.mul_qr)!=0) begin mul_req++;op_mul++;end
      if((dut.mul_rv&dut.mul_rr)!=0) begin mul_rsp++;op_mul_rsp++;end
      if(dut.g_stream_pcm.release_valid) begin
        if(dut.frame!==0||floor!=0||loaded!=257||dut.sq||dut.sv||sample_owned)
          $fatal(1,"local fault unexpected release boundary");
        // Frame0 releases no old samples: next frame still requires address0.
        releases++;op_releases++;
      end
      if(sample_req!=sample_rsp+integer'(sample_owned)||local_rsp>local_req||mul_rsp>mul_req)
        $fatal(1,"local fault transfer conservation");
    end
    #1;
    if(free_slots!==11'(1024-loaded+floor)) $fatal(1,"local fault independent credit mismatch");
    if(primed!==(loaded>=257)||pc||feature_valid) $fatal(1,"local fault publication/primed mismatch");
  end

  task automatic configure;
    begin
      for(integer i=0;i<5;i++) begin
        @(negedge clk);cv=1;ci=3'(i);cd=program_mem[i];
        @(posedge clk);if(cr!==1) $fatal(1,"local fault config not ready");#2;
        if(ce) $fatal(1,"local fault canonical config rejected");
        @(negedge clk);cv=0;
      end
    end
  endtask
  task automatic check_begin_cleared;
    begin
      if(service_fault||pe||primed||pc||feature_valid||loaded||free_slots!=1024||busy||done||dut.mul_error)
        $fatal(1,"local fault same-epoch begin failed to clear old ring generation");
    end
  endtask
  task automatic new_begin;
    begin
      @(negedge clk);bv=1;
      @(posedge clk);if(br!==1) $fatal(1,"local fault begin unexpectedly blocked");#2;
      @(negedge clk);bv=0;check_begin_cleared();
    end
  endtask
  task automatic load_257;
    begin
      for(integer n=0;n<257;n++) begin
        @(negedge clk);pv=1;paddr=14'(n);pdata=0;
        @(posedge clk);if(pr!==1) $fatal(1,"local fault initial load stalled");#2;
        if(pe||service_fault) $fatal(1,"local fault legal load diagnosed");
        @(negedge clk);pv=0;
      end
      if(!primed||loaded!=257||free_slots!=767) $fatal(1,"local fault priming boundary");
    end
  endtask
  task automatic clear_op_counts;
    begin op_local=0;op_local_rsp=0;op_mul=0;op_mul_rsp=0;op_samples=0;op_sample_rsp=0;op_dummies=0;op_releases=0;end
  endtask
  task automatic start_core;
    begin
      @(negedge clk);clear_op_counts();cmd=1;
      @(posedge clk);if(ready!==1) $fatal(1,"local fault START not ready");#2;
      @(negedge clk);cmd=0;
    end
  endtask
  task automatic wait_future;
    integer guard;
    begin
      guard=0;
      while((dut.sq&&!dut.sr&&dut.frame==1&&dut.pcm_addr==257&&dut.coeff_addr==353)!==1'b1) begin
        @(negedge clk);guard++;if(guard>1000000) $fatal(1,"local fault natural future timeout");
      end
      #2;
      if(op_local!=11208||op_local_rsp!=11208||op_mul!=11589||op_mul_rsp!=11589||
         op_samples!=833||op_sample_rsp!=833||retired!=5||op_releases!=1||sample_owned||
         dut.pending_q||dut.sample_pending_q||dut.mul_pending!=0||!dut.mul_idle||(|mvalid))
        $fatal(1,"local fault natural future exact boundary");
      repeat(4) begin @(posedge clk);if(dut.sr!==0||service_fault) $fatal(1,"local fault future fabricated response");#2;end
    end
  endtask
  task automatic inject_bad_load(input integer bad_address,input bit with_start);
    begin
      @(negedge clk);pv=1;paddr=14'(bad_address);pdata=16'hfedc;
      if(with_start) begin clear_op_counts();cmd=1;quiet_watch=1;end
      @(posedge clk);
      if(pr!==1||(with_start&&ready!==1)) $fatal(1,"local fault bad load/START failed acceptance");
      #2;
      if(pe!==1||service_fault!==1) $fatal(1,"local fault illegal load not diagnosed");
      @(negedge clk);pv=0;cmd=0;
    end
  endtask
  task automatic finish_core(input integer code,input integer expected_retired,input bit rebegin);
    integer guard,expected_code;logic [26:0] saved_done;
    begin
      guard=0;
      while(done!==1'b1) begin @(negedge clk);guard++;if(guard>10000) $fatal(1,"local fault cleanup timeout");end
      #2;
      if(out_epoch!==16'h4567||retired!==9'(expected_retired)||feature_valid||
         local_req!=local_rsp||mul_req!=mul_rsp||sample_req!=sample_rsp||sample_owned||
         dut.pending_q||dut.sample_pending_q||dut.mul_pending!=0||!dut.mul_idle||(|mvalid)||q||dut.sq)
        $fatal(1,"local fault result bypassed identity/ownership");
      expected_code=code;
      if(bad_expect&&case_id==3) expected_code=1;
      if(status!==2'(expected_code)) begin
        if(bad_expect&&case_id==3&&code==2&&status===2&&expected_code==1)
          $fatal(1,"FE_LOCAL_STREAM_FAULT_CHECKER_FAIL BAD_EXPECT case=3 expected_status=1 actual_status=2");
        $fatal(1,"local fault incorrect status case=%0d expected=%0d actual=%0d",case_id,expected_code,status);
      end
      saved_done={status,out_epoch,retired};
      @(negedge clk);if(rebegin) bv=1;
      repeat(4) begin
        @(posedge clk);if(!done||!busy||ready||br||{status,out_epoch,retired}!==saved_done)
          $fatal(1,"local fault held result/BEGIN ownership changed");
        #2;held_done++;
      end
      @(negedge clk);dr=1;
      @(posedge clk);#2;
      @(negedge clk);dr=0;abort_job=0;quiet_watch=0;
      if(done||busy) $fatal(1,"local fault result ACK did not release local owner");
      if(rebegin) begin
        @(posedge clk);if(br!==1) $fatal(1,"local fault held BEGIN did not release after ACK");#2;
        @(negedge clk);bv=0;check_begin_cleared();
      end
    end
  endtask

  initial begin
    if($value$plusargs("SEED=%d",seed)) begin end
    if($value$plusargs("BAD_EXPECT=%d",bad_expect)) begin end
    if($value$plusargs("BAD_DRAIN=%d",bad_drain)) begin end
    if((bad_expect!=0&&bad_expect!=1)||(bad_drain!=0&&bad_drain!=1)||(bad_expect&&bad_drain))
      $fatal(1,"local fault invalid checker selector");
    rng=32'(seed);if(rng==0) rng=1;
    $readmemh("program.mem",program_mem);
    for(integer n=0;n<5;n++) if((^program_mem[n])===1'bx) $fatal(1,"local fault missing program fixture");
    repeat(3) @(negedge clk);rst_n=1;configure();

    case_id=1;new_begin();inject_bad_load(1,0);
    repeat(8) begin
      @(posedge clk);
      if(!service_fault||busy||done||q||dut.sq||(|dut.mul_qv)||loaded||free_slots!=1024)
        $fatal(1,"local fault pre-START diagnostic invented work/result");
      #2;
    end
    $display("FE_LOCAL_STREAM_FAULT_CASE id=1 prestart=1 illegal_load=1 synthetic_done=0");

    case_id=2;new_begin();load_257();inject_bad_load(258,1);finish_core(2,0,1);
    if(op_samples!=1||op_sample_rsp!=1||op_dummies!=0||op_local||op_mul||op_releases)
      $fatal(1,"local fault START-race exact conservation");
    $display("FE_LOCAL_STREAM_FAULT_CASE id=2 start_race=1 status=2 samples=1 dummy=0 local=0 mul=0 retired=0 pending=0");

    case_id=3;load_257();start_core();wait_future();
    @(negedge clk);quiet_watch=1;
    inject_bad_load(258,0);finish_core(2,5,1);
    if(op_local!=11208||op_local_rsp!=11208||op_mul!=11589||op_mul_rsp!=11589||
       op_samples!=834||op_sample_rsp!=834||op_dummies!=1||op_releases!=1)
      $fatal(1,"local fault future-diagnostic exact conservation");
    $display("FE_LOCAL_STREAM_FAULT_CASE id=3 future_fault=1 status=2 local=11208 mul=11589 samples=834 dummy=1 retired=5 releases=1 pending=0");

    case_id=4;load_257();start_core();wait_future();
    @(negedge clk);quiet_watch=1;abort_job=1;
    finish_core(1,5,0);
    if(service_fault||op_local!=11208||op_local_rsp!=11208||op_mul!=11589||op_mul_rsp!=11589||
       op_samples!=834||op_sample_rsp!=834||op_dummies!=1||op_releases!=1)
      $fatal(1,"local fault same-epoch recovery exact conservation");
    $display("FE_LOCAL_STREAM_FAULT_CASE id=4 recovery=1 status=1 local=11208 mul=11589 samples=834 dummy=1 retired=5 releases=1 pending=0");

    if(bad_expect||bad_drain) $fatal(1,"local fault checker corruption escaped detection");
    if(begins!=4||starts!=3||normal_loads!=771||illegal_loads!=3||local_req!=22416||local_rsp!=22416||
       mul_req!=23178||mul_rsp!=23178||sample_req!=1669||sample_rsp!=1669||dummies!=2||releases!=2||
       held_done!=12||begin_blocks<8||stalls==0||busy||done||q||pv||bv||cmd||sample_owned||(|mvalid)||
       dut.pending_q||dut.sample_pending_q||dut.mul_pending!=0||!dut.mul_idle)
      $fatal(1,"local fault final matrix/conservation mismatch");
    $display("FE_LOCAL_STREAM_FAULT_COVER seed=%0d request_stalls=%0d begin_blocks=%0d held_done=12",seed,stalls,begin_blocks);
    $display("FE_LOCAL_STREAM_FAULT_PASS cases=4 begins=4 starts=3 normal_loads=771 illegal_loads=3 local_req=22416 local_rsp=22416 mul_req=23178 mul_rsp=23178 sample_req=1669 sample_rsp=1669 dummy=2 releases=2 pending=0");
    $finish;
  end
  initial begin #30000000;$fatal(1,"local fault global testbench watchdog");end
endmodule
