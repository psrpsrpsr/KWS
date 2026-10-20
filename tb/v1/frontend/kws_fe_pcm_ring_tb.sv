`timescale 1ns/1ps
// Standalone, bounded-memory PCM ring unit bench; no UVM and no waveform dump.
// Run from a directory containing authenticated FE base-fixture hamming.mem.
// +BAD_EXPECT=1 / +EARLY_OVERWRITE=1 corrupt ONLY the independent TB shadow:
// those checker-negative runs must fail, never produce FE_PCM_RING_PASS.
// No numerical FE/AXI evidence is claimed by this storage-service unit test.
module kws_fe_pcm_ring_tb;
  logic clk=0;always #5 clk=~clk;
  logic rst_n=0,flush=0,locked=0;
  logic begin_v=0,begin_r;logic [15:0] begin_epoch=16'h4567;
  logic close_req=0,discard=0,release_v=0;logic [6:0] release_frame=0;
  logic [10:0] raw_free;logic primed,complete,protocol_error;
  logic load_v=0,load_r,load_error;logic [13:0] load_addr=0;logic [15:0] load_data=0;
  logic req_v=0,req_r,rsp_v,rsp_r=0;
  logic [13:0] pcm_addr=0;logic [8:0] coeff_addr=0;
  logic [31:0] req_tag=0,rsp_tag;logic [15:0] pcm_data,coeff_data;logic rsp_error;
  logic [15:0] hamming[0:479];
  logic [15:0] shadow[0:1][0:15999];
  integer generation_select=0,sb_generation=0;
  integer seed=1,random_holds=0,random_hold_cycles=0,release_no_bypass=0,release_loaded_no_bypass=0;
  logic [31:0] random_state;
  integer bad_expect=0,early_overwrite=0;
  logic bad_expect_armed=0,early_overwrite_armed=0;
  integer cycles=0,begins=0,normal_loads=0,discard_loads=0,illegal_loads=0;
  integer requests=0,real_reads=0,dummy_reads=0,error_reads=0,acks=0,flushed=0;
  integer releases=0,bad_releases=0,ignored_releases=0,normal_jobs=0;
  integer full_stall_checks=0,future_wait_checks=0,arbitration_checks=0;
  integer begin_block_checks=0,close_priority_checks=0,reuse_checks=0;
  integer flush_checks=0,reset_checks=0;
  integer sb_loaded=0,sb_floor=0,sb_release=0;
  logic sb_active=0,sb_close=0,sb_discard=0,sb_protocol=0,sb_pending=0;
  logic [15:0] sb_epoch=0,expected_pcm=0,expected_coeff=0;
  logic [31:0] expected_tag=0;logic expected_error=0;
  logic expected_begin,expected_req,expected_load,read_bad,load_bad,real_grant;
  logic stop_now,begin_fire,req_fire,load_fire,ack_fire,load_error_next;
  logic prev_req_wait=0,prev_load_wait=0,prev_begin_wait=0;
  logic [54:0] held_request;logic [29:0] held_load;logic [15:0] held_begin;
  integer next_floor;

  kws_fe_pcm_ring dut(
    .clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.locked_i(locked),
    .begin_valid_i(begin_v),.begin_ready_o(begin_r),.begin_epoch_i(begin_epoch),
    .close_i(close_req),.discard_i(discard),.release_valid_i(release_v),
    .release_frame_i(release_frame),.raw_free_o(raw_free),.primed_o(primed),
    .complete_o(complete),.protocol_error_o(protocol_error),
    .load_valid_i(load_v),.load_ready_o(load_r),.load_addr_i(load_addr),
    .load_data_i(load_data),.load_error_o(load_error),
    .req_valid_i(req_v),.req_ready_o(req_r),.pcm_addr_i(pcm_addr),
    .coeff_addr_i(coeff_addr),.tag_i(req_tag),.rsp_valid_o(rsp_v),
    .rsp_ready_i(rsp_r),.pcm_o(pcm_data),.coeff_o(coeff_data),
    .tag_o(rsp_tag),.error_o(rsp_error));

  function automatic [15:0] pattern(input integer gen,input integer address);
    logic [31:0] mixed;
    begin
      mixed=(32'(address)*32'h00006255)^(32'(gen)*32'h00003147)^32'h0000a53c;
      pattern=mixed[15:0];
    end
  endfunction
  function automatic integer next_hold;
    begin
      random_state=random_state^(random_state<<13);
      random_state=random_state^(random_state>>17);
      random_state=random_state^(random_state<<5);
      next_hold=integer'(random_state[1:0]);
      if(next_hold!=0) random_holds++;
      random_hold_cycles+=next_hold;
    end
  endfunction
  function automatic integer reflect_address(input integer frame,input integer index);
    integer j;
    begin
      j=160*frame-256+index;
      if(j<0) reflect_address=-j;
      else if(j>=16000) reflect_address=31998-j;
      else reflect_address=j;
    end
  endfunction
  // Independent suffix-use oracle: minimum address in the NEXT window,
  // rather than copying the DUT's affine release-floor implementation.
  function automatic integer floor_after(input integer frame);
    integer result,a;
    begin
      result=16000;
      if(frame<100) begin
        for(integer n=0;n<480;n++) begin
          a=reflect_address(frame+1,n);
          if(a<result) result=a;
        end
      end
      floor_after=result;
    end
  endfunction
  function automatic [15:0] oracle_pcm(input integer address);
    if(sb_generation<2) oracle_pcm=shadow[sb_generation][address];
    else oracle_pcm=pattern(sb_generation,address);
  endfunction
  task automatic check_payload;
    begin
      if(rsp_tag!==expected_tag||pcm_data!==expected_pcm||
         coeff_data!==expected_coeff||rsp_error!==expected_error) begin
        // A negative must fail at its deliberately corrupted PCM oracle,
        // never relabel an unrelated tag/coeff/error/response failure.
        if(bad_expect&&bad_expect_armed&&sb_generation==0&&
           expected_tag===32'h45670000&&rsp_tag===expected_tag&&
           expected_coeff===hamming[0]&&coeff_data===expected_coeff&&
           expected_error===0&&rsp_error===0&&
           expected_pcm===(pattern(0,256)^16'h0001)&&pcm_data===pattern(0,256))
          $fatal(1,"FE_PCM_RING_CHECKER_FAIL BAD_EXPECT tag=%h pcm=%h expected=%h",rsp_tag,pcm_data,expected_pcm);
        if(early_overwrite&&early_overwrite_armed&&sb_generation==0&&
           expected_tag===32'h45670400&&rsp_tag===expected_tag&&
           expected_coeff===hamming[0]&&coeff_data===expected_coeff&&
           expected_error===0&&rsp_error===0&&
           expected_pcm===pattern(0,1088)&&pcm_data===pattern(0,64))
          $fatal(1,"FE_PCM_RING_CHECKER_FAIL EARLY_OVERWRITE tag=%h pcm=%h expected=%h",rsp_tag,pcm_data,expected_pcm);
        $fatal(1,"ring response mismatch tag=%h/%h pcm=%h/%h coeff=%h/%h error=%b/%b",
          rsp_tag,expected_tag,pcm_data,expected_pcm,coeff_data,expected_coeff,rsp_error,expected_error);
      end
    end
  endtask

  // Handshake sampling is pre-NBA. Registered outputs are checked one ns
  // later; tasks observe at +2ns. No driver writes on the sampling edge.
  always @(posedge clk) begin
    cycles++;
    if(cycles>2000000) $fatal(1,"ring TB progress timeout (testbench only)");
    if(!rst_n||flush) begin
      if(sb_pending) flushed++;
      sb_active=0;sb_close=0;sb_discard=0;sb_protocol=0;sb_pending=0;
      sb_loaded=0;sb_floor=0;sb_release=0;sb_epoch=0;
      prev_req_wait=0;prev_load_wait=0;prev_begin_wait=0;
      load_error_next=0;
      #1;
      if(rsp_v!==0||load_r!==0||req_r!==0||begin_r!==0)
        $fatal(1,"reset/flush did not suppress interfaces");
    end else begin
      if(prev_req_wait&&(!req_v||{pcm_addr,coeff_addr,req_tag}!==held_request))
        $fatal(1,"TB withdrew/changed a displayed sample request");
      if(prev_load_wait&&(!load_v||{load_addr,load_data}!==held_load))
        $fatal(1,"TB withdrew/changed a displayed PCM lane");
      if(prev_begin_wait&&(!begin_v||begin_epoch!==held_begin))
        $fatal(1,"TB withdrew/changed a displayed begin request");
      prev_req_wait=req_v&&!req_r;held_request={pcm_addr,coeff_addr,req_tag};
      prev_load_wait=load_v&&!load_r;held_load={load_addr,load_data};
      prev_begin_wait=begin_v&&!begin_r;held_begin=begin_epoch;
      if(rsp_v!==sb_pending) $fatal(1,"response ownership/latency mismatch");
      if(sb_pending) check_payload();
      expected_begin=!locked&&!sb_pending&&!load_v&&!req_v;
      if(begin_r!==expected_begin) $fatal(1,"begin barrier mismatch");
      stop_now=sb_close||close_req||sb_discard||discard;
      read_bad=pcm_addr>=16000||coeff_addr>=480||req_tag[31:16]!=sb_epoch||pcm_addr<sb_floor;
      expected_req=sb_active&&!sb_pending&&(read_bad||pcm_addr<sb_loaded||sb_close||close_req);
      real_grant=req_v&&expected_req&&!read_bad&&pcm_addr<sb_loaded;
      load_bad=load_addr>=16000||(!stop_now&&load_addr!=sb_loaded);
      expected_load=sb_active&&(load_bad||stop_now||((sb_loaded-sb_floor)<1024&&!real_grant));
      if(req_v&&req_r!==expected_req) $fatal(1,"sample ready/arbitration mismatch addr=%0d",pcm_addr);
      if(load_v&&load_r!==expected_load) $fatal(1,"loader ready/arbitration mismatch addr=%0d",load_addr);
      begin_fire=begin_v&&begin_r;req_fire=req_v&&req_r;
      load_fire=load_v&&load_r;ack_fire=rsp_v&&rsp_r;
      load_error_next=0;
      if(begin_fire) begin
        if(req_fire||load_fire||sb_pending) $fatal(1,"begin overlapped ownership");
        begins++;sb_generation=generation_select;sb_epoch=begin_epoch;
        sb_active=1;sb_close=0;sb_discard=0;sb_protocol=0;
        sb_loaded=0;sb_floor=0;sb_release=0;
      end else begin
        // Release is classified from the OLD loaded/response state. A held
        // response being ACKed now is still a release conflict this edge.
        if(release_v) begin
          if(stop_now) ignored_releases++;
          else begin
            next_floor=release_frame<=100?floor_after(release_frame):16001;
            if(!sb_active||release_frame>100||release_frame!=sb_release||
               next_floor>sb_loaded||sb_pending||req_v) begin
              bad_releases++;sb_protocol=1;
            end else begin
              releases++;sb_floor=next_floor;sb_release++;
            end
          end
        end
        if(ack_fire) begin acks++;sb_pending=0;end
        if(req_fire) begin
          if(sb_pending) $fatal(1,"second sample response owner");
          requests++;sb_pending=1;expected_tag=req_tag;
          if(read_bad) begin
            error_reads++;expected_pcm=0;expected_coeff=0;expected_error=1;sb_protocol=1;
          end else if(pcm_addr>=sb_loaded) begin
            dummy_reads++;expected_pcm=0;expected_coeff=0;expected_error=0;
            if(!(sb_close||close_req)) $fatal(1,"future request accepted without close");
          end else begin
            real_reads++;expected_pcm=oracle_pcm(pcm_addr);expected_coeff=hamming[coeff_addr];expected_error=0;
          end
        end
        if(load_fire) begin
          if(load_bad) begin illegal_loads++;load_error_next=1;sb_protocol=1;end
          else if(stop_now) discard_loads++;
          else begin
            if(real_grant) $fatal(1,"two real accesses to one PCM RAM port");
            normal_loads++;sb_loaded++;
          end
        end
        if(close_req) sb_close=1;
        if(discard) sb_discard=1;
      end
      #1;
      if(rsp_v!==sb_pending) $fatal(1,"response register mismatch");
      if(sb_pending) check_payload();
    end
    if(load_error!==load_error_next) $fatal(1,"load_error not a one-edge illegal-load pulse");
    if(protocol_error!==sb_protocol) $fatal(1,"sticky protocol diagnostic mismatch");
    if(raw_free!==11'(1024-(sb_loaded-sb_floor))) $fatal(1,"raw_free mismatch");
    if(primed!==(sb_active&&sb_loaded>=257)||complete!==(sb_active&&sb_loaded==16000))
      $fatal(1,"primed/complete must reflect normal stores, not discard count");
    // The only white-box observations; never force/rewrite DUT state or RAM.
    if(dut.loaded_end_q!==14'(sb_loaded)||dut.retain_floor_q!==14'(sb_floor)||
       dut.release_count_q!==8'(sb_release)) $fatal(1,"ring metadata mismatch");
    if(sb_floor<0||sb_floor>sb_loaded||sb_loaded>16000||sb_loaded-sb_floor>1024)
      $fatal(1,"shadow live-range invariant");
    if(requests!=acks+flushed+integer'(sb_pending)) $fatal(1,"response conservation");
    if(requests!=real_reads+dummy_reads+error_reads) $fatal(1,"response class conservation");
  end

  task automatic begin_session(input integer generation,input logic [15:0] epoch);
    begin
      @(negedge clk);locked=0;close_req=0;discard=0;release_v=0;
      begin_v=1;begin_epoch=epoch;generation_select=generation;
      @(posedge clk);if(begin_r!==1) $fatal(1,"new session unexpectedly blocked");
      #2;
      @(negedge clk);begin_v=0;locked=1;
    end
  endtask
  task automatic load_one(input integer address,input logic [15:0] value);
    integer guard;logic accepted;
    begin
      @(negedge clk);load_v=1;load_addr=14'(address);load_data=value;guard=0;accepted=0;
      while(!accepted) begin
        @(posedge clk);accepted=load_r;#2;guard++;
        if(guard>32) $fatal(1,"unexpected loader timeout addr=%0d",address);
      end
      @(negedge clk);load_v=0;
    end
  endtask
  task automatic load_to(input integer limit);
    begin
      while(sb_loaded<limit) load_one(sb_loaded,pattern(sb_generation,sb_loaded));
    end
  endtask
  task automatic issue_read(input integer address,input integer coefficient,input logic [31:0] tag);
    integer guard;logic accepted;
    begin
      @(negedge clk);req_v=1;pcm_addr=14'(address);coeff_addr=9'(coefficient);req_tag=tag;guard=0;accepted=0;
      while(!accepted) begin
        @(posedge clk);accepted=req_r;#2;guard++;
        if(guard>32) $fatal(1,"unexpected read timeout addr=%0d",address);
      end
      @(negedge clk);req_v=0;
    end
  endtask
  task automatic ack_response;
    begin
      if(rsp_v!==1) $fatal(1,"ACK helper found no response");
      @(negedge clk);rsp_r=1;
      @(posedge clk);#2;
      @(negedge clk);rsp_r=0;
    end
  endtask
  task automatic read_one(input integer address,input integer coefficient,input logic [31:0] tag,input integer hold_cycles);
    begin
      issue_read(address,coefficient,tag);
      repeat(hold_cycles) @(negedge clk);
      ack_response();
    end
  endtask
  task automatic release_one(input integer frame);
    begin
      @(negedge clk);release_v=1;release_frame=7'(frame);
      @(posedge clk);#2;
      @(negedge clk);release_v=0;
    end
  endtask
  task automatic future_then_load(input integer address);
    begin
      if(address!=sb_loaded) $fatal(1,"future test setup");
      @(negedge clk);req_v=1;pcm_addr=14'(address);coeff_addr=3;req_tag={sb_epoch,16'h0103};
      repeat(3) begin
        @(posedge clk);if(req_r!==0) $fatal(1,"future data exposed before normal store");#2;
        future_wait_checks++;
      end
      @(negedge clk);load_v=1;load_addr=14'(address);load_data=pattern(sb_generation,address);
      @(posedge clk);
      if(req_r!==0||load_r!==1) $fatal(1,"future request blocked producer or used same-edge forwarding");
      #2;arbitration_checks++;
      @(negedge clk);load_v=0;
      @(posedge clk);if(req_r!==1) $fatal(1,"newly stored future data did not become readable");#2;
      @(negedge clk);req_v=0;
      ack_response();
    end
  endtask
  task automatic full_profile(input integer generation);
    integer before_loads,before_reads,before_releases;
    begin
      before_loads=normal_loads;before_reads=real_reads;before_releases=releases;
      begin_session(generation,16'h4567);
      if(sb_loaded!=0||sb_floor!=0||sb_release!=0||primed||complete)
        $fatal(1,"new generation retained previous metadata");
      // Same host epoch, different PCM: stale physical contents must not be
      // accepted as a new generation's sample, even at the same address/tag.
      future_then_load(0);reuse_checks++;
      for(integer f=0;f<101;f++) begin
        while(sb_loaded<16000&&raw_free>0)
          load_one(sb_loaded,pattern(generation,sb_loaded));
        for(integer n=0;n<480;n++)
          read_one(reflect_address(f,n),n,{16'h4567,7'(f),9'(n)},next_hold());
        release_one(f);
        if(early_overwrite&&generation==0&&f==1) begin
          // addr64 is still live after frame1; addr1088 aliases its slot.
          // Emulate an illegal early overwrite ONLY in the TB expectation.
          shadow[0][64]=pattern(0,1088);
          early_overwrite_armed=1;
        end
      end
      if(normal_loads-before_loads!=16000||real_reads-before_reads!=48481||
         releases-before_releases!=101||sb_loaded!=16000||sb_floor!=16000||
         raw_free!=1024||!complete||protocol_error)
        $fatal(1,"normal profile conservation/final metadata");
      normal_jobs++;
      $display("FE_PCM_RING_PROFILE generation=%0d epoch=4567 loads=16000 frame_reads=48480 reuse_reads=1 releases=101",generation);
    end
  endtask

  initial begin
    if($value$plusargs("SEED=%d",seed)) begin end
    random_state=32'(seed)^32'ha36119e7;
    if(random_state==0) random_state=1;
    if($value$plusargs("BAD_EXPECT=%d",bad_expect)) begin end
    if($value$plusargs("EARLY_OVERWRITE=%d",early_overwrite)) begin end
    if(bad_expect&&early_overwrite) $fatal(1,"select one checker-negative mode");
    $readmemh("hamming.mem",hamming);
    for(integer n=0;n<480;n++)
      if((^hamming[n])===1'bx) $fatal(1,"unloaded Hamming oracle index=%0d",n);
    for(integer g=0;g<2;g++)
      for(integer a=0;a<16000;a++) shadow[g][a]=pattern(g,a);
    if(bad_expect) begin
      shadow[0][256]=shadow[0][256]^16'h0001;
      bad_expect_armed=1;
    end
    repeat(3) @(negedge clk);rst_n=1;

    full_profile(0);
    full_profile(1);

    // Priming threshold, illegal loader retry, and addr0 is not a new session.
    begin_session(2,16'h4567);load_to(256);
    if(primed) $fatal(1,"primed before 257 normal stores");
    load_to(257);if(!primed) $fatal(1,"priming threshold missed");
    load_one(0,16'hffff);load_one(258,16'hffff);load_one(16000,16'hffff);
    load_one(257,pattern(2,257));
    read_one(0,0,{sb_epoch,16'h0000},2);

    // A real read owns the port for one edge; held response does not block
    // loader writes. No zero-cycle response-retirement/read replacement.
    @(negedge clk);req_v=1;pcm_addr=0;coeff_addr=7;req_tag={sb_epoch,16'h0007};
    load_v=1;load_addr=258;load_data=pattern(2,258);
    @(posedge clk);if(req_r!==1||load_r!==0) $fatal(1,"real read priority");#2;arbitration_checks++;
    @(negedge clk);req_v=0;
    @(posedge clk);if(load_r!==1) $fatal(1,"held real response blocked loader");#2;arbitration_checks++;
    @(negedge clk);load_v=0;
    load_one(259,pattern(2,259));
    @(negedge clk);req_v=1;pcm_addr=1;coeff_addr=8;req_tag={sb_epoch,16'h0008};rsp_r=1;
    @(posedge clk);if(req_r!==0) $fatal(1,"response replacement bypass");#2;arbitration_checks++;
    @(negedge clk);rsp_r=0;
    @(posedge clk);if(req_r!==1) $fatal(1,"next response not accepted after bubble");#2;
    @(negedge clk);req_v=0;ack_response();
    issue_read(0,12,{sb_epoch,16'h000c});
    @(negedge clk);close_req=1;discard=1;load_v=1;load_addr=7000;load_data=16'hbad0;
    release_v=1;release_frame=127;
    @(posedge clk);if(load_r!==1) $fatal(1,"real held response blocked close/discard lane");#2;close_priority_checks++;
    @(negedge clk);close_req=0;discard=0;load_v=0;release_v=0;
    repeat(3) @(negedge clk);
    ack_response(); // scoreboard must still see the original real PCM/coeff

    // Full ring: future sample and already displayed PCM both wait. The
    // same close edge accepts a dummy response and discard lane without RAM.
    begin_session(3,16'h4567);load_to(1024);
    @(negedge clk);req_v=1;pcm_addr=1024;coeff_addr=9;req_tag={sb_epoch,16'h0009};
    load_v=1;load_addr=1024;load_data=16'hdead;
    repeat(3) begin
      @(posedge clk);if(req_r!==0||load_r!==0) $fatal(1,"full ring overwrite/future read");#2;
      full_stall_checks++;
    end
    @(negedge clk);close_req=1;release_v=1;release_frame=127;
    @(posedge clk);if(req_r!==1||load_r!==1) $fatal(1,"full cancel failed to drain");#2;close_priority_checks++;
    @(negedge clk);req_v=0;load_v=0;close_req=0;release_v=0;
    load_one(5000,16'hbeef);release_one(127);
    if(protocol_error||sb_loaded!=1024||raw_free!=0) $fatal(1,"close fabricated capacity or error");
    ack_response();
    read_one(15999,10,{sb_epoch,16'h000a},1);
    read_one(4,11,{sb_epoch,16'h000b},1); // resident data stays real under close
    read_one(16000,0,{sb_epoch,16'h0000},1);
    read_one(1024,480,{sb_epoch,16'h01e0},1);
    read_one(1024,0,{sb_epoch^16'h0001,16'h0000},1);
    load_one(16000,16'hffff);

    // Early core error: discard does not require free space or advance the
    // ring's normal-store frontier/complete. Address ordering belongs to DMA.
    begin_session(4,16'h4567);load_to(1024);
    @(negedge clk);discard=1;release_v=1;release_frame=127;
    @(posedge clk);#2;
    @(negedge clk);discard=0;release_v=0;
    for(integer a=1024;a<16000;a++) load_one(a,pattern(4,a));
    // The ring intentionally does not own discard-order verification.
    load_one(0,16'hffff);load_one(7,16'hffff);
    if(complete||!primed||protocol_error||sb_loaded!=1024||raw_free!=0)
      $fatal(1,"full-ring discard fabricated stores, capacity, or completeness");
    read_one(7,7,{sb_epoch,16'h0007},1);
    load_one(16000,16'hffff);

    // Release order, malformed input, expired slots, and no release bypass.
    begin_session(5,16'h4567);load_to(1024);
    release_one(1);release_one(0);release_one(0);release_one(2);release_one(101);
    @(negedge clk);release_v=1;release_frame=1;
    load_v=1;load_addr=1024;load_data=pattern(5,1024);
    @(posedge clk);if(load_r!==0) $fatal(1,"full ring used same-edge release credit");#2;release_no_bypass++;
    @(negedge clk);release_v=0;
    @(posedge clk);if(load_r!==1) $fatal(1,"registered release did not free loader capacity");#2;
    @(negedge clk);load_v=0;
    read_one(63,0,{sb_epoch,16'h0000},1);
    read_one(64,480,{sb_epoch,16'h01e0},1);
    read_one(64,0,{sb_epoch^16'h0001,16'h0000},1);
    @(negedge clk);req_v=1;pcm_addr=64;coeff_addr=1;req_tag={sb_epoch,16'h0001};
    release_v=1;release_frame=2;
    @(posedge clk);#2;
    @(negedge clk);req_v=0;release_v=0;
    release_one(2);
    @(negedge clk);rsp_r=1;release_v=1;release_frame=2;
    @(posedge clk);#2;
    @(negedge clk);rsp_r=0;release_v=0;
    release_one(2);
    @(negedge clk);load_v=1;load_addr=14'(sb_loaded);load_data=pattern(5,sb_loaded);release_v=1;release_frame=3;
    @(posedge clk);#2;
    @(negedge clk);load_v=0;release_v=0;
    read_one(384,3,{sb_epoch,16'h0003},1);
    @(negedge clk);close_req=1;
    read_one(383,3,{sb_epoch,16'h0003},1); // expired error outranks close
    @(negedge clk);close_req=0;close_priority_checks++;

    // begin cannot retire held response even on its ACK edge. A repeated
    // epoch is legal only after the local and integration ownership barrier.
    issue_read(384,4,{sb_epoch,16'h0004});
    @(negedge clk);locked=0;begin_v=1;begin_epoch=16'h4567;generation_select=6;
    repeat(3) begin @(posedge clk);if(begin_r!==0) $fatal(1,"begin bypassed held response");#2;begin_block_checks++;end
    @(negedge clk);rsp_r=1;
    @(posedge clk);if(begin_r!==0) $fatal(1,"begin bypassed response ACK edge");#2;begin_block_checks++;
    @(negedge clk);rsp_r=0;
    @(posedge clk);if(begin_r!==1) $fatal(1,"begin not released after ACK");#2;
    @(negedge clk);begin_v=0;locked=1;
    future_then_load(0);reuse_checks++;
    @(negedge clk);begin_v=1;generation_select=7;
    repeat(2) begin @(posedge clk);if(begin_r!==0) $fatal(1,"locked begin accepted");#2;begin_block_checks++;end
    @(negedge clk);locked=0;load_v=1;load_addr=1;load_data=pattern(6,1);
    @(posedge clk);if(begin_r!==0||load_r!==1) $fatal(1,"begin/load barrier");#2;begin_block_checks++;
    @(negedge clk);load_v=0;
    @(posedge clk);if(begin_r!==1) $fatal(1,"begin/load cleanup");#2;
    @(negedge clk);begin_v=0;locked=1;
    future_then_load(0);reuse_checks++;

    // Functional reset/flush proof: response ownership and validity metadata
    // clear, and old physical samples cannot satisfy a fresh session. RAM
    // absence from reset logic additionally requires RTL structural review;
    // the bench intentionally does not peek/force a DUT memory array.
    issue_read(0,0,{sb_epoch,16'h0000});
    @(negedge clk);flush=1;
    @(posedge clk);#2;flush_checks++;
    @(negedge clk);flush=0;
    begin_session(8,16'h4567);future_then_load(0);reuse_checks++;
    issue_read(0,0,{sb_epoch,16'h0000});
    @(negedge clk);rst_n=0;
    repeat(2) @(posedge clk);#2;reset_checks++;
    @(negedge clk);rst_n=1;
    begin_session(9,16'h4567);future_then_load(0);reuse_checks++;
    release_one(0);
    release_one(1); // frame number is next, but its floor exceeds old loaded

    // A future request is also an owner at the begin barrier. Do not erase
    // its generation merely because no response has been registered yet.
    @(negedge clk);locked=0;begin_v=1;generation_select=10;
    req_v=1;pcm_addr=1;coeff_addr=1;req_tag={sb_epoch,16'h0001};
    repeat(2) begin
      @(posedge clk);if(begin_r!==0||req_r!==0) $fatal(1,"begin bypassed offered future request");#2;
      begin_block_checks++;
    end
    @(negedge clk);close_req=1;
    @(posedge clk);if(req_r!==1) $fatal(1,"future begin-barrier request did not drain on close");#2;
    @(negedge clk);req_v=0;close_req=0;
    ack_response();
    @(posedge clk);if(begin_r!==1) $fatal(1,"begin not released after offered request drained");#2;
    @(negedge clk);begin_v=0;locked=1;

    // Independent opposite-direction boundary: a release cannot borrow the
    // PCM word being stored on this very edge to validate its new floor.
    load_to(63);release_one(0);
    @(negedge clk);load_v=1;load_addr=63;load_data=pattern(10,63);
    release_v=1;release_frame=1;
    @(posedge clk);if(load_r!==1) $fatal(1,"release boundary blocked legal PCM store");#2;
    if(sb_loaded!=64||sb_floor!=0||sb_release!=1||!protocol_error)
      $fatal(1,"release validated against updated rather than old loaded frontier");
    release_loaded_no_bypass++;
    @(negedge clk);load_v=0;release_v=0;
    release_one(1);
    if(sb_loaded!=64||sb_floor!=64||sb_release!=2)
      $fatal(1,"release did not accept after registered PCM commit");

    repeat(2) @(negedge clk);
    if(bad_expect||early_overwrite) $fatal(1,"checker-negative mutation was not detected");
    if(sb_pending||rsp_v||load_v||req_v||begin_v||release_v||requests!=acks+flushed)
      $fatal(1,"unit bench ended with pending transfer");
    if(normal_jobs!=2||dummy_reads==0||error_reads==0||illegal_loads==0||bad_releases==0||
       ignored_releases==0||full_stall_checks==0||arbitration_checks==0||flush_checks!=1||reset_checks!=1)
      $fatal(1,"required ring scenario did not execute");
    if(random_holds==0||random_hold_cycles==0||release_no_bypass!=1||release_loaded_no_bypass!=1)
      $fatal(1,"ring stall/release coverage missing");
    $display("FE_PCM_RING_COVER seed=%0d random_holds=%0d random_hold_cycles=%0d release_no_bypass=1 release_loaded_no_bypass=1 scope=standalone_storage_service",seed,random_holds,random_hold_cycles);
    $display("FE_PCM_RING_PASS profiles=%0d begins=%0d loads=%0d discard=%0d load_errors=%0d reads=%0d real=%0d dummy=%0d read_errors=%0d acks=%0d flush_drops=%0d releases=%0d release_errors=%0d release_ignored=%0d full_stalls=%0d future_waits=%0d arbitration=%0d begin_blocks=%0d close_checks=%0d reuse=%0d flush=%0d reset=%0d pending=0 cycles=%0d",
      normal_jobs,begins,normal_loads,discard_loads,illegal_loads,requests,real_reads,dummy_reads,error_reads,
      acks,flushed,releases,bad_releases,ignored_releases,full_stall_checks,future_wait_checks,
      arbitration_checks,begin_block_checks,close_priority_checks,reuse_checks,flush_checks,reset_checks,cycles);
    $finish;
  end
endmodule
