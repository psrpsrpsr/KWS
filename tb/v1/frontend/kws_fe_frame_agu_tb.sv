`timescale 1ns/1ps
// Address/control unit verification: real window FSM/multiply/RNE, zero PCM,
// mock tagged sample/write endpoints. Not a replacement for numeric FE tests.
// The oracle uses the original mathematical reflection, not DUT state/AGU logic.
module kws_fe_frame_agu_tb;
  logic clk=0;always #5 clk=~clk;
  logic rst_n=0,flush=0,abort_req=0,cmd=0,cmd_ready,busy,done,done_ready=0;
  logic [15:0] epoch=0,done_epoch,job_epoch;
  logic [6:0] frame=0,done_frame;
  logic [1:0] status;
  logic sq,sr,sv,sa,wq,wr,wv,wa;
  logic [13:0] pcm_addr;
  logic [8:0] coeff_addr,write_addr;
  logic [31:0] sample_tag,sample_reply_tag,write_tag,write_reply_tag;
  logic [63:0] write_data;
  logic sample_pending=0,write_pending=0;
  integer sample_delay=0,write_delay=0;
  logic [31:0] rng;
  bit stop_sample=0,stop_write=0,sweep=0;
  integer seed=1,bad_expect=0,job_frame=0;
  integer reads=0,read_acks=0,writes=0,write_acks=0;
  integer total_reads=0,total_read_acks=0,total_writes=0,total_write_acks=0;
  integer cancelled_reads=0,cancelled_writes=0,good=0,invalid=0,aborts=0,flushes=0,recoveries=0;
  integer sweep_frames=0,sweep_addresses=0,padding_transitions=0,frame_ends=0;
  integer sample_stalls=0,write_stalls=0;
  logic [3:0] turns=0;
  bit shold=0,whold=0;
  logic [54:0] sample_saved;
  logic [118:0] write_saved;

  assign sr=rst_n&&!flush&&!sample_pending&&!stop_sample&&(rng[0]||rng[2]);
  assign wr=rst_n&&!flush&&!write_pending&&!stop_write&&(rng[1]||rng[3]);
  assign sv=rst_n&&!flush&&sample_pending&&sample_delay==0;
  assign wv=rst_n&&!flush&&write_pending&&write_delay==0;
  kws_fe_frame_win dut(
    .clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.abort_i(abort_req),
    .cmd_valid_i(cmd),.cmd_ready_o(cmd_ready),.epoch_i(epoch),.frame_i(frame),.busy_o(busy),
    .done_valid_o(done),.done_ready_i(done_ready),.status_o(status),.epoch_o(done_epoch),.frame_o(done_frame),
    .sample_req_valid_o(sq),.sample_req_ready_i(sr),.pcm_addr_o(pcm_addr),.coeff_addr_o(coeff_addr),.sample_tag_o(sample_tag),
    .sample_rsp_valid_i(sv),.sample_rsp_ready_o(sa),.pcm_i(16'd0),.coeff_i(16'd32767),
    .sample_tag_i(sample_reply_tag),.sample_error_i(1'b0),
    .write_req_valid_o(wq),.write_req_ready_i(wr),.write_addr_o(write_addr),.write_data_o(write_data),.write_tag_o(write_tag),
    .write_rsp_valid_i(wv),.write_rsp_ready_o(wa),.write_tag_i(write_reply_tag),.write_error_i(1'b0),
    .mul_req_valid_o(),.mul_req_ready_i(1'b0),.mul_a_o(),.mul_b_o(),.mul_signed_o(),.mul_tag_o(),
    .mul_rsp_valid_i(1'b0),.mul_rsp_ready_o(),.mul_product_i(64'd0),.mul_tag_i(32'd0)
  );

  function automatic integer reflect(input integer f,index);
    integer j;
    begin j=f*160-256+index;reflect=j<0?-j:(j>=16000?31998-j:j);end
  endfunction
  function automatic [8:0] reversed(input integer index);
    logic [8:0] x;
    begin x=9'(index);for(integer k=0;k<9;k++) reversed[k]=x[8-k];end
  endfunction
  always @(negedge clk) rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};
  // Endpoints acknowledge only requests they have accepted. Common flush
  // removes both endpoint response owners along with the DUT owner.
  always @(posedge clk) begin
    if(!rst_n||flush) begin sample_pending<=0;write_pending<=0;sample_delay<=0;write_delay<=0;end
    else begin
      if(sample_pending&&sample_delay>0) sample_delay<=sample_delay-1;
      if(write_pending&&write_delay>0) write_delay<=write_delay-1;
      if(sv&&sa) sample_pending<=0;
      if(wv&&wa) write_pending<=0;
      if(sq&&sr) begin sample_pending<=1;sample_reply_tag<=sample_tag;sample_delay<=1+integer'(rng[5:4]);end
      if(wq&&wr) begin write_pending<=1;write_reply_tag<=write_tag;write_delay<=1+integer'(rng[7:6]);end
    end
  end
  always @(posedge clk) begin: score
    integer expected_address;
    if(!rst_n||flush) begin
      if(sample_pending) cancelled_reads++;
      if(write_pending) cancelled_writes++;
      shold=0;whold=0;
    end else begin
      if(shold&&(!sq||{pcm_addr,coeff_addr,sample_tag}!==sample_saved)) $fatal(1,"FE_AGU stalled sample address changed");
      if(whold&&(!wq||{pcm_addr,write_addr,write_data,write_tag}!==write_saved)) $fatal(1,"FE_AGU stalled write address changed");
      shold=sq&&!sr;sample_saved={pcm_addr,coeff_addr,sample_tag};if(shold) sample_stalls++;
      whold=wq&&!wr;write_saved={pcm_addr,write_addr,write_data,write_tag};if(whold) write_stalls++;
      if(sq&&sr) begin
        expected_address=reflect(job_frame,reads);
        if(bad_expect!=0&&total_reads==0) expected_address^=1;
        if(job_frame>100||reads>=480||pcm_addr!==14'(expected_address)||coeff_addr!==9'(reads)||
           sample_tag!=={job_epoch,7'(job_frame),9'(reads)})
          $fatal(1,"FE_AGU address oracle mismatch frame=%0d index=%0d got=%0d expected=%0d",job_frame,reads,pcm_addr,expected_address);
        reads++;total_reads++;
      end
      if(sv&&sa) begin read_acks++;total_read_acks++;end
      if(wq&&wr) begin
        expected_address=reflect(job_frame,writes);
        if(job_frame>100||writes>=512||pcm_addr!==14'(expected_address)||write_addr!==reversed(writes)||
           write_data!==64'd0||write_tag!=={job_epoch,7'(job_frame),9'(writes)})
          $fatal(1,"FE_AGU write/padding oracle mismatch frame=%0d index=%0d got=%0d expected=%0d",job_frame,writes,pcm_addr,expected_address);
        if(sweep) begin
          sweep_addresses++;
          if(writes==480) padding_transitions++;
          if(writes==511) frame_ends++;
          if(job_frame==0&&writes==257) turns[0]=1;
          if(job_frame==1&&writes==97) turns[1]=1;
          if(job_frame==99&&writes==416) turns[2]=1;
          if(job_frame==100&&writes==256) turns[3]=1;
        end
        writes++;total_writes++;
      end
      if(wv&&wa) begin write_acks++;total_write_acks++;end
      if(read_acks>reads||write_acks>writes) $fatal(1,"FE_AGU orphan endpoint response");
      if(done&&(sample_pending||write_pending||dut.mul_out_valid||dut.rne_out_valid))
        $fatal(1,"FE_AGU completed before endpoint/arithmetic drain");
    end
  end

  task automatic start_frame(input integer which);
    begin
      @(negedge clk);
      if(busy||sample_pending||write_pending) $fatal(1,"FE_AGU start before drain");
      job_frame=which;frame=7'(which);epoch++;job_epoch=epoch;
      reads=0;read_acks=0;writes=0;write_acks=0;cmd=1;
      @(posedge clk);if(!cmd_ready) $fatal(1,"FE_AGU command not accepted");
      @(negedge clk);cmd=0;frame=127;epoch=~job_epoch;
    end
  endtask
  task automatic finish_frame(input integer expected_status);
    integer guard;logic [24:0] saved;
    begin
      guard=0;while(!done) begin @(negedge clk);guard++;if(guard>30000) $fatal(1,"FE_AGU frame timeout");end
      if(status!==2'(expected_status)||done_epoch!==job_epoch||done_frame!==7'(job_frame)||
         reads!=read_acks||writes!=write_acks||sample_pending||write_pending)
        $fatal(1,"FE_AGU frame completion mismatch");
      if(expected_status==0) begin
        if(reads!=480||writes!=512) $fatal(1,"FE_AGU frame geometry mismatch");
        good++;if(sweep) sweep_frames++;
      end
      if(expected_status==3) begin
        if(reads!=0||writes!=0) $fatal(1,"FE_AGU invalid frame issued traffic");invalid++;
      end
      saved={status,done_epoch,done_frame};abort_req=1;
      repeat(3) begin @(negedge clk);if(!done||{status,done_epoch,done_frame}!==saved) $fatal(1,"FE_AGU held result changed");end
      abort_req=0;done_ready=1;@(negedge clk);done_ready=0;
      if(busy||done) $fatal(1,"FE_AGU result did not retire");
    end
  endtask
  task automatic recover(input integer which);
    begin start_frame(which);finish_frame(0);recoveries++;end
  endtask
  task automatic abort_at_request(input integer which,index,input bit write_target);
    integer guard;
    logic target_hit;
    logic [8:0] target_index;
    begin
      start_frame(which);guard=0;target_index=9'(index);
      // Sample a scalar, four-state-safe predicate. XSim 2021.1 skipped the
      // original directly nested ternary/comparison while with predicate=0;
      // explicit target sampling plus the independent assertion below keeps
      // the requested cancellation boundary (and exact counts) mandatory.
      if(write_target) target_hit=(wq===1'b1)&&(write_tag[8:0]===target_index);
      else target_hit=(sq===1'b1)&&(coeff_addr===target_index);
      while(target_hit!==1'b1) begin
        @(negedge clk);guard++;if(guard>25000) $fatal(1,"FE_AGU abort target missing");
        if(write_target) target_hit=(wq===1'b1)&&(write_tag[8:0]===target_index);
        else target_hit=(sq===1'b1)&&(coeff_addr===target_index);
      end
      if(write_target) begin
        if(wq!==1'b1||write_tag[8:0]!==9'(index)) $fatal(1,"FE_AGU write abort target not hit");
      end else if(sq!==1'b1||coeff_addr!==9'(index)||sample_tag[8:0]!==9'(index))
        $fatal(1,"FE_AGU sample abort target not hit");
      $display("FE_AGU_ABORT_TARGET frame=%0d index=%0d write=%0d wait_cycles=%0d reads=%0d writes=%0d",which,index,write_target,guard,reads,writes);
      if(write_target) stop_write=1;else stop_sample=1;
      abort_req=1;repeat(4) @(negedge clk);abort_req=0;stop_sample=0;stop_write=0;
      finish_frame(1);aborts++;
      if((write_target&&(reads!=480||writes!=481))||(!write_target&&(reads!=257||writes!=256)))
        $fatal(1,"FE_AGU cancelled request accounting mismatch which=%0d index=%0d write_target=%0d job_frame=%0d frame_input=%0d reads=%0d writes=%0d read_acks=%0d write_acks=%0d status=%0d dut_state=%0d dut_index=%0d",
          which,index,write_target,job_frame,frame,reads,writes,read_acks,write_acks,status,dut.state_q,dut.index_q);
      recover(which);
    end
  endtask
  task automatic flush_pending(input integer which,index,input bit write_target);
    integer guard;
    logic target_hit;
    logic [8:0] target_index;
    begin
      start_frame(which);guard=0;target_index=9'(index);
      if(write_target) target_hit=(write_pending===1'b1)&&(write_reply_tag[8:0]===target_index);
      else target_hit=(sample_pending===1'b1)&&(sample_reply_tag[8:0]===target_index);
      while(target_hit!==1'b1) begin
        @(negedge clk);guard++;if(guard>25000) $fatal(1,"FE_AGU flush target missing");
        if(write_target) target_hit=(write_pending===1'b1)&&(write_reply_tag[8:0]===target_index);
        else target_hit=(sample_pending===1'b1)&&(sample_reply_tag[8:0]===target_index);
      end
      if(write_target) begin
        if(write_pending!==1'b1||write_reply_tag[8:0]!==9'(index)) $fatal(1,"FE_AGU write flush target not hit");
      end else if(sample_pending!==1'b1||sample_reply_tag[8:0]!==9'(index))
        $fatal(1,"FE_AGU sample flush target not hit");
      $display("FE_AGU_FLUSH_TARGET frame=%0d index=%0d write=%0d wait_cycles=%0d reads=%0d writes=%0d",which,index,write_target,guard,reads,writes);
      flush=1;@(negedge clk);flush=0;flushes++;
      repeat(5) @(negedge clk);
      if(busy||done||sq||wq||sample_pending||write_pending) $fatal(1,"FE_AGU stale after common flush");
      recover(which);
    end
  endtask

  initial begin
    if($value$plusargs("SEED=%d",seed)) begin end
    if($value$plusargs("BAD_EXPECT=%d",bad_expect)) begin end
    rng=seed==0?32'd1:32'(seed);
    repeat(3) @(negedge clk);rst_n=1;sweep=1;
    for(integer f=0;f<=100;f++) begin start_frame(f);finish_frame(0);end
    sweep=0;
    for(integer f=101;f<=127;f++) begin start_frame(f);finish_frame(3);end
    abort_at_request(0,256,0);
    abort_at_request(100,480,1);
    flush_pending(1,96,0);
    flush_pending(99,511,1);
    if(sweep_frames!=101||sweep_addresses!=51712||turns!=15||padding_transitions!=101||frame_ends!=101||
       good!=105||invalid!=27||aborts!=2||flushes!=2||recoveries!=4||
       total_reads!=51714||total_read_acks!=51713||total_writes!=55105||total_write_acks!=55104||
       cancelled_reads!=1||cancelled_writes!=1||sample_stalls==0||write_stalls==0||sample_pending||write_pending)
      $fatal(1,"FE_AGU incomplete matrix good=%0d invalid=%0d reads=%0d read_ack=%0d writes=%0d write_ack=%0d cancelled=%0d/%0d",
        good,invalid,total_reads,total_read_acks,total_writes,total_write_acks,cancelled_reads,cancelled_writes);
    $display("FE_FRAME_AGU_PASS sweep_frames=101 sweep_addresses=51712 invalid=27 turns=4 padding=101 last=101 good=105 abort=2 flush=2 recovery=4 reads=51714 read_acks=51713 writes=55105 write_acks=55104 cancelled_reads=1 cancelled_writes=1 pending=0");
    $display("FE_FRAME_AGU_COVER sample_stalls=%0d write_stalls=%0d scope=zero_pcm_real_arithmetic_mock_endpoints",sample_stalls,write_stalls);
    $finish;
  end
  initial begin #50000000;$fatal(1,"FE_AGU TB watchdog");end
endmodule
