`timescale 1ns/1ps
// White-box ROUTER UNIT test: real kws_fe_axi_top routing and SRAM adapters,
// MOCK local core/transport request ports. This is NOT FE numeric integration.
// Only producer request/consumer-ready ports are forced. Memory contents,
// responses, response_select_q and expected values are never forced.
module kws_fe_bank_route_tb;
  logic clk=0;always #5 clk=~clk;
  logic rst_n=0,flush=0;
  logic core_mode=1,cq=0,cw=0,cr=0,tq=0,tr=0;
  logic [2:0] cbank=0;
  logic [11:0] caddr=0,taddr=0;
  logic [63:0] cdata=0;
  logic [47:0] ctag=0;
  logic [63:0] shadow[0:4][0:4039];
  bit initialized[0:4][0:4039];
  bit live=0,expected_core=0,expected_error=0,held=0,negative_used=0;
  integer expected_bank=0;
  logic [63:0] expected_data=0;
  logic [47:0] expected_tag=0;
  logic [112:0] held_payload;
  bit held_core;
  logic [31:0] rng;
  logic [4:0] bank_hits=0;
  wire [3:0] bank_ready_observed;
  integer seed=1,bad_expect=0,accepted=0,completed=0,cancelled=0;
  integer core_completed=0,transport_completed=0,error_responses=0;
  integer flushes=0,resets=0,live_bank_changes=0,latency_checks=0,stalls=0,handoffs=0;

  kws_fe_axi_top #(.SHARE_WORKSPACE(1'b0)) dut(
    .clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.abort_i(1'b0),
    .cfg_valid_i(1'b0),.cfg_ready_o(),.cfg_index_i(3'd0),.cfg_data_i(128'd0),.cfg_error_o(),
    .job_valid_i(1'b0),.job_ready_o(),.pcm_base_i(64'd0),.feature_base_i(64'd0),.epoch_i(16'd0),
    .descriptor_count_i(4'd5),.frame_count_i(8'd101),.multiplier_i(32'd1233805362),.shift_i(6'd47),
    .busy_o(),.done_valid_o(),.done_ready_i(1'b0),.status_o(),.detail_o(),.error_address_o(),.epoch_o(),
    .feature_valid_o(),.axi_outstanding_o(),.poisoned_o(),
    .m_axi_arid(),.m_axi_araddr(),.m_axi_arlen(),.m_axi_arsize(),.m_axi_arburst(),
    .m_axi_arlock(),.m_axi_arcache(),.m_axi_arprot(),.m_axi_arqos(),.m_axi_arvalid(),.m_axi_arready(1'b0),
    .m_axi_rid(1'b0),.m_axi_rdata(64'd0),.m_axi_rresp(2'd0),.m_axi_rlast(1'b0),.m_axi_rvalid(1'b0),.m_axi_rready(),
    .m_axi_awid(),.m_axi_awaddr(),.m_axi_awlen(),.m_axi_awsize(),.m_axi_awburst(),
    .m_axi_awlock(),.m_axi_awcache(),.m_axi_awprot(),.m_axi_awqos(),.m_axi_awvalid(),.m_axi_awready(1'b0),
    .m_axi_wdata(),.m_axi_wstrb(),.m_axi_wlast(),.m_axi_wvalid(),.m_axi_wready(1'b0),
    .m_axi_bid(1'b0),.m_axi_bresp(2'd0),.m_axi_bvalid(1'b0),.m_axi_bready()
  );

  function automatic integer depth(input integer bank_id);
    case(bank_id) 0,1:depth=512;2:depth=257;3:depth=40;default:depth=4040;endcase
  endfunction

  // All expected data comes from accepted requests in this independent model.
  // Reset/flush cancel the response, but do not undo a previously accepted write.
  task automatic enqueue(input bit is_core,input integer bank_id,address,
                         input bit write_op,input logic [63:0] data,input logic [47:0] tag);
    begin
      if(live) $fatal(1,"FE_BANK_ROUTE multiple outstanding request");
      live=1;expected_core=is_core;expected_bank=bank_id;expected_tag=tag;
      expected_error=address>=depth(bank_id);expected_data=0;
      if(!expected_error) begin
        if(write_op) begin
          shadow[bank_id][address]=bank_id==4?{56'd0,data[7:0]}:data;
          initialized[bank_id][address]=1;
        end else begin
          if(!initialized[bank_id][address]) $fatal(1,"FE_BANK_ROUTE undefined shadow read");
          expected_data=shadow[bank_id][address];
        end
      end
      if(bad_expect!=0&&!write_op&&!negative_used) begin expected_data^=64'd1;negative_used=1;end
      accepted++;bank_hits[bank_id]=1;
    end
  endtask
  task automatic consume(input bit is_core,input logic [63:0] data,
                         input logic [47:0] tag,input logic error);
    begin
      if(!live||is_core!==expected_core||data!==expected_data||tag!==expected_tag||error!==expected_error)
        $fatal(1,"FE_BANK_ROUTE oracle mismatch core=%0d bank=%0d data=%h expected=%h tag=%h expected_tag=%h error=%b expected_error=%b",
          is_core,expected_bank,data,expected_data,tag,expected_tag,error,expected_error);
      if(is_core) core_completed++;else transport_completed++;
      if(error) error_responses++;
      live=0;completed++;
    end
  endtask

  // Passive ready checks are based on the independently tracked accepted bank,
  // not the DUT's select value. A non-selected SRAM never receives local ready.
  for(genvar g=0;g<4;g++) begin: ready_checks
    assign bank_ready_observed[g]=dut.private_workspace.banks[g].mem.rsp_ready_i;
  end
  always @(posedge clk) begin: scoreboard
    logic [4:0] expected_select;
    logic [112:0] payload;
    bit visible,response_ready;
    if(!rst_n||flush) begin
      if(live) cancelled++;
      live=0;held=0;
      if(dut.rv||dut.fv||dut.qr||dut.fr) $fatal(1,"FE_BANK_ROUTE active handshake during reset/flush");
    end else begin
      expected_select=live&&expected_core?(5'b00001<<expected_bank):5'b0;
      if(dut.response_select_q!==expected_select) $fatal(1,"FE_BANK_ROUTE accepted bank not locked");
      for(integer g=0;g<4;g++)
        if(bank_ready_observed[g]!==(core_mode&&cr&&live&&expected_core&&expected_bank==g))
          $fatal(1,"FE_BANK_ROUTE non-selected bank ready bank=%0d",g);
      if(core_mode) begin
        if(dut.features.rsp_ready_i!==(cr&&live&&expected_core&&expected_bank==4))
          $fatal(1,"FE_BANK_ROUTE non-selected feature bank ready");
      end else if(dut.features.rsp_ready_i!==tr) $fatal(1,"FE_BANK_ROUTE transport ready route changed");
      if(dut.rv&&dut.fv) $fatal(1,"FE_BANK_ROUTE overlapping consumers");
      visible=core_mode?dut.rv:dut.fv;response_ready=core_mode?cr:tr;
      payload=core_mode?{dut.err,dut.rt,dut.rd}:{dut.merror[4],dut.mtag[4],56'd0,dut.byte_data};
      if(held&&(!visible||core_mode!==held_core||payload!==held_payload))
        $fatal(1,"FE_BANK_ROUTE stalled response changed");
      held=visible&&!response_ready;held_payload=payload;held_core=core_mode;if(held) stalls++;
      if(dut.rv&&cr) consume(1,dut.rd,dut.rt,dut.err);
      if(dut.fv&&tr) consume(0,{56'd0,dut.byte_data},dut.mtag[4],dut.merror[4]);
      if(core_mode&&cq&&dut.qr) enqueue(1,cbank,caddr,cw,cdata,ctag);
      if(!core_mode&&tq&&dut.fr) enqueue(0,4,taddr,0,64'd0,{36'd0,taddr});
      if(accepted!=completed+cancelled+(live?1:0)) $fatal(1,"FE_BANK_ROUTE transaction conservation");
    end
  end

  task automatic drive_request(input integer bank_id,address,input bit write_op,input logic [63:0] data);
    begin
      @(negedge clk);
      if(live||dut.rv||dut.fv||dut.response_select_q!=0) $fatal(1,"FE_BANK_ROUTE request before drain");
      core_mode=1;tq=0;tr=0;cr=0;
      cbank=3'(bank_id);caddr=12'(address);cw=write_op;cdata=data;
      rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};
      ctag={8'hb7,8'(bank_id),rng};cq=1;
      @(posedge clk);if(!dut.qr) $fatal(1,"FE_BANK_ROUTE idle SRAM not ready");
      @(negedge clk);cq=0;
      if(!dut.rv) $fatal(1,"FE_BANK_ROUTE added response cycle");latency_checks++;
      // A producer is free to change request payload when its valid is low.
      // The already accepted response must keep the original bank and tag.
      cbank=3'((bank_id+1)%5);caddr=12'hfff;cw=!write_op;cdata=~data;ctag=~ctag;
      live_bank_changes++;
    end
  endtask
  task automatic core_access(input integer bank_id,address,input bit write_op,input logic [63:0] data);
    begin
      drive_request(bank_id,address,write_op,data);
      repeat(3) @(negedge clk);cr=1;
      @(posedge clk);if(!dut.rv) $fatal(1,"FE_BANK_ROUTE missing held response");
      @(negedge clk);cr=0;
      if(live||dut.rv||dut.response_select_q!=0) $fatal(1,"FE_BANK_ROUTE local response did not clear owner");
    end
  endtask
  task automatic cancel_write(input integer bank_id,input bit reset_case);
    integer address;
    logic [63:0] value;
    begin
      address=reset_case?2:1;
      value=64'hf1e2d3c4b5a60000|(64'(bank_id)<<8)|64'(address);
      drive_request(bank_id,address,1,value);
      repeat(2) @(negedge clk);
      if(reset_case) begin rst_n=0;resets++;end
      else begin flush=1;flushes++;end
      @(negedge clk);rst_n=1;flush=0;
      repeat(4) @(negedge clk);
      if(live||dut.rv||dut.fv||dut.response_select_q!=0||(|dut.mvalid))
        $fatal(1,"FE_BANK_ROUTE stale after common reset/flush");
      core_access(bank_id,address,0,0);
    end
  endtask
  task automatic transport_access(input integer address);
    begin
      @(negedge clk);
      if(live||dut.rv||dut.fv||dut.response_select_q!=0) $fatal(1,"FE_BANK_ROUTE transport took live core owner");
      core_mode=0;cq=0;cr=0;taddr=12'(address);tq=1;tr=0;handoffs++;
      @(posedge clk);if(!dut.fr) $fatal(1,"FE_BANK_ROUTE feature transport not ready");
      @(negedge clk);tq=0;
      if(!dut.fv||dut.rv||dut.response_select_q!=0) $fatal(1,"FE_BANK_ROUTE transport route or latency changed");
      latency_checks++;taddr=12'hfff;
      repeat(3) @(negedge clk);tr=1;
      @(posedge clk);if(!dut.fv) $fatal(1,"FE_BANK_ROUTE missing feature transport response");
      @(negedge clk);tr=0;
      if(live||dut.fv||dut.rv||dut.response_select_q!=0) $fatal(1,"FE_BANK_ROUTE transport did not drain");
      core_mode=1;handoffs++;
    end
  endtask

  initial begin
    if($value$plusargs("SEED=%d",seed)) begin end
    if($value$plusargs("BAD_EXPECT=%d",bad_expect)) begin end
    rng=seed==0?32'd1:32'(seed);
    for(integer b=0;b<5;b++) for(integer aidx=0;aidx<4040;aidx++) initialized[b][aidx]=0;
    // Mock only the local request/consumer ports of the inactive core and
    // transport. Real SRAM requests/responses and routing remain the DUT.
    force dut.cb=core_mode;
    force dut.q=cq;force dut.w=cw;force dut.bank=cbank;force dut.addr=caddr;
    force dut.data=cdata;force dut.tag=ctag;force dut.rr=cr;
    force dut.fq=tq;force dut.faddr=taddr;force dut.fa=tr;
    repeat(3) @(negedge clk);rst_n=1;
    for(integer b=0;b<5;b++) begin
      core_access(b,0,1,64'hfedcba9876543200|64'(b));
      core_access(b,0,0,0);if(b==4) transport_access(0);
      core_access(b,depth(b)-1,1,64'h0123456789abcc00|64'(b));
      core_access(b,depth(b)-1,0,0);if(b==4) transport_access(depth(b)-1);
      core_access(b,depth(b),0,0);
      core_access(b,depth(b),1,64'hffffffffffffffff);
      core_access(b,0,0,0);
    end
    for(integer b=0;b<5;b++) begin
      cancel_write(b,0);if(b==4) transport_access(1);
      cancel_write(b,1);if(b==4) transport_access(2);
    end
    repeat(3) @(negedge clk);
    if(accepted!=59||completed!=49||cancelled!=10||core_completed!=45||transport_completed!=4||
       error_responses!=10||flushes!=5||resets!=5||live_bank_changes!=55||latency_checks!=59||
       handoffs!=8||bank_hits!=31||stalls<147||live||dut.response_select_q!=0||(|dut.mvalid))
      $fatal(1,"FE_BANK_ROUTE incomplete matrix accepted=%0d completed=%0d cancelled=%0d core=%0d transport=%0d stalls=%0d",
        accepted,completed,cancelled,core_completed,transport_completed,stalls);
    release dut.cb;release dut.q;release dut.w;release dut.bank;release dut.addr;
    release dut.data;release dut.tag;release dut.rr;release dut.fq;release dut.faddr;release dut.fa;
    $display("FE_BANK_ROUTE_PASS accepted=59 completed=49 cancelled=10 core=45 transport=4 errors=10 banks=5 flush=5 reset=5 live_bank=55 latency_checks=59 handoffs=8 pending=0");
    $display("FE_BANK_ROUTE_COVER response_stalls=%0d scope=mock_core_transport_real_ram_router",stalls);
    $finish;
  end
  initial begin #100000;$fatal(1,"FE_BANK_ROUTE TB watchdog");end
endmodule
