`timescale 1ns/1ps

// Real RISC-V + PULP TAPs, diagnostic CDC/controller and PER ingress guard.
// The bus target and public SoC status are controlled stimuli, not a full SoC.
module tb_jtag_diag;
  reg tck=0, tms=1, tdi=0, trst_n=1;
  reg sys_clk=0, sys_run=0, bus_reset_n=1;
  always begin #7; if (sys_run) sys_clk=~sys_clk; else sys_clk=0; end
  wire int_td, tdo, diag_sel, capture_dr, shift_dr, update_dr, tlr;
  wire [7:0] config_out;
  wire fll_bypass;
  dmi_jtag_tap #(.IdcodeValue(32'h50001db3)) rv_tap (
    .tck_i(tck), .tms_i(tms), .trst_ni(trst_n), .td_i(tdi), .td_o(int_td),
    .tdo_oe_o(), .testmode_i(1'b0), .tck_o(), .dmi_clear_o(), .update_o(),
    .capture_o(), .shift_o(), .tdi_o(), .dtmcs_select_o(), .dtmcs_tdo_i(1'b0),
    .dmi_select_o(), .dmi_tdo_i(1'b0)
  );
  wire diag_tdo;
  jtag_tap_top #(.IDCODE_VALUE(32'h5fffedb3)) pulp_tap (
    .tck_i(tck), .trst_ni(trst_n), .tms_i(tms), .td_i(int_td), .td_o(tdo),
    .test_clk_i(1'b0), .test_rstn_i(bus_reset_n), .soc_jtag_reg_i(8'ha5),
    .soc_jtag_reg_o(config_out), .sel_fll_clk_o(fll_bypass),
    .jtag_shift_dr_o(shift_dr), .jtag_update_dr_o(update_dr),
    .jtag_capture_dr_o(capture_dr), .axireg_sel_o(), .dbg_axi_scan_in_o(),
    .dbg_axi_scan_out_i(1'b0), .diag_sel_o(diag_sel), .tlr_o(tlr), .diag_out_i(diag_tdo)
  );
  wire init_req, init_ack, req, ack;
  wire [7:0] op, attr, result;
  wire [31:0] seq, addr, wdata, rsp_seq, rdata;
  wire [2815:0] payload;
  jtag_diag_transport #(.TIMEOUT_CYCLES(512)) transport (
    .tck_i(tck), .trst_ni(trst_n), .tlr_i(tlr), .diag_sel_i(diag_sel),
    .capture_dr_i(capture_dr), .shift_dr_i(shift_dr), .update_dr_i(update_dr),
    .scan_in_i(int_td), .scan_out_o(diag_tdo), .bus_reset_ni(bus_reset_n),
    .clock_status_i(32'h00000034), .init_ack_i(init_ack), .ack_i(ack),
    .rsp_seq_i(rsp_seq), .rsp_status_i(result), .rsp_data_i(rdata),
    .rsp_payload_i(payload), .init_req_o(init_req), .req_o(req), .req_op_o(op),
    .req_seq_o(seq), .req_addr_o(addr), .req_data_o(wdata), .req_attr_o(attr)
  );
  reg [127:0] status=0;
  reg [127:0] status_valid=128'hffffffff_ffffffff_ffffffff_ffffffff;
  reg per_ready=1, npu_busy=0;
  wire bus_req, bus_gnt, bus_valid, bus_error, bus_read;
  wire [31:0] bus_addr, bus_data, bus_rdata;
  wire [3:0] bus_be;
  soc_debug_controller #(.BUS_GRANT_TIMEOUT(24)) controller (
    .clk_i(sys_clk), .bus_reset_ni(bus_reset_n), .trst_ni(trst_n),
    .init_req_i(init_req), .req_i(req), .req_op_i(op), .req_seq_i(seq),
    .req_addr_i(addr), .req_data_i(wdata), .req_attr_i(attr),
    .init_ack_o(init_ack), .ack_o(ack), .rsp_seq_o(rsp_seq),
    .rsp_status_o(result), .rsp_data_o(rdata), .rsp_payload_o(payload),
    .soc_status_i(status), .soc_valid_i(status_valid), .per_ready_i(per_ready),
    .npu_busy_i(npu_busy), .tcdm_req_o(bus_req), .tcdm_add_o(bus_addr),
    .tcdm_wen_o(bus_read), .tcdm_wdata_o(bus_data), .tcdm_be_o(bus_be),
    .tcdm_gnt_i(bus_gnt), .tcdm_r_valid_i(bus_valid),
    .tcdm_r_data_i(bus_rdata), .tcdm_r_error_i(bus_error)
  );
  wire target_req, target_gnt, zero_data, target_valid, target_error;
  reg [31:0] target_data=0;
  soc_debug_per_guard guard (
    .clk_i(sys_clk), .rst_ni(bus_reset_n),
    .per_required_i(bus_addr[31:12]==20'h1a102), .per_ready_i(per_ready),
    .source_req_i(bus_req), .source_gnt_o(bus_gnt),
    .source_r_valid_o(bus_valid), .source_r_error_o(bus_error), .source_r_zero_o(zero_data),
    .target_req_o(target_req), .target_gnt_i(target_gnt),
    .target_r_valid_i(target_valid), .target_r_error_i(target_error)
  );
  assign bus_rdata=zero_data ? 32'd0 : target_data;

  // A single-outstanding memory target, with independent grant and response stalls.
  reg grant_allow=1, response_allow=1, inject_error=0;
  reg pending=0, response_valid=0, response_error=0;
  reg [31:0] memory_word=0, saved_data=0;
  reg saved_error=0;
  integer response_delay=2, delay_left=0, grants=0, writes=0;
  assign target_gnt=target_req && grant_allow && !pending;
  assign target_valid=response_valid;
  assign target_error=response_error;
  always @(posedge sys_clk) begin
    if (!bus_reset_n) begin pending<=0; response_valid<=0; end
    else begin
      response_valid<=0;
      if (target_gnt) begin
        if (bus_be!==4'hf) $fatal(1,"partial diagnostic transfer");
        grants<=grants+1;
        pending<=1;
        delay_left<=response_delay;
        saved_data<=memory_word;
        saved_error<=inject_error;
        if (!bus_read) begin memory_word<=bus_data; writes<=writes+1; end
      end else if (pending && response_allow) begin
        if (delay_left==0) begin
          response_valid<=1; response_error<=saved_error; target_data<=saved_data; pending<=0;
        end else delay_left<=delay_left-1;
      end
    end
  end

  integer checks=0, commands=0, next_seq=0, local_seq=32'h10000;
  reg [128:0] scan_result;
  reg [127:0] reply;
  reg [31:0] value, snap_word, trace_count, trace_config, before_seq;
  integer before_grants, before_writes;
  reg sampled;
  function automatic [127:0] frame(input [7:0] fop,input [31:0] fseq,
      input [31:0] faddr,input [31:0] fdata,input [7:0] fattr);
    frame={16'hd6a1,fop,fattr,fseq,faddr,fdata};
  endfunction
  task automatic check(input bit ok,input string description);
    if (!ok) $fatal(1,"JTAG_CHECK_FAIL %s t=%t",description,$realtime);
    checks=checks+1;
  endtask
  task automatic tick(input bit sm,input bit di,output bit dout);
    tck=0; tms=sm; tdi=di; #4; dout=tdo; tck=1; #4; tck=0; #4;
  endtask
  task automatic idle(input integer count);
    bit q;
    repeat(count) tick(0,0,q);
  endtask
  task automatic tap_reset;
    bit q;
    repeat(6) tick(1,0,q);
    tick(0,0,q);
  endtask
  task automatic ir_scan(input [9:0] instruction);
    bit q;
    tick(1,0,q);tick(1,0,q);tick(0,0,q);tick(0,0,q);
    for(integer i=0;i<10;i=i+1) tick(i==9,instruction[i],q);
    tick(1,0,q);tick(0,0,q);
  endtask
  task automatic dr_scan(input [128:0] bits,input integer length,output [128:0] capture);
    bit q;
    capture=0;
    tick(1,0,q);tick(0,0,q);tick(0,0,q);
    for(integer i=0;i<length;i=i+1) begin
      tick(i==length-1,(i<129)?bits[i]:1'b0,q);
      if(i<129)capture[i]=q;
    end
    tick(1,0,q);tick(0,0,q);
  endtask
  task automatic get_reply(input [7:0] expected_op,input [31:0] expected_seq,
      input [31:0] expected_addr, input [7:0] expected_code,output [127:0] response);
    reg [128:0] cap;
    bit found;
    found=0;
    begin : poll_reply
      for(integer i=0;i<8;i=i+1) begin
        dr_scan(129'd0,129,cap);
        if(cap[127:112]===16'hd6a1 && cap[111:104]===expected_op &&
            cap[95:64]===expected_seq && cap[63:32]===expected_addr &&
            cap[103:96]===expected_code) begin
          found=1; response=cap[127:0];
          check(cap[128]===1'b0,"RISC-V bypass response bit");
          disable poll_reply;
        end
      end
    end
    if(!found)$fatal(1,"reply mismatch op=%h seq=%h addr=%h code=%h got=%h",expected_op,expected_seq,expected_addr,expected_code,cap);
  endtask
  task automatic command(input [7:0] cop,input [31:0] caddr,input [31:0] cdata,
      input [7:0] cattr,input [7:0] expected_code,output [127:0] response);
    reg [128:0] cap;
    next_seq=next_seq+1; commands=commands+1;
    dr_scan({1'b0,frame(cop,next_seq,caddr,cdata,cattr)},129,cap);
    get_reply(cop,next_seq,caddr,expected_code,response);
    idle(8);
  endtask
  task automatic local_read(input [31:0] index,input [7:0] code,output [31:0] data);
    reg [128:0] cap;
    reg [127:0] response;
    local_seq=local_seq+1;
    dr_scan({1'b0,frame(8'h02,local_seq,index,0,0)},129,cap);
    get_reply(8'h02,local_seq,index,code,response);
    data=response[31:0];
  endtask

  initial begin
    #1;bus_reset_n=0;trst_n=0;#19;trst_n=1;tap_reset();
    dr_scan(0,64,scan_result);
    check(scan_result[63:0]===64'h50001db35fffedb3,"legacy dual IDCODE chain");
    ir_scan({5'h1f,5'h06});
    dr_scan(129'h05a,10,scan_result);
    check(scan_result[8:0]===9'h0a5,"legacy confreg captures return status");
    check(config_out===8'h5a && !fll_bypass,"legacy confreg update and normal FLL");
    ir_scan(10'h3ea);
    check(diag_sel===1'b1,"new diagnostic IR");
    // Cold INIT is accepted locally while SYS is not running.
    dr_scan({1'b0,frame(8'h01,32'h101,0,32'h494e4954,0)},129,scan_result);
    get_reply(8'h01,32'h101,0,1,reply);
    local_read(3,0,value);
    check(value[1:0]===2'b01,"INIT local acceptance before SYS starts");
    bus_reset_n=1;sys_run=1;idle(80);
    local_read(3,0,value);check(value[1:0]===2'b11,"SYS INIT four-phase handshake");
    local_read(0,0,value);check(value===32'h534a4431,"diagnostic ID");
    local_read(1,0,value);check(value===32'h3f,"CAPS only implemented operations");
    local_read(2,0,value);check(value===1,"diagnostic schema");
    local_read(4,0,value);check(value===32'h34,"synchronized static clock status");
    local_read(32'h100,4,value);

    // Exact Update-DR length matters; neither malformed scan may launch SYS.
    local_read(5,0,before_seq);
    dr_scan({1'b0,frame(8'h10,1,0,0,0)},128,scan_result);
    dr_scan({1'b0,frame(8'h10,1,0,0,0)},130,scan_result);
    local_read(5,0,value);check(value===before_seq,"short and long DR rejected");
    before_grants=grants;
    repeat(3)dr_scan(0,129,scan_result);
    check(grants==before_grants,"NOP has no bus side effects");
    status=128'h22223333_44445555_66667777_00000201;
    command(8'h10,0,0,0,0,reply);
    local_read(32'h100,0,value);check(value===1,"snapshot schema");
    local_read(32'h103,0,value);check(value===next_seq,"snapshot request association");
    local_read(32'h104,0,snap_word);check(snap_word===status[31:0],"atomic snapshot status word");
    local_read(32'h107,0,value);check(value===status[127:96],"snapshot upper status word");
    local_read(32'h108,0,value);check(value===32'hffffffff,"snapshot per-field validity");
    // Unrecognized NPU control remains unsupported and never reaches the bus.
    command(8'h30,0,0,0,2,reply);
    dr_scan({1'b0,frame(8'h10,1,0,0,0)},129,scan_result);
    get_reply(8'h10,1,0,8,reply);

    command(8'h13,0,0,0,0,reply);
    command(8'h11,0,15,0,0,reply);
    repeat(3)begin @(negedge sys_clk);status[0]=~status[0];repeat(3)@(negedge sys_clk);end
    command(8'h21,32'h1c000040,32'h13579bdf,1,0,reply);
    check(memory_word===32'h13579bdf && writes==1,"owned write reaches target exactly once");
    command(8'h20,32'h1c000040,0,0,0,reply);
    check(reply[31:0]===32'h13579bdf,"bus read data through guard");
    command(8'h14,0,0,0,0,reply);
    local_read(32'h200,0,value);check(value===1,"trace schema");
    local_read(32'h202,0,trace_count);check(trace_count>=3 && trace_count<=16,"trace captures status and bus events");
    local_read(32'h207,0,trace_config);check(trace_config[9:6]===4'hf,"trace filter export");
    before_writes=writes;before_grants=grants;
    command(8'h21,32'h1c000040,0,0,7,reply);
    npu_busy=1;command(8'h21,32'h1c000040,0,1,7,reply);npu_busy=0;
    command(8'h21,32'h1a000080,0,1,7,reply);
    command(8'h20,32'hdead0000,0,0,7,reply);
    command(8'h20,32'h1c000041,0,0,3,reply);
    check(writes==before_writes && grants==before_grants,"rejected addresses/permissions have no target side effects");
    per_ready=0;command(8'h20,32'h1a102080,0,0,4,reply);per_ready=1;
    inject_error=1;command(8'h20,32'h1c000040,0,0,9,reply);inject_error=0;
    // Revoke PER after target acceptance; the accepted response still belongs to this request.
    response_allow=0;
    next_seq=next_seq+1;commands=commands+1;
    dr_scan({1'b0,frame(8'h20,next_seq,32'h1a102080,0,0)},129,scan_result);
    // Update-DR has only just launched TCK -> SYS; let the real CDC admit it.
    repeat(16)@(negedge sys_clk);
    check(pending,"PER transaction was accepted");
    per_ready=0;response_allow=1;idle(40);
    get_reply(8'h20,next_seq,32'h1a102080,0,reply);per_ready=1;idle(8);
    grant_allow=0;
    before_grants=grants;
    command(8'h20,32'h1c000040,0,0,5,reply);
    check(grants==before_grants,"grant timeout did not access target");grant_allow=1;

    // Stop SYS before a write: TCK must time out, keep ownership, then drain exactly one late write.
    @(negedge sys_clk);sys_run=0;
    before_writes=writes;
    next_seq=next_seq+1;commands=commands+1;
    dr_scan({1'b0,frame(8'h21,next_seq,32'h1c000040,32'h2468ace0,1)},129,scan_result);
    idle(540);get_reply(8'h21,next_seq,32'h1c000040,5,reply);
    local_read(3,0,value);check(value[3:2]===2'b11,"timed out request retains its physical slot");
    dr_scan({1'b0,frame(8'h10,next_seq+1,0,0,0)},129,scan_result);
    get_reply(8'h10,next_seq+1,0,1,reply);
    sys_run=1;idle(100);
    local_read(6,0,value);check(value===1,"late completion counted exactly once");
    local_read(3,0,value);check(value[2]===0,"late response handshake drains slot");
    check(writes==before_writes+1 && memory_word===32'h2468ace0,"timed-out write executes at most once");
    command(8'h20,32'h1c000040,0,0,0,reply);check(reply[31:0]===32'h2468ace0,"new command after late drain");

    // Business reset and TAP reset preserve committed caches; stale is explicit.
    bus_reset_n=0;idle(20);
    local_read(3,0,value);check(value[6]===1 && value[5:4]===2'b11,"business reset preserves caches and sets stale");
    local_read(32'h104,0,value);check(value===snap_word,"snapshot retained across business reset");
    trst_n=0;#23;trst_n=1;tap_reset();ir_scan(10'h3ea);
    local_read(32'h104,0,value);check(value===snap_word,"snapshot retained across physical TRST");
    local_read(32'h202,0,value);check(value===trace_count,"trace retained across physical TRST");
    bus_reset_n=1;idle(40);
    command(8'h10,0,0,0,0,reply);
    local_read(32'h101,0,value);check(value>=1,"new reset epoch visible");
    // INIT is the deliberate destructive operation, unlike normal TAP reconnection.
    bus_reset_n=0;
    dr_scan({1'b0,frame(8'h01,32'h201,0,32'h494e4954,0)},129,scan_result);
    idle(80);local_read(3,0,value);check(value[5:4]===0,"explicit re-INIT invalidates both caches");
    check(!fll_bypass,"diagnostic operations leave normal FLL selection unchanged");
    $display("JTAG_DIAG_MERGE_PASS checks=%0d commands=%0d grants=%0d writes=%0d",checks,commands,grants,writes);
    $finish;
  end
  initial begin #10ms;$fatal(1,"JTAG watchdog");end
endmodule
