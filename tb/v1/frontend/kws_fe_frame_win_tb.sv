`timescale 1ns/1ps
module kws_fe_frame_win_tb;
  logic clk=0;always #5 clk=~clk;
  logic rst_n=0,flush=0,abort_req=0,cmd=0,cmd_ready,busy,done,done_ready=0;
  logic [15:0] epoch=0,epoch_out;logic [6:0] frame=0,frame_out;logic [1:0] status;
  logic srq,srr,srv,srp,svraw,srraw;
  logic [13:0] paddr;logic [8:0] caddr;logic [31:0] stag,stagr;
  logic [15:0] pcm,coeff;logic serr;
  logic load_v=0,load_r,load_err;logic [13:0] load_a;logic [15:0] load_d;
  logic wq,wr,wv,wp,wvraw,wrraw;
  logic [8:0] wa;logic [63:0] wd,read_data;logic [31:0] wt,wtr;logic werr;
  logic inspect=0,inspect_v=0,inspect_ready;logic [8:0] inspect_addr;
  logic [31:0] rng=1;
  logic [3:0] permit=15;
  integer seed=1,stalls=1,which=0,reads=0,writes=0,acks=0;
  integer frames_ok=0,abort_cases=0,flush_cases=0,error_cases=0,readbacks=0;
  integer next_cancel_checks=0,next_cancel_recoveries=0;
  integer total_reads=0,total_writes=0,total_acks=0;
  integer fault=0;bit checking=0;
  logic [15:0] pcm_fixture[0:191999],reflect_fixture[0:48479],ham_fixture[0:479];
  logic [63:0] expected[0:620543];logic [31:0] counts[0:2];
  string fixture;
  logic prev_sr=0,prev_wq=0,prev_done=0;
  logic [54:0] held_sr;logic [104:0] held_wq;logic [24:0] held_done;
  function automatic [8:0] reverse9(input integer k);
    for(integer i=0;i<9;i++) reverse9[i]=(k>>(8-i))&1;
  endfunction
kws_fe_frame_win dut(
    .clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.abort_i(abort_req),.cmd_valid_i(cmd),.cmd_ready_o(cmd_ready),
    .epoch_i(epoch),.frame_i(frame),.busy_o(busy),.done_valid_o(done),.done_ready_i(done_ready),
    .status_o(status),.epoch_o(epoch_out),.frame_o(frame_out),
    .sample_req_valid_o(srq),.sample_req_ready_i(srr),.pcm_addr_o(paddr),.coeff_addr_o(caddr),.sample_tag_o(stag),
    .sample_rsp_valid_i(srv),.sample_rsp_ready_o(srp),.pcm_i(pcm),.coeff_i(coeff),
    .sample_tag_i(stagr ^ (fault==2 ? 32'd1:32'd0)),.sample_error_i(serr || fault==1),
    .write_req_valid_o(wq),.write_req_ready_i(wr),.write_addr_o(wa),.write_data_o(wd),.write_tag_o(wt),
    .write_rsp_valid_i(wv),.write_rsp_ready_o(wp),.write_tag_i(wtr ^ (fault==4 ? 32'd1:32'd0)),.write_error_i(werr || fault==3),
    .mul_req_valid_o(),.mul_req_ready_i(1'b0),.mul_a_o(),.mul_b_o(),.mul_signed_o(),.mul_tag_o(),
    .mul_rsp_valid_i(1'b0),.mul_rsp_ready_o(),.mul_product_i(64'd0),.mul_tag_i('0));
  assign srr=srraw&&permit[0];assign srv=svraw&&permit[1];
  kws_fe_sample_store samples(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.locked_i(busy),
    .load_valid_i(load_v),.load_ready_o(load_r),.load_addr_i(load_a),.load_data_i(load_d),.load_error_o(load_err),
    .req_valid_i(srq&&permit[0]),.req_ready_o(srraw),.pcm_addr_i(paddr),.coeff_addr_i(caddr),.tag_i(stag),
    .rsp_valid_o(svraw),.rsp_ready_i(srp&&permit[1]),.pcm_o(pcm),.coeff_o(coeff),.tag_o(stagr),.error_o(serr));
  assign wr=wrraw&&permit[2]&&!inspect;assign wv=wvraw&&permit[3]&&!inspect;
  assign inspect_ready=wrraw&&inspect;
  kws_fe_sram_sp workspace(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),
    .req_valid_i(inspect?inspect_v:(wq&&permit[2])),.req_ready_o(wrraw),.write_i(!inspect),
    .addr_i(inspect?inspect_addr:wa),.wdata_i(wd),.tag_i(inspect?32'h12345678:wt),
    .rsp_valid_o(wvraw),.rsp_ready_i(inspect?1'b1:(wp&&permit[3])),.rdata_o(read_data),.error_o(werr),.tag_o(wtr));
  always @(negedge clk) begin
    rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};
    permit=stalls ? (rng[3:0]|rng[7:4]) : 4'hf;
  end
  always @(posedge clk) begin
    if(!rst_n||flush) begin prev_sr=0;prev_wq=0;prev_done=0; end
    else begin
      if(prev_sr && (!srq || {paddr,caddr,stag}!==held_sr)) $fatal(1,"sample stalled request changed");
      if(prev_wq && (!wq || {wa,wd,wt}!==held_wq)) $fatal(1,"write stalled request changed");
      if(prev_done && (!done || {epoch_out,frame_out,status}!==held_done)) $fatal(1,"completion changed while held");
      prev_sr=srq&&!srr;held_sr={paddr,caddr,stag};prev_wq=wq&&!wr;held_wq={wa,wd,wt};
      prev_done=done&&!done_ready;held_done={epoch_out,frame_out,status};
      if(busy&&load_r) $fatal(1,"PCM ownership was not locked");
      if(checking) begin
        if(srq&&srr) begin
          if(reads>=480 || paddr!==reflect_fixture[frame*480+reads][13:0] || caddr!==reads[8:0] || stag!=={epoch,frame,reads[8:0]})
            $fatal(1,"reflect/tag mismatch frame=%0d k=%0d addr=%0d",frame,reads,paddr);
          reads++;total_reads++;
        end
        if(srv&&srp && fault==0) begin
          if(coeff!==ham_fixture[stagr[8:0]] || pcm!==pcm_fixture[which*16000+reflect_fixture[frame*480+stagr[8:0]]])
            $fatal(1,"sample memory/ROM mismatch");
        end
        if(wq&&wr) begin
          if(writes>=512 || wa!==reverse9(writes) || wt!=={epoch,frame,writes[8:0]} || wd!==expected[(which*101+frame)*512+writes])
            $fatal(1,"window oracle mismatch wave=%0d frame=%0d k=%0d got=%h expected=%h",which,frame,writes,wd,expected[(which*101+frame)*512+writes]);
          writes++;total_writes++;
        end
        if(wv&&wp) begin acks++;total_acks++; end
      end
    end
  end
  task automatic load_wave(input integer n);
    begin
      which=n;
      for(integer i=0;i<16000;i++) begin
        @(negedge clk);load_v=1;load_a=i;load_d=pcm_fixture[n*16000+i];
        @(posedge clk);if(!load_r) $fatal(1,"unexpected PCM load stall");
      end
      @(negedge clk);load_v=0;if(load_err) $fatal(1,"PCM load error");
    end
  endtask
  task automatic start_frame(input integer f);
    begin
      @(negedge clk);frame=f;epoch++;reads=0;writes=0;acks=0;checking=1;cmd=1;
      @(posedge clk);if(!cmd_ready) $fatal(1,"start not ready");
      @(negedge clk);cmd=0;
    end
  endtask
  task automatic finish_frame(input integer expected_status,input bit readback);
    integer guard;
    begin
      guard=0;
      while(!done) begin @(negedge clk);guard++;if(guard>30000) $fatal(1,"frame timeout");end
      if(status!==expected_status[1:0] || epoch_out!==epoch || frame_out!==frame) $fatal(1,"bad completion");
      if(expected_status==0 && (reads!=480||writes!=512||acks!=512)) $fatal(1,"frame conservation");
      if(expected_status==3 && (reads!=0||writes!=0)) $fatal(1,"bad frame touched memory");
      if(svraw||wvraw||dut.mul_out_valid||dut.rne_out_valid) $fatal(1,"completion with pending response");
      // Hold completion, attempt late abort and busy START: result must be immutable.
      abort_req=1;cmd=1;repeat(4) @(negedge clk);abort_req=0;cmd=0;
      if(readback) begin
        inspect=1;
        for(integer k=0;k<512;k++) begin
          @(negedge clk);inspect_v=1;inspect_addr=reverse9(k);
          @(posedge clk);if(!inspect_ready) $fatal(1,"workspace not idle");
          @(negedge clk);inspect_v=0;
          @(posedge clk);
          if(!wvraw||werr||read_data!==expected[(which*101+frame)*512+k]) $fatal(1,"workspace readback mismatch");
          readbacks++;
        end
        @(negedge clk);inspect=0;
      end
      @(negedge clk);done_ready=1;@(negedge clk);done_ready=0;checking=0;
      if(busy) $fatal(1,"retirement did not release owner");
      if(expected_status==0) frames_ok++;
    end
  endtask
  task automatic cancel_at_padding_next(input integer target_index);
    integer guard,expected_writes,nonzero_words;
    logic target_hit;
    logic [24:0] snapshot;
    logic [13:0] saved_pcm_addr;
    begin
      // The original matrix leaves wave 11 loaded. Prove that the recovery
      // oracle is not all zero; do not reload/reset between cancel and recovery.
      if(which!=11||fault!=0||checking||rst_n!==1'b1||flush!==1'b0)
        $fatal(1,"FRAME NEXT cancel precondition");
      nonzero_words=0;
      for(integer k=0;k<512;k++) begin
        if((^expected[(which*101)*512+k])===1'bx)
          $fatal(1,"FRAME NEXT unloaded recovery oracle");
        if(expected[(which*101)*512+k]!=64'd0) nonzero_words++;
      end
      if(nonzero_words==0) $fatal(1,"FRAME NEXT vacuous recovery oracle");
      case(target_index)
        479,480,510,511:begin end
        default:$fatal(1,"FRAME NEXT invalid target");
      endcase
      expected_writes=target_index+1;
      start_frame(100);guard=0;
      // Use an explicitly sampled predicate and a separate hit assertion.
      // NEXT_SAMPLE is state 9: the previous write response has retired.
      target_hit=(dut.state_q===4'd9)&&(dut.index_q===9'(target_index));
      while(target_hit!==1'b1) begin
        @(negedge clk);guard++;
        if(guard>30000) $fatal(1,"FRAME NEXT target timeout index=%0d",target_index);
        target_hit=(dut.state_q===4'd9)&&(dut.index_q===9'(target_index));
      end
      if(dut.state_q!==4'd9||dut.index_q!==9'(target_index)||done!==1'b0||busy!==1'b1||
         reads!=480||writes!=expected_writes||acks!=expected_writes||
         srq!==1'b0||wq!==1'b0||svraw!==1'b0||wvraw!==1'b0||
         dut.mul_out_valid!==1'b0||dut.rne_out_valid!==1'b0)
        $fatal(1,"FRAME NEXT target/alignment index=%0d reads=%0d writes=%0d acks=%0d",target_index,reads,writes,acks);
      saved_pcm_addr=paddr;abort_req=1;
      // Exactly one rising edge observes ABORT. Sample after its NBA updates
      // at the next falling edge, not in the DUT's active scheduling region.
      @(negedge clk);
      if(done!==1'b1||status!==2'd1||epoch_out!==epoch||frame_out!==frame||
         dut.state_q!==4'd10||dut.index_q!==9'(target_index)||paddr!==saved_pcm_addr||
         reads!=480||writes!=expected_writes||acks!=expected_writes||
         srq!==1'b0||wq!==1'b0||svraw!==1'b0||wvraw!==1'b0||
         dut.mul_in_valid!==1'b0||dut.rne_in_valid!==1'b0||
         dut.mul_out_valid!==1'b0||dut.rne_out_valid!==1'b0)
        $fatal(1,"FRAME NEXT cancellation issued work index=%0d",target_index);
      snapshot={status,epoch_out,frame_out};abort_req=0;cmd=1;
      repeat(4) begin
        @(negedge clk);
        if(rst_n!==1'b1||flush!==1'b0||done!==1'b1||cmd_ready!==1'b0||
           {status,epoch_out,frame_out}!==snapshot||
           dut.index_q!==9'(target_index)||paddr!==saved_pcm_addr||
           reads!=480||writes!=expected_writes||acks!=expected_writes||
           srq!==1'b0||wq!==1'b0||svraw!==1'b0||wvraw!==1'b0||
           dut.mul_in_valid!==1'b0||dut.rne_in_valid!==1'b0||
           dut.mul_out_valid!==1'b0||dut.rne_out_valid!==1'b0)
          $fatal(1,"FRAME NEXT held cancellation changed index=%0d",target_index);
      end
      cmd=0;finish_frame(1,0);
      if(reads!=480||writes!=expected_writes||acks!=expected_writes||srq!==1'b0||wq!==1'b0)
        $fatal(1,"FRAME NEXT retirement traffic index=%0d",target_index);
      abort_cases++;next_cancel_checks++;
      start_frame(0);finish_frame(0,0);next_cancel_recoveries++;
      $display("FE_FRAME_NEXT_CANCEL_CASE index=%0d reads=480 writes=%0d acks=%0d recovery_frame=0 recovery_reads=480 recovery_writes=512 recovery_acks=512",
        target_index,expected_writes,expected_writes);
    end
  endtask
  initial begin
    if($value$plusargs("SEED=%d",seed)) begin end
    if($value$plusargs("STALLS=%d",stalls)) begin end
    rng=seed;
    $readmemh("counts.mem",counts);
    if(counts[0]!==32'd12) $fatal(1,"fixture geometry/unloaded counts");
    $readmemh("pcm.mem",pcm_fixture);$readmemh("window.mem",expected);
    $readmemh("reflect.mem",reflect_fixture);$readmemh("hamming.mem",ham_fixture);
    repeat(3) @(negedge clk);rst_n=1;
    // Loader bounds and reset/flush do not require clearing the data arrays.
    @(negedge clk);load_v=1;load_a=16000;load_d=0;
    @(negedge clk);load_v=0;if(!load_err) $fatal(1,"invalid load address accepted");
    for(integer n=0;n<12;n++) begin
      load_wave(n);
      for(integer f=0;f<101;f++) begin start_frame(f);finish_frame(0,f==0||f==50||f==100);end
      $display("FE_FRAME_PROGRESS wave=%0d frames=%0d",n,frames_ok);
    end
    // Soft abort at every non-idle processing state, no reset before recovery.
    for(integer state_id=1;state_id<=9;state_id++) begin
      start_frame(100);
      while(dut.state_q!=state_id) @(negedge clk);
      abort_req=1;@(negedge clk);abort_req=0;finish_frame(1,0);abort_cases++;
      start_frame(0);finish_frame(0,0);
    end
    // Common-domain flush cancels all local owners, including SRAM responses.
    for(integer state_id=1;state_id<=9;state_id++) begin
      start_frame(50);while(dut.state_q!=state_id) @(negedge clk);
      flush=1;checking=0;@(negedge clk);flush=0;
      repeat(5) begin @(negedge clk);if(done||busy||svraw||wvraw) $fatal(1,"stale owner after flush");end
      flush_cases++;start_frame(100);finish_frame(0,0);
    end
    // Common reset while waiting on arithmetic, then reuse unchanged loaded PCM.
    start_frame(50);while(dut.state_q!=4) @(negedge clk);
    rst_n=0;checking=0;@(negedge clk);rst_n=1;
    start_frame(50);finish_frame(0,1);
    for(integer code=1;code<=4;code++) begin
      fault=code;start_frame(0);finish_frame(2,0);fault=0;error_cases++;
      start_frame(100);finish_frame(0,0);
    end
    start_frame(101);finish_frame(3,0);error_cases++;
    if(frames_ok!=1235||abort_cases!=9||flush_cases!=9||error_cases!=5) $fatal(1,"missing original scenario");
    // Append these cases so the original matrix keeps its seeded stall history.
    begin: next_cancel_matrix
      integer before_reads,before_writes,before_acks;
      before_reads=total_reads;before_writes=total_writes;before_acks=total_acks;
      cancel_at_padding_next(479);
      cancel_at_padding_next(480);
      cancel_at_padding_next(510);
      cancel_at_padding_next(511);
      if(total_reads-before_reads!=3840||total_writes-before_writes!=4032||total_acks-before_acks!=4032)
        $fatal(1,"FRAME NEXT aggregate traffic");
    end
    if(frames_ok!=1239||abort_cases!=13||flush_cases!=9||error_cases!=5||readbacks!=18944||
       next_cancel_checks!=4||next_cancel_recoveries!=4||svraw!==1'b0||wvraw!==1'b0||
       dut.mul_out_valid!==1'b0||dut.rne_out_valid!==1'b0)
      $fatal(1,"missing FRAME NEXT scenario");
    $display("FE_FRAME_NEXT_CANCEL checks=4 recoveries=4 pending=0");
    $display("FE_FRAME_PASS frames=%0d abort=%0d flush=%0d errors=%0d readbacks=%0d reads=%0d writes=%0d acks=%0d pending=0",frames_ok,abort_cases,flush_cases,error_cases,readbacks,total_reads,total_writes,total_acks);
    $finish;
  end
  initial begin #500000000; $fatal(1,"frame watchdog");end
endmodule
