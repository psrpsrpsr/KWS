`timescale 1ns/1ps
// WORKSPACE ROUTER UNIT test: real shared SRAM/router, MOCK core/transport
// producers. Patterned lifecycle traffic is not FE arithmetic or PCM validation.
// The independent shadow uses PHYSICAL storage; logical limits are checked
// separately. Neither RAM contents nor responses nor DUT ownership are forced.
module kws_fe_workspace_alias_tb;
  logic clk=0;always #5 clk=~clk;
  logic rst_n=0,flush=0,core_mode=1,cq=0,cw=0,cr=0,tq=0,tr=0;
  logic [2:0] cbank=0;
  logic [11:0] caddr=0,taddr=0;
  logic [63:0] cdata=0;
  logic [47:0] ctag=0;
  logic [63:0] shadow[0:2][0:4039];
  bit initialized[0:2][0:4039];
  logic [29:0] term_ref[0:492];
  logic [31:0] counts[0:1],rng;
  bit live=0,expected_core=0,expected_error=0,held=0,held_core=0,negative_used=0;
  bit phase_check=0;
  integer expected_bank=0,expected_physical=0;
  logic [63:0] expected_data=0,phase_value=0;
  logic [47:0] expected_tag=0;
  logic [112:0] held_payload;
  logic [4:0] bank_hits=0;
  logic [2:0] physical_hits=0;
  wire [2:0] physical_valid,physical_ready;
  integer seed=1,bad_expect=0,accepted=0,completed=0,cancelled=0;
  integer core_completed=0,transport_completed=0,error_responses=0;
  integer flushes=0,resets=0,latency_checks=0,stalls=0,handoffs=0;
  integer live_bank_changes=0,alias_busy_checks=0,invalid_writes=0;
  integer lifecycle_frames=0,phase_reads=0,alias_pairs=0,alias_recoveries=0;

  // Retain the two-scratch comparison configuration. The production default
  // single-scratch lifecycle has its own independent in-place test.
  kws_fe_axi_top #(.SHARE_WORKSPACE(1'b1),.SINGLE_SCRATCH(1'b0)) dut(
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
  for(genvar g=0;g<2;g++) begin: observe_physical
    assign physical_valid[g]=dut.shared_workspace.banks[g].mem.rsp_valid_o;
    assign physical_ready[g]=dut.shared_workspace.banks[g].mem.rsp_ready_i;
  end
  assign physical_valid[2]=dut.features.rsp_valid_o;
  assign physical_ready[2]=dut.features.rsp_ready_i;

  function automatic integer depth(input integer b);
    case(b) 0,1:depth=512;2:depth=257;3:depth=40;4:depth=4040;default:depth=0;endcase
  endfunction
  function automatic integer physical(input integer b);
    case(b) 0,2:physical=0;1,3:physical=1;4:physical=2;default:physical=-1;endcase
  endfunction
  function automatic integer reverse9(input integer a);
    integer v;
    begin v=0;for(integer k=0;k<9;k++)v=(v<<1)|((a>>k)&1);reverse9=v;end
  endfunction
  function automatic logic [63:0] pattern(input integer stamp,stage,address);
    pattern=64'hd3a5967800000000^(64'(stamp)<<40)^(64'(stage)<<32)^
            (64'(address)<<8)^64'((stamp*29+stage*7+address)&255);
  endfunction

  task automatic enqueue(input bit is_core,input integer b,a,input bit wr,
                         input logic [63:0] data,input logic [47:0] tag);
    integer p;
    begin
      if(live||b<0||b>4) $fatal(1,"FE_WORKSPACE_ALIAS invalid request ownership");
      p=physical(b);live=1;expected_core=is_core;expected_bank=b;expected_physical=p;
      expected_error=a>=depth(b);expected_data=0;expected_tag=tag;
      if(expected_error) begin if(wr)invalid_writes++;end
      else if(wr) begin shadow[p][a]=b==4?{56'd0,data[7:0]}:data;initialized[p][a]=1;end
      else begin
        if(!initialized[p][a]) $fatal(1,"FE_WORKSPACE_ALIAS undefined physical shadow read");
        expected_data=shadow[p][a];
        if(phase_check) begin
          if(expected_data!==phase_value) $fatal(1,"FE_WORKSPACE_ALIAS patterned lifecycle source lost");
          phase_reads++;
        end
      end
      if(bad_expect!=0&&!wr&&!expected_error&&!negative_used) begin expected_data^=64'd1;negative_used=1;end
      accepted++;bank_hits[b]=1;physical_hits[p]=1;
    end
  endtask
  task automatic consume(input bit is_core,input logic [63:0] data,
                         input logic [47:0] tag,input logic error);
    begin
      if(!live||is_core!==expected_core||data!==expected_data||tag!==expected_tag||error!==expected_error)
        $fatal(1,"FE_WORKSPACE_ALIAS oracle mismatch core=%0d logical=%0d physical=%0d data=%h expected=%h tag=%h expected_tag=%h error=%b expected_error=%b",
          is_core,expected_bank,expected_physical,data,expected_data,tag,expected_tag,error,expected_error);
      if(is_core)core_completed++;else transport_completed++;
      if(error)error_responses++;
      completed++;live=0;
    end
  endtask
  always @(posedge clk) begin: scoreboard
    logic [4:0] expected_select;
    logic [112:0] payload;
    bit visible,response_ready,want_ready;
    if(!rst_n||flush) begin
      if(live)cancelled++;
      live=0;held=0;
      if(dut.rv||dut.fv||dut.qr||dut.fr||(|physical_valid))
        $fatal(1,"FE_WORKSPACE_ALIAS active response during reset/flush");
    end else begin
      expected_select=live&&expected_core?(5'b00001<<expected_bank):5'b0;
      if(dut.response_select_q!==expected_select) $fatal(1,"FE_WORKSPACE_ALIAS logical owner changed");
      if((physical_valid&(physical_valid-3'd1))!=0) $fatal(1,"FE_WORKSPACE_ALIAS multiple physical responses");
      for(integer p=0;p<3;p++) begin
        want_ready=p==2&&!core_mode?tr:(core_mode&&cr&&live&&expected_core&&expected_physical==p);
        if(physical_ready[p]!==want_ready) $fatal(1,"FE_WORKSPACE_ALIAS wrong physical response ready");
      end
      if(dut.rv&&dut.fv) $fatal(1,"FE_WORKSPACE_ALIAS overlapping consumers");
      visible=core_mode?dut.rv:dut.fv;response_ready=core_mode?cr:tr;
      payload=core_mode?{dut.err,dut.rt,dut.rd}:{dut.merror[4],dut.mtag[4],56'd0,dut.byte_data};
      if(held&&(!visible||core_mode!==held_core||payload!==held_payload))
        $fatal(1,"FE_WORKSPACE_ALIAS stalled response changed");
      held=visible&&!response_ready;held_payload=payload;held_core=core_mode;if(held)stalls++;
      if(live&&expected_core&&expected_bank<4&&cbank<4&&physical(cbank)==expected_physical) begin
        if(dut.qr) $fatal(1,"FE_WORKSPACE_ALIAS busy alias accepted another request");
        alias_busy_checks++;
      end
      if(dut.rv&&cr)consume(1,dut.rd,dut.rt,dut.err);
      if(dut.fv&&tr)consume(0,{56'd0,dut.byte_data},dut.mtag[4],dut.merror[4]);
      if(core_mode&&cq&&dut.qr)enqueue(1,cbank,caddr,cw,cdata,ctag);
      if(!core_mode&&tq&&dut.fr)enqueue(0,4,taddr,0,0,{36'd0,taddr});
      if(accepted!=completed+cancelled+(live?1:0)) $fatal(1,"FE_WORKSPACE_ALIAS transaction conservation");
    end
  end

  task automatic drive_request(input integer b,a,input bit wr,input logic [63:0] data);
    begin
      @(negedge clk);
      if(live||dut.rv||dut.fv||dut.response_select_q!=0) $fatal(1,"FE_WORKSPACE_ALIAS request before drain");
      core_mode=1;tq=0;tr=0;cr=0;cbank=3'(b);caddr=12'(a);cw=wr;cdata=data;
      rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};
      ctag={8'ha7,8'(b),16'(accepted),16'(rng)};cq=1;
      @(posedge clk);if(!dut.qr) $fatal(1,"FE_WORKSPACE_ALIAS idle SRAM not ready");
      @(negedge clk);cq=0;
      if(!dut.rv) $fatal(1,"FE_WORKSPACE_ALIAS added response cycle");latency_checks++;
      // Change to the other logical name of the SAME physical RAM first.
      cbank=3'(b<4?(b^2):0);caddr=12'hfff;cw=!wr;cdata=~data;ctag=~ctag;
      live_bank_changes++;
    end
  endtask
  task automatic core_access(input integer b,a,input bit wr,input logic [63:0] data);
    begin
      drive_request(b,a,wr,data);
      repeat(1+integer'(rng[1:0])) @(negedge clk);
      // Also switch to another physical bank while holding this response.
      cbank=3'((b+1)%5);ctag=~ctag;live_bank_changes++;
      @(negedge clk);cr=1;
      @(posedge clk);if(!dut.rv) $fatal(1,"FE_WORKSPACE_ALIAS missing held response");
      @(negedge clk);cr=0;
      if(live||dut.rv||dut.response_select_q!=0) $fatal(1,"FE_WORKSPACE_ALIAS response did not retire");
    end
  endtask
  task automatic phase_read(input integer b,a,input logic [63:0] value);
    begin phase_check=1;phase_value=value;core_access(b,a,0,0);phase_check=0;end
  endtask
  task automatic transport_access(input integer a);
    begin
      @(negedge clk);
      if(live||dut.rv||dut.fv||dut.response_select_q!=0) $fatal(1,"FE_WORKSPACE_ALIAS transport owner conflict");
      core_mode=0;cq=0;cr=0;taddr=12'(a);tq=1;tr=0;handoffs++;
      @(posedge clk);if(!dut.fr) $fatal(1,"FE_WORKSPACE_ALIAS feature transport not ready");
      @(negedge clk);tq=0;
      if(!dut.fv||dut.rv||dut.response_select_q!=0) $fatal(1,"FE_WORKSPACE_ALIAS transport latency/owner");
      latency_checks++;taddr=12'hfff;
      repeat(3) @(negedge clk);tr=1;
      @(posedge clk);if(!dut.fv) $fatal(1,"FE_WORKSPACE_ALIAS transport response missing");
      @(negedge clk);tr=0;
      if(live||dut.fv||dut.rv||dut.response_select_q!=0) $fatal(1,"FE_WORKSPACE_ALIAS transport failed drain");
      core_mode=1;handoffs++;
    end
  endtask
  task automatic cancel_write(input integer b,input bit reset_case,input bit invalid_case);
    integer a,read_bank;
    begin
      a=invalid_case?depth(b):(reset_case?3:2);read_bank=b<4?(b^2):4;
      drive_request(b,a,1,pattern(20+b,reset_case,a));
      repeat(2) @(negedge clk);
      if(reset_case)begin rst_n=0;resets++;end else begin flush=1;flushes++;end
      @(negedge clk);rst_n=1;flush=0;
      repeat(4) @(negedge clk);
      if(live||dut.rv||dut.fv||dut.response_select_q!=0||(|physical_valid))
        $fatal(1,"FE_WORKSPACE_ALIAS stale after reset/flush");
      core_access(read_bank,a,0,0);alias_recoveries++;
      if(invalid_case)core_access(read_bank,0,0,0);
      if(b==4)transport_access(a);
    end
  endtask
  task automatic alias_pair(input integer low_bank);
    integer high_bank,limit,bad_addr;
    begin
      high_bank=low_bank+2;limit=depth(high_bank);
      core_access(low_bank,0,1,pattern(30,low_bank,0));core_access(high_bank,0,0,0);
      core_access(high_bank,0,1,pattern(31,high_bank,0));core_access(low_bank,0,0,0);
      core_access(low_bank,limit,1,pattern(32,low_bank,limit));
      core_access(low_bank,511,1,pattern(33,low_bank,511));
      for(integer k=0;k<4;k++)begin
        case(k)0:bad_addr=limit;1:bad_addr=511;2:bad_addr=512;default:bad_addr=4095;endcase
        core_access(high_bank,bad_addr,1,64'hffffffffffffffff);
        core_access(high_bank,bad_addr,0,0);
        core_access(low_bank,0,0,0);core_access(low_bank,limit,0,0);core_access(low_bank,511,0,0);
      end
      alias_pairs++;
    end
  endtask
  // Token-valued traffic preserves actual bank/address lifetime and the 493
  // frozen term addresses. It deliberately does not model FFT/Mel arithmetic.
  task automatic lifecycle(input integer frame,stamp);
    integer a,b,half_size,src,dst,bin;
    begin
      for(integer i=0;i<512;i++)begin a=reverse9(i);core_access(0,a,1,pattern(stamp,0,a));end
      for(integer stage=1;stage<=9;stage++)begin
        half_size=1<<(stage-1);src=(stage-1)%2;dst=stage%2;
        for(integer base=0;base<512;base+=2*half_size)for(integer k=0;k<half_size;k++)begin
          a=base+k;b=a+half_size;
          phase_read(src,a,pattern(stamp,stage-1,a));phase_read(src,b,pattern(stamp,stage-1,b));
          core_access(dst,a,1,pattern(stamp,stage,a));core_access(dst,b,1,pattern(stamp,stage,b));
        end
      end
      for(integer i=0;i<257;i++)begin phase_read(1,i,pattern(stamp,9,i));core_access(2,i,1,pattern(stamp,10,i));end
      for(integer t=0;t<493;t++)begin bin=integer'(term_ref[t][29:21]);phase_read(2,bin,pattern(stamp,10,bin));end
      for(integer band=0;band<40;band++)core_access(3,band,1,pattern(stamp,11,band));
      for(integer band=0;band<40;band++)begin
        phase_read(3,band,pattern(stamp,11,band));core_access(4,frame*40+band,1,pattern(stamp,12,band));
      end
      core_access(4,4039,0,0);lifecycle_frames++;
    end
  endtask

  initial begin
    if($value$plusargs("SEED=%d",seed))begin end
    if($value$plusargs("BAD_EXPECT=%d",bad_expect))begin end
    if(seed<=0)$fatal(1,"FE_WORKSPACE_ALIAS invalid seed");rng=32'(seed);
    $readmemh("energy_counts.mem",counts);$readmemh("mel_terms.mem",term_ref);
    if(counts[0]!==232||counts[1]!==1609)$fatal(1,"FE_WORKSPACE_ALIAS fixture counts");
    for(integer t=0;t<493;t++)
      if((^term_ref[t]===1'bx)||term_ref[t][29:21]>256||term_ref[t][20:15]>39||term_ref[t][14:0]==0)
        $fatal(1,"FE_WORKSPACE_ALIAS invalid frozen term");
    if(term_ref[492][29:21]!==255||term_ref[492][20:15]!==39)$fatal(1,"FE_WORKSPACE_ALIAS fixture tail");
    for(integer p=0;p<3;p++)for(integer a=0;a<4040;a++)initialized[p][a]=0;
    force dut.cb=core_mode;force dut.q=cq;force dut.w=cw;force dut.bank=cbank;force dut.addr=caddr;
    force dut.data=cdata;force dut.tag=ctag;force dut.rr=cr;
    force dut.fq=tq;force dut.faddr=taddr;force dut.fa=tr;
    repeat(3) @(negedge clk);rst_n=1;
    for(integer b=0;b<5;b++)begin
      core_access(b,0,1,pattern(1,b,0));core_access(b,0,0,0);
      core_access(b,depth(b)-1,1,pattern(2,b,depth(b)-1));core_access(b,depth(b)-1,0,0);
      core_access(b,depth(b),0,0);core_access(b,depth(b),1,64'hffffffffffffffff);core_access(b,0,0,0);
    end
    core_access(0,256,0,0);core_access(1,39,0,0);
    alias_pair(0);alias_pair(1);
    lifecycle(0,1);lifecycle(1,2);
    for(integer band=0;band<40;band++)phase_read(4,band,pattern(1,12,band)&64'hff);
    lifecycle(0,3);
    for(integer a=0;a<80;a++)transport_access(a);
    transport_access(4039);transport_access(4040);transport_access(4095);
    for(integer b=0;b<5;b++)begin cancel_write(b,0,0);cancel_write(b,1,0);end
    for(integer b=2;b<4;b++)begin cancel_write(b,0,1);cancel_write(b,1,1);end
    repeat(3) @(negedge clk);
    if(accepted!=32814||completed!=32800||cancelled!=14||core_completed!=32715||transport_completed!=85||
       error_responses!=28||flushes!=7||resets!=7||latency_checks!=32814||handoffs!=170||
       live_bank_changes!=65444||invalid_writes!=17||lifecycle_frames!=3||phase_reads!=16234||
       alias_pairs!=2||alias_recoveries!=14||bank_hits!=31||physical_hits!=7||stalls==0||alias_busy_checks==0||
       live||dut.response_select_q!=0||(|physical_valid))
      $fatal(1,"FE_WORKSPACE_ALIAS incomplete matrix accepted=%0d completed=%0d cancelled=%0d core=%0d transport=%0d errors=%0d livebank=%0d invalidwrites=%0d phases=%0d",
        accepted,completed,cancelled,core_completed,transport_completed,error_responses,live_bank_changes,invalid_writes,phase_reads);
    release dut.cb;release dut.q;release dut.w;release dut.bank;release dut.addr;
    release dut.data;release dut.tag;release dut.rr;release dut.fq;release dut.faddr;release dut.fa;
    $display("FE_WORKSPACE_ALIAS_PASS accepted=32814 completed=32800 cancelled=14 core=32715 transport=85 errors=28 pending=0");
    $display("FE_WORKSPACE_ALIAS_COUNTS logical_banks=5 physical_banks=3 aliases=2 lifecycle_frames=3 phase_reads=16234 invalid_writes=17 recoveries=14 flush=7 reset=7 latency_checks=32814 handoffs=170 live_bank=65444");
    $display("FE_WORKSPACE_ALIAS_COVER response_stalls=%0d alias_busy=%0d scope=mock_core_transport_real_shared_ram_router",stalls,alias_busy_checks);
    $finish;
  end
  initial begin repeat(1000000)@(posedge clk);$fatal(1,"FE_WORKSPACE_ALIAS TB watchdog");end
endmodule
