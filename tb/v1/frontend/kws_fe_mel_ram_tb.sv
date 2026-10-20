`timescale 1ns/1ps
// Standalone Mel RAM boundary verification. Real energy MAC and synchronous
// SRAM services; immutable power/Mel/term fixtures, no forced datapath state.
module kws_fe_mel_ram_tb;
  logic clk=0;always #5 clk=~clk;
  logic rst_n=0,flush=0,abort_job=0,cmd=0,ready,busy,done,done_ready=0;
  logic [15:0] epoch=0,done_epoch;logic [6:0] frame=7,done_frame;
  logic [1:0] status;logic done_op;
  logic q,qr,qw,rv,rr,re;logic [1:0] space;logic [8:0] addr;
  logic [63:0] wdata,rdata;logic [39:0] tag,rtag;
  bit owner=0,stop_req=0,stop_rsp=0,inject_error=0,inject_tag=0,zero_input=0;
  bit priority_response=0,aligned_fault_pending=0;
  logic hq=0,hw=0,hr=0,hbank=0;logic [8:0] haddr;logic [63:0] hdata;
  logic mq,mw,mr,mv,ma,me,mbank;logic [8:0] maddr;
  logic [63:0] mdata,mrd;logic [39:0] mt,mrt;
  logic [1:0] bank_ready,bank_valid,bank_error;
  logic [63:0] bank_data[0:1];logic [39:0] bank_tag[0:1];
  logic [63:0] power_ref[0:65791],mel_ref[0:10239];
  logic [31:0] term_ref[0:492],counts[0:1],rng=1;
  integer seed=1,bad_expect=0,arg_found,ticks=0;
  integer requests=0,responses=0,writes=0,reads=0;
  integer total_requests=0,total_responses=0,total_reads=0,total_writes=0;
  integer starts=0,results=0,successes=0,aborts=0,errors=0,flushes=0,readbacks=0;
  integer ram_reads=0,ram_writes=0,ram_clears=0,ram_commits=0,last_commits=0;
  integer first_prefetches=0,next_prefetches=0,last_write_acks=0,zero_checks=0;
  integer req_stalls=0,rsp_stalls=0,write_cases=0,ack_cases=0,tail_cases=0,aligned_faults=0;
  integer x_guard_probes=0;
  integer boundary_hits[0:2][0:1];
  bit held=0;logic [115:0] held_payload;
  wire allow_req=!stop_req&&(rng[0]||rng[3]||ticks%8==0);
  wire allow_rsp=!stop_rsp&&(priority_response||rng[2]||rng[5]||ticks%8==0);
  kws_fe_power_mel dut(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.abort_i(abort_job),
    .cmd_valid_i(cmd),.cmd_ready_o(ready),.op_i(1'b1),.epoch_i(epoch),.frame_i(frame),
    .busy_o(busy),.done_valid_o(done),.done_ready_i(done_ready),.status_o(status),
    .epoch_o(done_epoch),.frame_o(done_frame),.op_o(done_op),
    .mem_req_valid_o(q),.mem_req_ready_i(qr),.mem_write_o(qw),.mem_space_o(space),
    .mem_addr_o(addr),.mem_wdata_o(wdata),.mem_tag_o(tag),.mem_rsp_valid_i(rv),
    .mem_rsp_ready_o(rr),.mem_rdata_i(rdata),.mem_tag_i(rtag),.mem_error_i(re),
    .mul_req_valid_o(),.mul_req_ready_i(1'b0),.mul_a_o(),.mul_b_o(),.mul_signed_o(),.mul_tag_o(),
    .mul_rsp_valid_i(1'b0),.mul_rsp_ready_o(),.mul_product_i(64'd0),.mul_tag_i(1'b0));
  assign mq=owner?q:hq;assign mw=owner?qw:hw;
  assign mbank=owner?(space==2):hbank;
  assign maddr=owner?addr:haddr;assign mdata=owner?wdata:hdata;
  assign mt=owner?tag:40'h55;assign ma=owner?rr:hr;
  assign mr=allow_req&&bank_ready[mbank];assign mv=allow_rsp&&(|bank_valid);
  assign mrd=bank_valid[1]?bank_data[1]:bank_data[0];
  assign mrt=bank_valid[1]?bank_tag[1]:bank_tag[0];
  assign me=bank_valid[1]?bank_error[1]:bank_error[0];
  assign qr=owner&&mr;assign rv=owner&&mv;assign rdata=mrd;
  assign rtag=mrt^(inject_tag?40'd1:40'd0);assign re=me||inject_error;
  for(genvar g=0;g<2;g++) begin: memories
    kws_fe_sram_sp #(.DATA_W(64),.ADDR_W(9),.DEPTH(g==0?257:40),.TAG_W(40)) mem(
      .clk_i(clk),.rst_ni(rst_n),.flush_i(flush),
      .req_valid_i(mq&&allow_req&&mbank==g),.req_ready_o(bank_ready[g]),
      .write_i(mw),.addr_i(maddr),.wdata_i(mdata),.tag_i(mt),
      .rsp_valid_o(bank_valid[g]),.rsp_ready_i(ma&&allow_rsp),
      .rdata_o(bank_data[g]),.error_o(bank_error[g]),.tag_o(bank_tag[g]));
  end
  always @(negedge clk) begin ticks++;rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};end
  always @(posedge clk) begin: passive_checks
    integer index,want_addr;bit want_write;logic [39:0] want_tag;logic [63:0] expected;
    if(!rst_n||flush) begin
      held=0;
      if(dut.accum_en) $fatal(1,"MEL RAM access during reset/flush");
    end else begin
      if((bank_valid&(bank_valid-2'd1))!=0) $fatal(1,"MEL RAM two SRAM responses");
      if(cmd&&ready) starts++;
      if(done&&done_ready) results++;
      if(dut.accum_en) begin
        if((^dut.accum_addr===1'bx)||dut.accum_addr>=40||abort_job||dut.cancel_q)
          $fatal(1,"MEL RAM address/cancel guard");
        if(dut.accum_write) begin
          ram_writes++;
          if(dut.state_q==1) begin
            if(dut.accum_addr!==dut.clear_q||dut.accum_wdata!==0) $fatal(1,"MEL RAM clear port");
            ram_clears++;
          end else if(dut.state_q==8) begin
            if(dut.accum_addr!==dut.band_q||dut.accum_wdata!==dut.result_q) $fatal(1,"MEL RAM commit port");
            ram_commits++;if(dut.index_q==492) last_commits++;
          end else $fatal(1,"MEL RAM write outside CLEAR/COMMIT");
        end else begin
          ram_reads++;
          case(dut.state_q)
            3:if(dut.accum_addr!==dut.band_q) $fatal(1,"MEL RAM MAC read port");
            11:begin
              if(dut.index_q!=492||dut.accum_addr!=0) $fatal(1,"MEL RAM first prefetch");
              first_prefetches++;
            end
            10:begin
              if(!rv||!rr||re||rtag!=tag||dut.out_q>=39||dut.accum_addr!==dut.out_q+6'd1)
                $fatal(1,"MEL RAM next prefetch guard");
              next_prefetches++;
            end
            default:$fatal(1,"MEL RAM read outside allowed state");
          endcase
        end
      end
      if(owner) begin
        if(held&&(!q||{qw,space,addr,wdata,tag}!==held_payload)) $fatal(1,"MEL RAM stalled request changed");
        held=q&&!qr;held_payload={qw,space,addr,wdata,tag};
        if(held) req_stalls++;
        if((|bank_valid)&&!allow_rsp) rsp_stalls++;
        if(q&&qr) begin
          if(requests!=responses) $fatal(1,"MEL RAM request before prior response");
          want_write=requests>=493;index=want_write?requests-493:requests;
          want_addr=want_write?index:integer'(term_ref[index][29:21]);
          want_tag={epoch,frame,1'b1,9'(index),want_write,6'b0};
          if(requests>=533||qw!==want_write||space!==(want_write?2'd2:2'd1)||
             addr!==9'(want_addr)||tag!==want_tag) $fatal(1,"MEL RAM request order/tag");
          if(qw) begin
            expected=zero_input?64'd0:mel_ref[18*40+addr];
            if(bad_expect!=0&&total_writes==0) expected=expected^64'd1;
            if(wdata!==expected) $fatal(1,"MEL RAM oracle mismatch band=%0d",addr);
            writes++;total_writes++;if(zero_input)zero_checks++;
          end else begin reads++;total_reads++;end
          requests++;total_requests++;
        end
        if(rv&&rr) begin
          if(aligned_fault_pending) begin
            if(dut.state_q!=10||!abort_job||dut.cancel_q||!(re||rtag!=tag))
              $fatal(1,"MEL RAM new fault/abort not same-edge");
            aligned_fault_pending<=0;aligned_faults++;
          end
          responses++;total_responses++;
          if(responses>requests) $fatal(1,"MEL RAM orphan SRAM response");
          if(dut.state_q==10&&dut.out_q==39) begin
            if(dut.accum_en) $fatal(1,"MEL RAM read past final band");
            last_write_acks++;
          end
        end
      end else held=0;
    end
  end
  task automatic host(input bit write_value,input bit select_mel,input integer address,
                      input logic [63:0] value,output logic [63:0] actual);
    integer guard;
    @(negedge clk);owner=0;hq=1;hw=write_value;hbank=select_mel;haddr=9'(address);hdata=value;hr=0;guard=0;
    do begin @(posedge clk);guard++;if(guard>100)$fatal(1,"MEL RAM host request timeout");end while(!mr);
    @(negedge clk);hq=0;hr=1;guard=0;
    do begin @(posedge clk);guard++;if(guard>100)$fatal(1,"MEL RAM host response timeout");end while(!mv);
    if(me||mrt!==40'h55) $fatal(1,"MEL RAM host response");
    actual=mrd;@(negedge clk);hr=0;
  endtask
  task automatic prepare(input bit zeros=0);
    logic [63:0] unused;
    @(negedge clk);owner=0;abort_job=0;stop_req=0;stop_rsp=0;inject_error=0;inject_tag=0;zero_input=zeros;
    priority_response=0;aligned_fault_pending=0;
    for(integer k=0;k<257;k++) host(1,0,k,zeros?64'd0:power_ref[18*257+k],unused);
    // Poison all output locations. Success must replace every band; no stale
    // previous result may make the final zero-input recovery appear correct.
    for(integer k=0;k<40;k++) host(1,1,k,64'hbadd00d0badd00d0,unused);
  endtask
  // Sub-cycle four-state check: restore the control before the next sampling
  // edge, so the normal stimulus/oracle/cycle and conservation counts do not
  // change. Unknown ABORT must never authorize a RAM access.
  task automatic probe_unknown_abort;
    abort_job=1'bx;#1;
    if(dut.accum_en!==1'b0||dut.accum_write!==1'b0) $fatal(1,"MEL RAM unknown abort enabled access");
    abort_job=0;#1;x_guard_probes++;
  endtask
  task automatic start_job;
    @(negedge clk);owner=1;epoch++;requests=0;responses=0;reads=0;writes=0;cmd=1;
    @(posedge clk);if(!ready) $fatal(1,"MEL RAM command not ready");
    @(negedge clk);cmd=0;probe_unknown_abort();
  endtask
  task automatic finish_job(input integer expected_status,input integer expected_writes);
    integer guard;logic [25:0] snapshot;logic [63:0] actual,expected;
    guard=0;
    while(!done)begin @(negedge clk);guard++;if(guard>30000)$fatal(1,"MEL RAM completion timeout");end
    if(status!==2'(expected_status)||done_epoch!==epoch||done_frame!==frame||done_op!==1||
       (|bank_valid)||requests!=responses||reads!=493||writes!=expected_writes)
      $fatal(1,"MEL RAM result/conservation status=%0d expected=%0d R=%0d W=%0d req=%0d rsp=%0d",status,expected_status,reads,writes,requests,responses);
    snapshot={status,done_epoch,done_frame,done_op};abort_job=1;cmd=1;
    repeat(4)begin
      @(negedge clk);
      if(!done||ready||q||{status,done_epoch,done_frame,done_op}!==snapshot) $fatal(1,"MEL RAM held result");
    end
    cmd=0;abort_job=0;done_ready=1;@(negedge clk);done_ready=0;
    inject_error=0;inject_tag=0;
    if(done||busy||(|bank_valid)) $fatal(1,"MEL RAM retirement pending");
    case(expected_status) 0:successes++;1:aborts++;2:errors++;default:$fatal(1,"MEL RAM unexpected test status");endcase
    if(expected_status==0) for(integer b=0;b<40;b++) begin
      host(0,1,b,0,actual);expected=zero_input?64'd0:mel_ref[18*40+b];
      if(actual!==expected)$fatal(1,"MEL RAM readback mismatch band=%0d",b);
      readbacks++;
    end
    @(negedge clk);owner=0;
  endtask
  task automatic recover(input bit zeros=0);
    prepare(zeros);start_job();finish_job(0,40);
  endtask
  task automatic reach(input integer target,input integer position);
    integer guard;
    guard=0;
    while(!(dut.state_q==target&&((target==8||target==11)?dut.index_q==position:dut.out_q==position))) begin
      @(negedge clk);guard++;if(guard>30000)$fatal(1,"MEL RAM target missing state=%0d index=%0d",target,position);
    end
  endtask
  task automatic tail_cancel(input integer target,input bit do_flush);
    prepare();start_job();reach(target,492);
    probe_unknown_abort();
    if(requests!=493||responses!=493||writes!=0) $fatal(1,"MEL RAM last-term boundary traffic");
    if(do_flush) begin
      flush=1;@(negedge clk);flush=0;
      repeat(4) begin @(negedge clk);if(done||q||busy||(|bank_valid))$fatal(1,"MEL RAM stale after flush");end
      flushes++;
    end else begin abort_job=1;finish_job(1,0);end
    tail_cases++;recover();
  endtask
  task automatic output_boundary(input integer band_index,input integer phase,input integer kind);
    integer b,target;
    b=band_index==0?0:band_index==1?38:39;target=phase==0?9:10;
    prepare();start_job();reach(target,b);
    if(phase==0)begin stop_req=1;write_cases++;end else begin stop_rsp=1;ack_cases++;end
    repeat(8) begin
      @(negedge clk);
      if(dut.state_q!=target||dut.out_q!=b||done) $fatal(1,"MEL RAM boundary did not hold");
    end
    // On WAIT_WRITE the new error/tag fault and new ABORT coincide with the
    // first accepted response. In WRITE, cancellation cannot withdraw the
    // already offered request; the subsequent fault still beats cancellation.
    abort_job=kind!=0;inject_error=kind==2;inject_tag=kind==3;
    priority_response=phase==1&&kind>=2;aligned_fault_pending=priority_response;
    stop_req=0;stop_rsp=0;
    if(kind==0)finish_job(0,40);else finish_job(kind==1?1:2,b+1);
    boundary_hits[band_index][phase]++;
    if(kind!=0)recover();
  endtask
  initial begin
    arg_found=$value$plusargs("SEED=%d",seed);arg_found=$value$plusargs("BAD_EXPECT=%d",bad_expect);
    if(seed<=0)$fatal(1,"MEL RAM invalid seed");rng=32'(seed);
    $readmemh("energy_counts.mem",counts);
    if(counts[0]!==232)$fatal(1,"MEL RAM invalid fixture count");
    $readmemh("power.mem",power_ref,0,232*257-1);$readmemh("mel.mem",mel_ref,0,232*40-1);
    $readmemh("mel_terms.mem",term_ref);
    if(term_ref[492][29:21]!==255||term_ref[492][20:15]!==39||term_ref[492][14:0]==0||
       power_ref[18*257+255]==0||mel_ref[18*40+39]==0)$fatal(1,"MEL RAM vacuous last contribution");
    for(integer b=0;b<3;b++)for(integer p=0;p<2;p++)boundary_hits[b][p]=0;
    repeat(4)@(negedge clk);rst_n=1;
    recover();
    tail_cancel(8,0);tail_cancel(8,1);tail_cancel(11,0);tail_cancel(11,1);
    for(integer b=0;b<3;b++)for(integer p=0;p<2;p++)for(integer kind=0;kind<4;kind++)
      output_boundary(b,p,kind);
    recover(1);
    for(integer b=0;b<3;b++)for(integer p=0;p<2;p++)
      if(boundary_hits[b][p]!=4)$fatal(1,"MEL RAM incomplete boundary matrix");
    if(starts!=52||results!=50||successes!=30||aborts!=8||errors!=12||flushes!=2||
       total_reads!=25636||total_writes!=1680||total_requests!=27316||total_responses!=27316||
       ram_reads!=27316||ram_writes!=27714||ram_clears!=2080||ram_commits!=25634||last_commits!=50||
       first_prefetches!=48||next_prefetches!=1632||last_write_acks!=36||zero_checks!=40||readbacks!=1200||
       write_cases!=12||ack_cases!=12||tail_cases!=4||aligned_faults!=6||aligned_fault_pending||req_stalls==0||rsp_stalls==0||
       x_guard_probes!=56||done||busy||q||(|bank_valid)||cmd||hq||hr)
      $fatal(1,"MEL RAM aggregate starts=%0d results=%0d success=%0d abort=%0d error=%0d flush=%0d reads=%0d writes=%0d ramR=%0d ramW=%0d commits=%0d",
        starts,results,successes,aborts,errors,flushes,total_reads,total_writes,ram_reads,ram_writes,ram_commits);
    $display("FE_MEL_RAM_COUNTS requests=27316 responses=27316 reads=25636 writes=1680 ram_reads=27316 ram_writes=27714 clears=2080 commits=25634 last_commits=50 pending=0");
    $display("FE_MEL_RAM_X_GUARD probes=56");
    $display("FE_MEL_RAM_BOUNDARIES tail=4 write=12 ack=12 aligned_faults=6 first_prefetch=48 next_prefetch=1632 last_ack=36 zero=40 readbacks=1200 req_stalls=%0d rsp_stalls=%0d",req_stalls,rsp_stalls);
    $display("FE_MEL_RAM_PASS starts=52 results=50 successes=30 aborts=8 errors=12 flushes=2 pending=0");
    $finish;
  end
  initial begin repeat(3000000)@(posedge clk);$fatal(1,"MEL RAM global timeout");end
endmodule
