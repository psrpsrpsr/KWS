// Adapted from imported SoC v4 directed tests for the current production tree.
`timescale 1ns/1ps
// Test-only integration: actual serial I2S RX -> production NPU CDC FIFO -> sink.
module tb_i2s_per_root_path;
  logic sys_clk=0,rst_n=0,external_mode=0,external_enable=1;
  real sys_half_ns=20.0;
  always #(sys_half_ns) sys_clk=~sys_clk;
  logic stop_req=0,cfg_valid=0,cfg_rwn=0;
  logic [4:0] cfg_addr=0;
  logic [31:0] cfg_wdata=0,cfg_rdata;
  logic cfg_ready,cfg_error,src_clk,src_valid,src_ready,channel,active;
  logic raw_per_clk=0, per_clk, per_ready, sleep_allowed=0, sleep_req, other_per_leaf=0;
  logic cu_req_valid=0, cu_req_ready, cu_rsp_valid, cu_rsp_ready=0, cu_wake;
  logic cu_arvalid, cu_rready, cu_rvalid=0;
  logic [31:0] cu_araddr, cu_rsp_data, cu_bus_data;
  logic [1:0] cu_rsp_resp, cu_bus_resp;
  logic cfg_from_cu;
  integer raw_edges=0, cu_sys_reads=0, off_words=0;

  always #244.140625 raw_per_clk=~raw_per_clk;
  always @(posedge raw_per_clk) raw_edges++;

  soc_per_root_gate u_root(.sys_clk_i(sys_clk),.sys_rst_ni(rst_n),
    .per_clk_raw_i(raw_per_clk),.per_rst_ni(rst_n),.test_en_i(1'b0),
    .sleep_req_i(sleep_req),.per_clk_o(per_clk),.per_clk_ready_o(per_ready));
  soc_per_sleep_guard #(.PER_CG_MASK(32'h2)) u_guard(
    .sleep_ok_i(sleep_allowed),.wake_req_i(cu_wake),
    .cg_value_i({30'b0,u_source.core_value}),.cg_ack_i({30'b0,u_source.core_ack}),
    .resource_busy_i(16'b0),.sleep_req_o(sleep_req));

  // One directed CU AXI read is routed to the production I2S register port.
  // Earlier setup uses the same register port so serial data always comes from SD.
  kws_soc_ctrl_master #(.PER_CLK_GATING_ENABLE(1'b1),.PER_ATTR_CONFIG_VALID(1'b1),
    .PER_CG_MASK(32'h3),.PER_RESOURCE_MASK(16'h3),
    .UDMA_ACTIVE_SLOT_MASK(32'hb),.N_UDMA_PERIPHS(4)) u_cu(
    .clk_i(sys_clk),.rst_ni(rst_n),.req_valid_i(cu_req_valid),.req_ready_o(cu_req_ready),
    .req_write_i(1'b0),.req_addr_i(32'h1a102254),.req_data_i(32'b0),
    .rsp_valid_o(cu_rsp_valid),.rsp_ready_i(cu_rsp_ready),.rsp_data_o(cu_rsp_data),
    .rsp_resp_o(cu_rsp_resp),.idle_o(),.per_clk_ready_i(per_ready),.per_wake_req_o(cu_wake),
    .awaddr_o(),.wdata_o(),.araddr_o(cu_araddr),.wstrb_o(),.awvalid_o(),.wvalid_o(),
    .arvalid_o(cu_arvalid),.bready_o(),.rready_o(cu_rready),.awready_i(1'b0),
    .wready_i(1'b0),.arready_i(cfg_ready),.bvalid_i(1'b0),.rvalid_i(cu_rvalid),
    .bresp_i(2'b0),.rresp_i(cu_bus_resp),.rdata_i(cu_bus_data));
  assign cfg_from_cu=cu_arvalid;
  always @(posedge sys_clk or negedge rst_n) begin
    if(!rst_n) begin cu_rvalid<=0;cu_bus_data<=0;cu_bus_resp<=0;end
    else if(cfg_from_cu&&cfg_ready) begin
      if(cu_araddr!==32'h1a102254) $fatal(1,"CU I2S command changed address");
      cu_rvalid<=1;
      cu_bus_data<=cfg_rdata;
      cu_bus_resp<={1'b0,cfg_error};
    end else if(cu_rready)cu_rvalid<=0;
  end
  logic stream_fault,idle,supported,stop_ack,fault,attached,empty,dst_valid;
  logic [31:0] src_data,src_seq;
  logic [63:0] words,source_count;
  logic [48:0] dst_data,expected[0:16383];
  logic dst_allow=1,dst_ready;
  logic [15:0] pcm_mem[0:8191];
  integer accepted=0,received=0,session_accepted=0,expected_seq=0;
  integer checks=0,full_events=0,src_stalls=0,dst_stalls=0;
  integer sessions=0;
  integer completed=0,external_internal_gen_edges=0;
  always @(posedge u_source.u_i2s.i_clkws_gen.s_clk_gen_0 or posedge u_source.u_i2s.i_clkws_gen.s_clk_gen_1)
    if(rst_n&&external_mode&&active)external_internal_gen_edges++;

  integer per_edges=0,pointer_preserve_checks=0;
  logic src_stalled=0,dst_stalled=0;
  logic [64:0] held_src;
  logic [48:0] held_dst;
  string fixture;
  assign dst_ready=dst_allow;
  always @(posedge per_clk) if(rst_n)per_edges++;

  tb_i2s_per_root_device u_source(.sys_clk_i(sys_clk),.rst_ni(rst_n),.managed_i(1'b1),
    .stop_req_i(stop_req),.periph_clk(per_clk),.other_per_leaf_en_i(other_per_leaf),.external_i(external_mode),
    .external_enable_i(external_enable),.cfg_valid_i(cfg_valid||cfg_from_cu),.cfg_rwn_i(cfg_rwn||cfg_from_cu),
    .cfg_addr_i(cfg_from_cu ? cu_araddr[6:2] : cfg_addr),.cfg_data_i(cfg_wdata),.cfg_be_i(4'hf),
    .cfg_ready_o(cfg_ready),.cfg_error_o(cfg_error),.cfg_data_o(cfg_rdata),
    .stream_available_i(attached),.stream_ready_i(src_ready),.stream_clk_o(src_clk),
    .stream_data_o(src_data),.stream_seq_o(src_seq),.stream_valid_o(src_valid),
    .stream_channel_o(channel),.stream_active_o(active),.stream_fault_o(stream_fault),
    .idle_o(idle),.supported_o(supported),.stop_ack_o(stop_ack),.fault_o(fault),
    .serial_word_count_o(words),.source_count_o(source_count));
  // Production FIFO packing uses only the low 16 bits of the source sequence.
  kws_i2s_async_fifo u_fifo(.rst_ni(rst_n),.src_clk_i(src_clk),.dst_clk_i(sys_clk),
    .src_data_i({src_seq[15:0],channel,src_data}),.src_valid_i(src_valid),.src_ready_o(src_ready),
    .dst_data_o(dst_data),.dst_valid_o(dst_valid),.dst_ready_i(dst_ready),
    .dst_empty_o(empty),.attached_o(attached));

  task automatic check(input logic ok,input string why);
    if(ok!==1'b1)$fatal(1,"PATH_CHECK_FAIL %s accepted=%0d received=%0d seq=%0d",why,accepted,received,expected_seq);
    checks++;
  endtask
  always @(posedge src_clk) begin
    if(rst_n) begin
      if(src_stalled) begin
        if(src_valid!==1'b1||{src_seq,channel,src_data}!==held_src)
          $fatal(1,"source changed pending transfer");
      end
      src_stalled=src_valid&&!src_ready;
      if(src_stalled)begin held_src={src_seq,channel,src_data};src_stalls++;end
      if(src_valid&&src_ready)begin
        // Independent serial oracle: expected seq, alternating slots and PCM pattern.
        if(src_seq!==32'(expected_seq)||channel!==1'(session_accepted%2))
          $fatal(1,"source seq/channel mismatch seq=%h channel=%b index=%0d",src_seq,channel,session_accepted);
        if(src_data!==(channel?32'habcd1234:{16'd0,pcm_mem[session_accepted/2]}))
          $fatal(1,"source serial data mismatch index=%0d data=%h",session_accepted,src_data);
        if(accepted>=16384)$fatal(1,"scoreboard capacity exhausted");
        expected[accepted]={src_seq[15:0],channel,src_data};accepted++;session_accepted++;
      end
    end else src_stalled=0;
  end
  always @(posedge sys_clk) begin
    if(rst_n)begin
      if(dst_stalled&&(dst_valid!==1'b1||dst_data!==held_dst))$fatal(1,"FIFO output changed during backpressure");
      dst_stalled=dst_valid&&!dst_ready;
      if(dst_stalled)begin held_dst=dst_data;dst_stalls++;end
      if(dst_valid&&dst_ready)begin
        if(received>=accepted)$fatal(1,"FIFO emitted duplicate/unaccepted word");
        if(dst_data!==expected[received])$fatal(1,"FIFO order/data mismatch index=%0d got=%h expected=%h",received,dst_data,expected[received]);
        received++;
      end
    end else dst_stalled=0;
  end
  task automatic write_cfg(input logic[6:0]offset,input logic[31:0]value);
    @(negedge sys_clk);cfg_addr=offset[6:2];cfg_wdata=value;cfg_rwn=0;cfg_valid=1;
    do @(posedge sys_clk);while(!cfg_ready);
    check(!cfg_error,$sformatf("configuration write offset=%h value=%h",offset,value));
    @(negedge sys_clk);cfg_valid=0;
  endtask
  task automatic read_cfg(input logic[6:0]offset,output logic[31:0]value);
    @(negedge sys_clk);cfg_addr=offset[6:2];cfg_rwn=1;cfg_valid=1;
    do @(posedge sys_clk);while(!cfg_ready);
    check(!cfg_error,"configuration read");value=cfg_rdata;
    @(negedge sys_clk);cfg_valid=0;
  endtask
  task automatic configure;
    wait(idle);
    write_cfg('h28,32'h00001f00);write_cfg('h2c,0);write_cfg('h30,0);write_cfg('h34,0);
    // EXT_RX_P0: slave-pad BCLK/WS, both selector bits set, master disabled.
    write_cfg('h20,external_mode?32'h31000001:32'd0);
    write_cfg('h24,32'h80001f00);
    // Let the SYS-rooted I2S leaf propagate its register clock configuration.
    repeat(20)@(posedge u_source.core_clocks[0]);
    wait(supported&&idle);
  endtask
  task automatic start_session;
    logic[9:0]saved_write,saved_read;
    #0.001;
    saved_write=u_fifo.wbin;saved_read=u_fifo.rbin;
    expected_seq++;session_accepted=0;sessions++;
    write_cfg('h50,1);wait(active);
    #0.001;
    check(u_fifo.wbin==saved_write&&u_fifo.rbin==saved_read,"START does not clear FIFO pointers");
    pointer_preserve_checks++;
  endtask
  task automatic drain_check;
    wait(received==accepted&&empty);
    repeat(12)@(negedge sys_clk);
    check(empty&&received==accepted,"every accepted item retired exactly once");
  endtask
  task automatic stop_session(input logic expect_fault,input logic defer_drain=0);
    logic[31:0]low_count,high_count,seq_count;
    logic[9:0]saved_write,saved_read;
    integer saved_accepted,saved_received;
    // accepted/received are sampled by monitors in the active region; allow the
    // matching DUT nonblocking pointer updates to settle before the snapshot.
    #0.001;
    saved_write=u_fifo.wbin;saved_read=u_fifo.rbin;
    saved_accepted=accepted;saved_received=received;
    write_cfg('h48,1);wait(idle&&!active);
    read_cfg('h58,low_count);read_cfg('h60,high_count);read_cfg('h5c,seq_count);
    check({high_count,low_count}==64'(session_accepted),"frozen source count equals accepted serial words");
    check(seq_count==32'(expected_seq),"frozen source sequence");
    check(fault===expect_fault&&stream_fault===expect_fault,"expected I2S fault status");
    if(!defer_drain)drain_check();
    #0.001;
    check(u_fifo.wbin==10'(saved_write+accepted-saved_accepted)&&u_fifo.rbin==10'(saved_read+received-saved_received),$sformatf("STOP pointer continuity old_w=%0d new_w=%0d wdelta=%0d old_r=%0d new_r=%0d rdelta=%0d",saved_write,u_fifo.wbin,accepted-saved_accepted,saved_read,u_fifo.rbin,received-saved_received));
  endtask

  task automatic verify_real_stop;
    integer edges_before, raw_before;
    wait(!per_ready);
    repeat(12)@(negedge raw_per_clk);
    edges_before=per_edges;
    raw_before=raw_edges;
    repeat(6)@(negedge raw_per_clk);
    check(!per_clk&&per_edges==edges_before&&raw_edges==raw_before+6,
          "PER output stops low with raw clock still running");
  endtask

  task automatic read_sys_i2s;
    integer edges_before;
    @(negedge sys_clk);
    edges_before=per_edges;
    check(cu_req_ready&&!per_ready, "CU local request offered while PER is off");
    cu_req_valid=1;
    @(negedge sys_clk);
    cu_req_valid=0;
    check(!cu_wake&&cu_arvalid, "SYS-I2S command reaches AXI without PER wake");
    wait(cu_rsp_valid);
    @(negedge sys_clk);
    check(!cu_wake&&!per_ready&&per_edges==edges_before&&cu_rsp_resp==0&&
          cu_rsp_data[3:0]==4'b1001,
          $sformatf("SYS-I2S read completes while PER stays closed wake=%b ready=%b edges=%0d rsp=%b data=%h",
                    cu_wake,per_ready,per_edges-edges_before,cu_rsp_resp,cu_rsp_data));
    cu_sys_reads++;
    cu_rsp_ready=1;
    @(negedge sys_clk);
    cu_rsp_ready=0;
    check(!cu_wake&&cu_req_ready, "SYS-I2S read retirement leaves PER asleep");
  endtask

  task automatic run_mode(input logic use_external);
    integer edges_before, raw_before, words_before;
    @(negedge sys_clk);
    rst_n=0;
    sleep_allowed=0;
    external_mode=use_external;
    sys_half_ns=20.0; // External clock-loss sampler requires SYS > 2*BCLK.
    accepted=0;
    received=0;
    session_accepted=0;
    expected_seq=0;
    src_stalled=0;
    dst_stalled=0;
    repeat(12)@(negedge sys_clk);
    rst_n=1;
    wait(per_ready);
    configure();
    // Arm during the beginning of an external right slot. Both microphone
    // and receiver then observe the same first complete left-slot boundary.
    if(use_external) @(posedge u_source.ext_ws);
    start_session();
    wait(session_accepted>=24);
    @(negedge sys_clk);
    sleep_allowed=1;
    verify_real_stop();
    check(u_source.core_value==2'b01&&u_source.core_ack==2'b01,
          "SYS I2S leaf remains acknowledged while the actual PER root is off");

    // Fill the production 512-entry FIFO and hold a real serial word pending.
    // Release within the supported budget so every accepted word must retire.
    @(negedge sys_clk);
    edges_before=per_edges;
    raw_before=raw_edges;
    words_before=session_accepted;
    dst_allow=0;
    wait(src_valid&&!src_ready);
    full_events++;
    check(accepted-received==512,"production FIFO reaches its full 512-word occupancy");
    repeat(8)@(negedge src_clk);
    @(negedge sys_clk);
    dst_allow=1;
    wait(session_accepted>=words_before+600);
    off_words+=session_accepted-words_before;
    check(per_edges==edges_before&&raw_edges>raw_before&&!fault,
          "serial RX traverses full FIFO and resumes with zero PER edges");
    read_sys_i2s();
    verify_real_stop();
    edges_before=per_edges;
    words_before=session_accepted;
    wait(session_accepted>=words_before+64);
    stop_session(0);
    check(!per_clk&&per_edges==edges_before&&received==accepted,
          "continued I2S RX and draining after SYS read leave no missing or duplicated FIFO words");
    if(use_external)check(external_internal_gen_edges==0,
                          "slave pad clocks do not enable internal SYS generators");
    completed++;
    $display("PER_GATE_I2S_MODE_PASS external=%0d accepted=%0d received=%0d",use_external,accepted,received);
  endtask

  task automatic clock_loss_recovery;
    integer before_edges,before_accepted;
    @(negedge sys_clk);
    rst_n=0;sleep_allowed=0;external_mode=1;external_enable=1;sys_half_ns=20.0;
    accepted=0;received=0;session_accepted=0;expected_seq=0;
    src_stalled=0;dst_stalled=0;
    repeat(12)@(negedge sys_clk);rst_n=1;
    wait(per_ready);configure();@(posedge u_source.ext_ws);start_session();
    wait(session_accepted>=24);
    @(negedge sys_clk);sleep_allowed=1;verify_real_stop();
    @(negedge u_source.ext_bclk);#0.002;external_enable=0;
    before_edges=per_edges;before_accepted=accepted;
    // STOP and timeout are SYS operations, but neither may synthesize an ACK
    // on behalf of a serial domain with no clock. Resume clocks to retire it.
    write_cfg('h48,1);
    repeat(65560)@(negedge sys_clk);
    check(fault&&stream_fault&&!idle&&!stop_ack,"lost BCLK reports fault without fabricating serial retirement");
    check(per_edges==before_edges&&accepted==before_accepted,
          "clock loss cannot create PCM data or PER pulses");
    external_enable=1;
    wait(idle&&!active);drain_check();
    check(fault&&source_count==64'(session_accepted),"restored BCLK retires the failed source with exact count");
    configure();@(posedge u_source.ext_ws);start_session();
    wait(session_accepted>=24);stop_session(0);
    check(!fault&&!stream_fault&&received==accepted&&expected_seq==2,
          "new session after fault has a new sequence and drains without missing words");
    check(per_edges==before_edges,"loss and recovery serial path remains independent of PER");
    $display("PER_GATE_I2S_LOSS_RECOVERY_PASS accepted=%0d received=%0d sequences=%0d",accepted,received,expected_seq);
  endtask

  initial begin
    for(integer i=0;i<8192;i++) pcm_mem[i]=16'(i*257)^16'h5a5a;
    run_mode(0);
    run_mode(1);
    clock_loss_recovery();
    check(completed==2&&off_words>=1200&&src_stalls>0&&dst_stalls>0&&
          pointer_preserve_checks==sessions&&cu_sys_reads==2&&full_events==2,
          "two serial clock modes and bounded full backpressure exercised");
    $display("PER_GATE_I2S_PASS scenarios=%0d checks=%0d per_off_edges=0 off_words=%0d cu_sys_reads=%0d full_events=%0d src_stalls=%0d dst_stalls=%0d",completed,checks,off_words,cu_sys_reads,full_events,src_stalls,dst_stalls);
    $finish;
  end
  initial begin #25000000;$fatal(1,"PATH_WATCHDOG active=%b idle=%b accepted=%0d received=%0d seq=%0d fault=%b",active,idle,accepted,received,expected_seq,fault);end
endmodule
