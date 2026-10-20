`timescale 1ns/1ps
// Real arithmetic PCM -> A8 stream, independent integer fixture comparison.
// Golden data are observers only. No hierarchy writes or mock arithmetic.
module kws_fe_continuous_tb;
  logic clk=0;always #5 clk=~clk;
  logic rst_n=0,flush=0;
  logic bv=0,br;logic [31:0] sid=32'hcafebeef;
  logic pv=0,pr;logic [15:0] pcm=0;
  logic stopv=0,stopr,abortv=0,abortr,busy;
  logic fv,fr=0,flast;logic [63:0] fdata;
  logic [2:0] fbeat;logic [31:0] fid,fsid;
  logic dv,dr=0;logic [1:0] status;logic [31:0] dsid,emitted;
  logic [10:0] level;
  logic [15:0] input_pcm[0:65535];
  logic [63:0] expected_beats[0:4095];
  logic [31:0] counts[0:2];
  string fixture,counts_filename,pcm_filename,beats_filename;
  integer fixture_fd;
  integer jobs=0,checked=0,session_beats=0,expected_limit=0;
  integer input_count=0,total_input=0,max_level=0,stall_cycles=0,pcm_stalls=0;
  integer seed=1,code;
  logic [31:0] rng=32'h12345678;
  bit hold_output=0,watch_session=0,held_output=0;
  logic [131:0] saved_output;
  logic [15:0] held_pcm;
  bit held_input=0;
  integer ticks=0,mode=0,flushes=0;
  integer requested_abort_opcode=0;
  logic [4:0] abort_phase_seen=0;
  bit bad_expect=0;

  kws_fe_continuous_top dut(
    .clk_i(clk),.rst_ni(rst_n),.flush_i(flush),
    .begin_valid_i(bv),.begin_ready_o(br),.session_id_i(sid),
    .pcm_valid_i(pv),.pcm_ready_o(pr),.pcm_i(pcm),
    .stop_valid_i(stopv),.stop_ready_o(stopr),.abort_valid_i(abortv),.abort_ready_o(abortr),.busy_o(busy),
    .feature_valid_o(fv),.feature_ready_i(fr),.feature_data_o(fdata),.feature_beat_o(fbeat),.feature_last_o(flast),
    .feature_frame_id_o(fid),.feature_session_id_o(fsid),
    .done_valid_o(dv),.done_ready_i(dr),.done_status_o(status),.done_session_id_o(dsid),.frames_emitted_o(emitted),.pcm_level_o(level));

  always @(negedge clk) begin
    if(rst_n) begin
      rng=(rng<<1) ^ (rng[31] ? 32'h04c11db7 : 32'd0);
      fr=!hold_output && (rng[2:0]!=0);
    end else fr=0;
  end
  always @(posedge clk) begin
    if(rst_n && !flush) begin
      ticks++;
      if(level>1024) $fatal(1,"continuous PCM ring capacity");
      if({30'd0,level}!==({1'b0,dut.loaded_end}-{1'b0,dut.retain_floor}))
        $fatal(1,"continuous PCM occupancy differs from absolute ownership");
      if(level>max_level) max_level=level;
      if(held_output && (!fv || {fsid,fid,fbeat,flast,fdata}!==saved_output))
        $fatal(1,"continuous held output changed");
      held_output=fv&&!fr;
      if(held_output) begin saved_output={fsid,fid,fbeat,flast,fdata};stall_cycles++;end
      // Session cancellation explicitly cancels unaccepted ingress offers.
      if(held_input && !abortv && !stopv && (!pv || pcm!==held_pcm))
        $fatal(1,"continuous held input changed");
      held_input=pv&&!pr&&!abortv&&!stopv;
      if(held_input) begin held_pcm=pcm;pcm_stalls++;end
      if(pv&&pr) begin input_count++;total_input++;end
      if(abortv&&abortr&&requested_abort_opcode!=0) begin
        if(dut.state_q!==3 || dut.opcode_q!==requested_abort_opcode)
          $fatal(1,"continuous abort handshake missed requested phase=%0d actual=%0d",requested_abort_opcode,dut.opcode_q);
        case(dut.opcode_q)
          1:abort_phase_seen[0]=1;
          2:abort_phase_seen[1]=1;
          3:abort_phase_seen[2]=1;
          4:abort_phase_seen[3]=1;
          5:abort_phase_seen[4]=1;
          default:$fatal(1,"continuous abort invalid phase");
        endcase
      end
      if(fv&&fr) begin
        if(!watch_session || fsid!==sid || fid!==32'(session_beats/5) ||
           fbeat!==3'(session_beats%5) || flast!==(session_beats%5==4) || session_beats>=expected_limit*5)
          $fatal(1,"continuous frame identity/order/partial frame job=%0d watch=%0b sid=%h/%h frame=%0d expected=%0d beat=%0d expected=%0d last=%0b limit=%0d checked=%0d",jobs,watch_session,fsid,sid,fid,session_beats/5,fbeat,session_beats%5,flast,expected_limit,session_beats);
        if(fdata!==expected_beats[session_beats])
          $fatal(1,"CONTINUOUS_FE_CHECKER_FAIL frame=%0d beat=%0d got=%h expected=%h",fid,fbeat,fdata,expected_beats[session_beats]);
        session_beats++;checked++;
      end
      if(dv && (dut.pending_q || dut.sv || dut.sq || dut.mul_pending!=0 || fv))
        $fatal(1,"continuous terminal before ownership drain");
    end else begin held_output=0;held_input=0;end
  end

  task automatic begin_session(input integer limit);
    begin
      @(negedge clk);expected_limit=limit;session_beats=0;input_count=0;watch_session=1;
      bv=1;
      do @(posedge clk);while(!br);
      @(negedge clk);bv=0;
      if(level!=0 || emitted!=0) $fatal(1,"continuous begin stale metadata");
    end
  endtask
  task automatic load_samples(input integer n);
    begin
      for(integer k=0;k<n;k++) begin
        @(negedge clk);pv=1;pcm=input_pcm[k];
        do @(posedge clk);while(!pr);
        @(negedge clk);pv=0;
        if((k%37)==0) repeat(2) @(negedge clk);
      end
    end
  endtask
  task automatic stop_session;
    begin
      @(negedge clk);stopv=1;
      do @(posedge clk);while(!stopr);
      @(negedge clk);stopv=0;
    end
  endtask
  task automatic abort_session;
    begin
      @(negedge clk);abortv=1;
      do @(posedge clk);while(!abortr);
      @(negedge clk);abortv=0;pv=0;
      if(!dut.abort_q && !dv) $fatal(1,"continuous abort handshake was not retained");
    end
  endtask
  task automatic finish_session(input integer expected_status,input integer frames);
    logic [65:0] terminal;
    begin
      while(!dv) @(negedge clk);
      if(status!==2'(expected_status) || dsid!==sid || emitted!==32'(frames) || session_beats!=frames*5)
        $fatal(1,"continuous terminal mismatch status=%0d frames=%0d beats=%0d expected=%0d/%0d",status,emitted,session_beats,expected_status,frames);
      terminal={status,dsid,emitted};
      repeat(5) begin @(negedge clk);if(!dv || {status,dsid,emitted}!==terminal || br || pr) $fatal(1,"continuous held terminal changed");end
      dr=1;@(posedge clk);@(negedge clk);dr=0;watch_session=0;jobs++;
      if(busy || !br || fv) $fatal(1,"continuous terminal acknowledgement");
    end
  endtask
  task automatic stop_run(input integer samples,input integer frames);
    begin begin_session(frames);load_samples(samples);stop_session();finish_session(0,frames);end
  endtask

  initial begin
    if(!$value$plusargs("FIXTURE_DIR=%s",fixture)) $fatal(1,"FIXTURE_DIR required");
    code=$value$plusargs("SEED=%d",seed);rng=32'(seed)|32'h12340000;
    code=$value$plusargs("MODE=%d",mode);
    code=$value$plusargs("BAD_EXPECT=%d",bad_expect);
    // Assign persistent string filenames before readmemh. XSim 2021.1 can
    // miscompile an inline string concatenation at the first readmemh call.
    counts_filename=$sformatf("%s/continuous_counts.mem",fixture);
    pcm_filename=$sformatf("%s/continuous_pcm.mem",fixture);
    beats_filename=$sformatf("%s/continuous_beats.mem",fixture);
    fixture_fd=$fopen(counts_filename,"r");
    if(fixture_fd==0) $fatal(1,"cannot open continuous counts: %s",counts_filename);
    $fclose(fixture_fd);
    $readmemh(counts_filename,counts);
    if(counts[0]!==22000 || counts[1]!==137 || counts[2]!==685)
      $fatal(1,"continuous fixture requires 22000 samples / 137 frames / 685 beats");
    fixture_fd=$fopen(pcm_filename,"r");
    if(fixture_fd==0) $fatal(1,"cannot open continuous PCM: %s",pcm_filename);
    $fclose(fixture_fd);
    fixture_fd=$fopen(beats_filename,"r");
    if(fixture_fd==0) $fatal(1,"cannot open continuous beats: %s",beats_filename);
    $fclose(fixture_fd);
    $readmemh(pcm_filename,input_pcm,0,21999);
    $readmemh(beats_filename,expected_beats,0,684);
    for(integer n=0;n<22000;n++) if($isunknown(input_pcm[n])) $fatal(1,"uninitialized continuous PCM at %0d",n);
    for(integer n=0;n<685;n++) if($isunknown(expected_beats[n])) $fatal(1,"uninitialized continuous golden at %0d",n);
    if(bad_expect) expected_beats[0]=expected_beats[0]^64'h1;
    repeat(5) @(negedge clk);rst_n=1;
    // Same session ID is deliberately reused: barriers, not ID inequality,
    // invalidate old samples, partial arithmetic and unpublished feature bytes.
    stop_run(0,0);stop_run(256,0);stop_run(257,1);
    if(mode==0) stop_run(22000,137); // Cross 16000 and 7-bit frame tag boundaries.
    else stop_run(1200,7);
    // Abort at each real operator after its command was accepted, then recover
    // without hardware reset/flush. No packet may escape these canceled frames.
    for(integer op=1;op<=5;op++) begin
      begin_session(0);
      // All required input arrives before FRAME can issue. Avoid a forked
      // task with an automatic loop variable in XSim; it is unnecessary here.
      load_samples(257);
      while(dut.state_q!==3 || dut.opcode_q!==op) @(negedge clk);
      if(dut.state_q!==3 || dut.opcode_q!==op) $fatal(1,"continuous abort did not reach requested operator");
      $display("CONTINUOUS_FE_ABORT phase=%0d job=%0d state=%0d opcode=%0d",op,jobs,dut.state_q,dut.opcode_q);
      requested_abort_opcode=op;
      abort_session();
      requested_abort_opcode=0;
      finish_session(1,0);
      stop_run(544,3);
    end
    // Once publication starts, abort finishes the complete five-beat packet.
    hold_output=1;begin_session(1);load_samples(257);
    wait(fv);repeat(5) @(negedge clk);abort_session();
    repeat(5) @(negedge clk);
    if(!fv || dv || fbeat!=0) $fatal(1,"output abort retracted packet");
    hold_output=0;finish_session(1,1);
    stop_run(1200,7);
    // A common hard flush cancels the whole internal domain without a terminal.
    // The next begin must replace all metadata even with the same session ID.
    begin_session(0);load_samples(257);
    wait(dut.state_q==3 && dut.opcode_q==2);
    @(negedge clk);flush=1;
    @(posedge clk);@(negedge clk);flush=0;watch_session=0;flushes++;
    if(busy || dv || fv || dut.pending_q || dut.mul_pending!=0) $fatal(1,"continuous common flush ownership");
    stop_run(544,3);
    if(jobs!=17 || flushes!=1 || checked==0 || stall_cycles==0 || max_level<257 || abort_phase_seen!==5'b11111)
      $fatal(1,"continuous test vacuous jobs=%0d checked=%0d stalls=%0d level=%0d",jobs,checked,stall_cycles,max_level);
    if(mode==0 && (max_level!=1024 || pcm_stalls==0)) $fatal(1,"continuous ring backpressure untested");
    $display("CONTINUOUS_FE_PASS jobs=%0d checked_beats=%0d pcm=%0d max_level=%0d output_stalls=%0d pcm_stalls=%0d flushes=%0d abort_phases=%b mode=%0d cycles=%0d pending=0",jobs,checked,total_input,max_level,stall_cycles,pcm_stalls,flushes,abort_phase_seen,mode,ticks);
    $display("kws_fe_continuous_tb PASS");
    $finish;
  end
  initial begin repeat(40000000) @(posedge clk);$fatal(1,"continuous FE finite TB watchdog");end
endmodule
