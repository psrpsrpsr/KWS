`timescale 1ns/1ps
// ROUTER/LIFETIME UNIT: real single scratch SRAM and feature SRAM, MOCK local
// core/transport producers. Token generations are NOT numerical FFT/Mel/PCM.
// The independent consumer ledger retires reads at RESPONSE acceptance, and
// rejects any in-place overwrite before the previous generation's last use.
module kws_fe_workspace_inplace_tb;
  logic clk=0;always #5 clk=~clk;
  logic rst_n=0,flush=0,core_mode=1,cq=0,cw=0,cr=0,tq=0,tr=0;
  logic [2:0] cbank=0;
  logic [11:0] caddr=0,taddr=0;
  logic [63:0] cdata=0;
  logic [47:0] ctag=0;
  logic [63:0] shadow[0:1][0:4039];
  bit initialized[0:1][0:4039];
  logic [29:0] term_ref[0:492];
  logic [31:0] counts[0:1],rng;
  integer generation[0:511],remaining[0:511];
  bit live=0,expected_core=0,expected_error=0,expected_write=0;
  bit held=0,held_core=0,request_held=0,negative_used=0,phase_check=0,lifetime_active=0;
  integer expected_bank=0,expected_physical=0,expected_address=0;
  integer phase_id=0,phase_stage=0,mel_unread=0;
  logic [63:0] expected_data=0,phase_value=0;
  logic [47:0] expected_tag=0;
  logic [112:0] held_payload;
  logic [127:0] held_request;
  logic [4:0] bank_hits=0;
  logic [1:0] physical_hits=0;
  wire [1:0] physical_valid,physical_ready;
  integer seed=1,bad_expect=0,early_overwrite=0;
  integer accepted=0,completed=0,cancelled=0,core_completed=0,transport_completed=0,error_responses=0;
  integer flushes=0,resets=0,latency_checks=0,stalls=0,request_stalls=0,handoffs=0;
  integer live_bank_changes=0,alias_busy_checks=0,invalid_writes=0;
  integer lifecycle_frames=0,phase_reads=0,alias_checks=0,recoveries=0,queued_aliases=0;
  integer fft_stages=0,fft_reads=0,fft_overwrites=0,power_reads=0,power_overwrites=0;
  integer mel_reads=0,mel_overwrites=0,log_reads=0,window_writes=0,feature_writes=0;

  // Exercise production defaults; an accidental default reverting to two
  // scratch memories must fail the cross-alias data/lifetime checks.
  kws_fe_axi_top dut(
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
  assign physical_valid[0]=dut.shared_workspace.banks[0].mem.rsp_valid_o;
  assign physical_ready[0]=dut.shared_workspace.banks[0].mem.rsp_ready_i;
  assign physical_valid[1]=dut.features.rsp_valid_o;
  assign physical_ready[1]=dut.features.rsp_ready_i;

  function automatic integer depth(input integer b);
    case(b)0,1:depth=512;2:depth=257;3:depth=40;4:depth=4040;default:depth=0;endcase
  endfunction
  function automatic integer physical(input integer b);
    physical=b==4?1:0;
  endfunction
  function automatic integer reverse9(input integer a);
    integer v;
    begin v=0;for(integer k=0;k<9;k++)v=(v<<1)|((a>>k)&1);reverse9=v;end
  endfunction
  function automatic integer guard_address(input integer index);
    case(index)0:guard_address=0;1:guard_address=39;2:guard_address=40;3:guard_address=255;
      4:guard_address=256;5:guard_address=257;default:guard_address=511;endcase
  endfunction
  function automatic integer illegal_address(input integer bank,index);
    if(bank<2) case(index)0:illegal_address=512;1:illegal_address=513;2:illegal_address=4094;default:illegal_address=4095;endcase
    else if(bank==2) case(index)0:illegal_address=257;1:illegal_address=511;2:illegal_address=512;default:illegal_address=4095;endcase
    else case(index)0:illegal_address=40;1:illegal_address=256;2:illegal_address=512;default:illegal_address=4095;endcase
  endfunction
  function automatic logic [63:0] pattern(input integer stamp,stage,address);
    pattern=64'hd3a5967800000000^(64'(stamp)<<40)^(64'(stage)<<32)^
            (64'(address)<<8)^64'((stamp*29+stage*7+address)&255);
  endfunction

  task automatic check_lifetime_request(input integer b,a,input bit wr);
    integer partner,old_generation;
    begin
      if(lifetime_active) begin
        if(b==4) begin
          if(wr) begin
            if(phase_id!=4||remaining[a%40]!=0||generation[a%40]!=11)
              $fatal(1,"FE_WORKSPACE_INPLACE feature before log read");
            feature_writes++;
          end
        end else if(phase_id==0) begin
          if(!wr||b!=0||generation[a]!=-1) $fatal(1,"FE_WORKSPACE_INPLACE window initialization");
          generation[a]=0;window_writes++;
        end else begin
          case(phase_id)1:old_generation=phase_stage-1;2:old_generation=9;
            3:old_generation=10;default:old_generation=11;endcase
          if(generation[a]!=old_generation)
            $fatal(1,"FE_WORKSPACE_INPLACE wrong generation phase=%0d stage=%0d address=%0d got=%0d expected=%0d",
              phase_id,phase_stage,a,generation[a],old_generation);
          if(!wr) begin
            if(remaining[a]<=0) $fatal(1,"FE_WORKSPACE_INPLACE duplicate/unplanned source read");
          end else begin
            partner=a^(1<<(phase_stage-1));
            if(remaining[a]!=0||(phase_id==1&&remaining[partner]!=0)||(phase_id==3&&mel_unread!=0))
              $fatal(1,"FE_WORKSPACE_INPLACE overwrite before last read phase=%0d stage=%0d address=%0d remaining=%0d mel_unread=%0d",
                phase_id,phase_stage,a,remaining[a],mel_unread);
            case(phase_id)
              1:begin generation[a]=phase_stage;fft_overwrites++;end
              2:begin generation[a]=10;power_overwrites++;end
              3:begin generation[a]=11;mel_overwrites++;end
              default:$fatal(1,"FE_WORKSPACE_INPLACE unexpected scratch write");
            endcase
          end
        end
      end
    end
  endtask
  task automatic enqueue(input bit is_core,input integer b,a,input bit wr,
                         input logic [63:0] data,input logic [47:0] tag);
    integer p;
    begin
      if(live||b<0||b>4)$fatal(1,"FE_WORKSPACE_INPLACE invalid request ownership");
      p=physical(b);live=1;expected_core=is_core;expected_bank=b;expected_physical=p;
      expected_address=a;expected_write=wr;expected_error=a>=depth(b);expected_data=0;expected_tag=tag;
      if(expected_error)begin if(wr)invalid_writes++;end
      else begin
        check_lifetime_request(b,a,wr);
        if(wr)begin shadow[p][a]=b==4?{56'd0,data[7:0]}:data;initialized[p][a]=1;end
        else begin
          if(!initialized[p][a])$fatal(1,"FE_WORKSPACE_INPLACE undefined physical shadow read address=%0d",a);
          expected_data=shadow[p][a];
          if(phase_check)begin
            if(expected_data!==phase_value)$fatal(1,"FE_WORKSPACE_INPLACE patterned lifecycle source lost");
            phase_reads++;
          end
        end
      end
      if(bad_expect!=0&&!wr&&!expected_error&&!negative_used)begin expected_data^=64'd1;negative_used=1;end
      accepted++;bank_hits[b]=1;physical_hits[p]=1;
    end
  endtask
  task automatic consume(input bit is_core,input logic [63:0] data,
                         input logic [47:0] tag,input logic error);
    begin
      if(!live||is_core!==expected_core||data!==expected_data||tag!==expected_tag||error!==expected_error)
        $fatal(1,"FE_WORKSPACE_INPLACE oracle mismatch core=%0d logical=%0d physical=%0d address=%0d data=%h expected=%h tag=%h expected_tag=%h error=%b expected_error=%b",
          is_core,expected_bank,expected_physical,expected_address,data,expected_data,tag,expected_tag,error,expected_error);
      if(lifetime_active&&!expected_write&&!error&&expected_bank<4)begin
        if(remaining[expected_address]<=0)$fatal(1,"FE_WORKSPACE_INPLACE excess source consumption");
        remaining[expected_address]--;
        case(phase_id)1:fft_reads++;2:power_reads++;3:begin mel_reads++;mel_unread--;end
          4:log_reads++;default:$fatal(1,"FE_WORKSPACE_INPLACE unplanned source response");endcase
      end
      if(is_core)core_completed++;else transport_completed++;
      if(error)error_responses++;
      completed++;live=0;
    end
  endtask
  always @(posedge clk)begin:scoreboard
    logic [4:0] expected_select;
    logic [112:0] payload;
    logic [127:0] request_payload;
    bit visible,response_ready,want_ready;
    if(!rst_n||flush)begin
      if(live)cancelled++;
      live=0;held=0;request_held=0;
      if(dut.rv||dut.fv||dut.qr||dut.fr||(|physical_valid))
        $fatal(1,"FE_WORKSPACE_INPLACE active response during reset/flush");
    end else begin
      expected_select=live&&expected_core?(5'b00001<<expected_bank):5'b0;
      if(dut.response_select_q!==expected_select)$fatal(1,"FE_WORKSPACE_INPLACE logical owner changed");
      if(physical_valid==2'b11)$fatal(1,"FE_WORKSPACE_INPLACE multiple physical responses");
      for(integer p=0;p<2;p++)begin
        want_ready=p==1&&!core_mode?tr:(core_mode&&cr&&live&&expected_core&&expected_physical==p);
        if(physical_ready[p]!==want_ready)$fatal(1,"FE_WORKSPACE_INPLACE wrong physical response ready");
      end
      if(dut.rv&&dut.fv)$fatal(1,"FE_WORKSPACE_INPLACE overlapping consumers");
      visible=core_mode?dut.rv:dut.fv;response_ready=core_mode?cr:tr;
      payload=core_mode?{dut.err,dut.rt,dut.rd}:{dut.merror[4],dut.mtag[4],56'd0,dut.byte_data};
      if(held&&(!visible||core_mode!==held_core||payload!==held_payload))
        $fatal(1,"FE_WORKSPACE_INPLACE stalled response changed");
      held=visible&&!response_ready;held_payload=payload;held_core=core_mode;if(held)stalls++;
      request_payload={cbank,caddr,cw,cdata,ctag};
      if(request_held&&(!cq||request_payload!==held_request))$fatal(1,"FE_WORKSPACE_INPLACE stalled request changed");
      request_held=core_mode&&cq&&!dut.qr;held_request=request_payload;if(request_held)request_stalls++;
      if(live&&expected_core&&expected_bank<4&&cbank<4)begin
        if(dut.qr)$fatal(1,"FE_WORKSPACE_INPLACE busy alias accepted another request");
        alias_busy_checks++;
      end
      if(dut.rv&&cr)consume(1,dut.rd,dut.rt,dut.err);
      if(dut.fv&&tr)consume(0,{56'd0,dut.byte_data},dut.mtag[4],dut.merror[4]);
      if(core_mode&&cq&&dut.qr)enqueue(1,cbank,caddr,cw,cdata,ctag);
      if(!core_mode&&tq&&dut.fr)enqueue(0,4,taddr,0,0,{36'd0,taddr});
      if(accepted!=completed+cancelled+(live?1:0))$fatal(1,"FE_WORKSPACE_INPLACE transaction conservation");
    end
  end

  task automatic drive_request(input integer b,a,input bit wr,input logic [63:0] data);
    begin
      @(negedge clk);
      if(live||dut.rv||dut.fv||dut.response_select_q!=0)$fatal(1,"FE_WORKSPACE_INPLACE request before drain");
      core_mode=1;tq=0;tr=0;cr=0;cbank=3'(b);caddr=12'(a);cw=wr;cdata=data;
      rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};
      ctag={8'ha9,8'(b),16'(accepted),16'(rng)};cq=1;
      @(posedge clk);if(!dut.qr)$fatal(1,"FE_WORKSPACE_INPLACE idle SRAM not ready");
      @(negedge clk);cq=0;
      if(!dut.rv)$fatal(1,"FE_WORKSPACE_INPLACE added response cycle");latency_checks++;
      cbank=3'(b<4?(b+1)%4:0);caddr=12'hfff;cw=!wr;cdata=~data;ctag=~ctag;live_bank_changes++;
    end
  endtask
  task automatic core_access(input integer b,a,input bit wr,input logic [63:0] data);
    begin
      drive_request(b,a,wr,data);
      repeat(1+integer'(rng[1:0]))@(negedge clk);
      cbank=3'(b<4?4:0);ctag=~ctag;live_bank_changes++;
      @(negedge clk);cr=1;
      @(posedge clk);if(!dut.rv)$fatal(1,"FE_WORKSPACE_INPLACE missing held response");
      @(negedge clk);cr=0;
      if(live||dut.rv||dut.response_select_q!=0)$fatal(1,"FE_WORKSPACE_INPLACE response did not retire");
    end
  endtask
  task automatic phase_read(input integer b,a,input logic [63:0] value);
    begin phase_check=1;phase_value=value;core_access(b,a,0,0);phase_check=0;end
  endtask
  task automatic transport_access(input integer a);
    begin
      @(negedge clk);
      if(live||dut.rv||dut.fv||dut.response_select_q!=0)$fatal(1,"FE_WORKSPACE_INPLACE transport owner conflict");
      core_mode=0;cq=0;cr=0;taddr=12'(a);tq=1;tr=0;handoffs++;
      @(posedge clk);if(!dut.fr)$fatal(1,"FE_WORKSPACE_INPLACE feature transport not ready");
      @(negedge clk);tq=0;
      if(!dut.fv||dut.rv||dut.response_select_q!=0)$fatal(1,"FE_WORKSPACE_INPLACE transport latency/owner");
      latency_checks++;taddr=12'hfff;
      repeat(3)@(negedge clk);tr=1;
      @(posedge clk);if(!dut.fv)$fatal(1,"FE_WORKSPACE_INPLACE transport response missing");
      @(negedge clk);tr=0;
      if(live||dut.fv||dut.rv||dut.response_select_q!=0)$fatal(1,"FE_WORKSPACE_INPLACE transport failed drain");
      core_mode=1;handoffs++;
    end
  endtask
  task automatic cancel_response(input bit reset_case);
    begin
      repeat(2)@(negedge clk);
      if(reset_case)begin rst_n=0;resets++;end else begin flush=1;flushes++;end
      @(negedge clk);rst_n=1;flush=0;
      repeat(4)@(negedge clk);
      if(live||dut.rv||dut.fv||dut.response_select_q!=0||(|physical_valid))
        $fatal(1,"FE_WORKSPACE_INPLACE stale after reset/flush");
      recoveries++;
    end
  endtask
  task automatic cancel_write(input integer b,input bit reset_case,input bit invalid_case);
    integer a;
    begin
      a=invalid_case?depth(b):(reset_case?3:2);
      drive_request(b,a,1,pattern(20+b,reset_case,a));cancel_response(reset_case);
      if(invalid_case)begin
        for(integer k=0;k<7;k++)core_access(0,guard_address(k),0,0);
        core_access(b,a,0,0);
      end else if(b<4)begin
        for(integer alias_bank=0;alias_bank<4;alias_bank++)core_access(alias_bank,a,0,0);
      end else begin core_access(4,a,0,0);transport_access(a);end
    end
  endtask
  task automatic cancel_read(input integer b,input bit reset_case);
    begin
      drive_request(b,7,0,0);cancel_response(reset_case);
      if(b<4)core_access((b+1)%4,7,0,0);else transport_access(7);
    end
  endtask
  task automatic queued_alias(input integer b);
    begin
      drive_request(b,7,0,0);
      // A presented next request must remain stable while the old response
      // blocks the single physical RAM. Never create two accepted requests.
      @(negedge clk);cbank=3'((b+1)%4);caddr=7;cw=0;cdata=0;ctag=48'hface00000000|48'(b);cq=1;
      repeat(2)@(negedge clk);
      cr=1;@(posedge clk);if(!dut.rv||dut.qr)$fatal(1,"FE_WORKSPACE_INPLACE queued alias overlap");
      @(negedge clk);cr=0;
      @(posedge clk);if(!dut.qr)$fatal(1,"FE_WORKSPACE_INPLACE queued alias not released");
      @(negedge clk);cq=0;
      if(!dut.rv)$fatal(1,"FE_WORKSPACE_INPLACE queued alias response latency");latency_checks++;
      cbank=4;caddr=12'hfff;ctag=~ctag;live_bank_changes++;
      repeat(2)@(negedge clk);cr=1;
      @(posedge clk);if(!dut.rv)$fatal(1,"FE_WORKSPACE_INPLACE queued alias missing response");
      @(negedge clk);cr=0;
      if(live||dut.rv||dut.response_select_q!=0)$fatal(1,"FE_WORKSPACE_INPLACE queued alias failed drain");
      queued_aliases++;
    end
  endtask

  task automatic lifecycle(input integer frame,stamp);
    integer a,b,src,dst,bin;
    begin
      lifetime_active=1;phase_id=0;
      for(integer i=0;i<512;i++)begin generation[i]=-1;remaining[i]=0;end
      for(integer i=0;i<512;i++)begin a=reverse9(i);core_access(0,a,1,pattern(stamp,0,a));end
      for(integer stage=1;stage<=9;stage++)begin
        phase_id=1;phase_stage=stage;src=(stage-1)%2;dst=stage%2;
        for(integer i=0;i<512;i++)begin
          if(generation[i]!=stage-1)$fatal(1,"FE_WORKSPACE_INPLACE incomplete prior FFT generation");
          remaining[i]=1;
        end
        // Independent bit insertion, not the RTL base/k induction recurrence.
        for(integer pair=0;pair<256;pair++)begin
          a=((pair>>(stage-1))<<stage)|(pair&((1<<(stage-1))-1));b=a^(1<<(stage-1));
          phase_read(src,a,pattern(stamp,stage-1,a));
          if(early_overwrite!=0&&stamp==1&&stage==1&&pair==0)
            core_access(dst,b,1,pattern(stamp,stage,b));
          phase_read(src,b,pattern(stamp,stage-1,b));
          core_access(dst,a,1,pattern(stamp,stage,a));core_access(dst,b,1,pattern(stamp,stage,b));
        end
        for(integer i=0;i<512;i++)if(remaining[i]!=0||generation[i]!=stage)
          $fatal(1,"FE_WORKSPACE_INPLACE incomplete FFT stage");
        fft_stages++;
      end
      phase_id=2;for(integer i=0;i<512;i++)remaining[i]=i<257?1:0;
      for(integer i=0;i<257;i++)begin phase_read(1,i,pattern(stamp,9,i));core_access(2,i,1,pattern(stamp,10,i));end
      for(integer i=0;i<257;i++)if(remaining[i]!=0||generation[i]!=10)$fatal(1,"FE_WORKSPACE_INPLACE incomplete POWER");
      phase_id=3;mel_unread=493;
      for(integer i=0;i<512;i++)remaining[i]=0;
      for(integer t=0;t<493;t++)remaining[integer'(term_ref[t][29:21])]++;
      for(integer t=0;t<493;t++)begin bin=integer'(term_ref[t][29:21]);phase_read(2,bin,pattern(stamp,10,bin));end
      for(integer band=0;band<40;band++)core_access(3,band,1,pattern(stamp,11,band));
      for(integer i=0;i<512;i++)if(remaining[i]!=0)$fatal(1,"FE_WORKSPACE_INPLACE unread Mel input");
      phase_id=4;for(integer i=0;i<512;i++)remaining[i]=i<40?1:0;
      for(integer band=0;band<40;band++)begin
        phase_read(3,band,pattern(stamp,11,band));core_access(4,frame*40+band,1,pattern(stamp,12,band));
      end
      for(integer i=0;i<40;i++)if(remaining[i]!=0)$fatal(1,"FE_WORKSPACE_INPLACE unread LOG input");
      lifetime_active=0;core_access(4,4039,0,0);lifecycle_frames++;
    end
  endtask

  initial begin
    if($value$plusargs("SEED=%d",seed))begin end
    if($value$plusargs("BAD_EXPECT=%d",bad_expect))begin end
    if($value$plusargs("EARLY_OVERWRITE=%d",early_overwrite))begin end
    if(seed<=0)$fatal(1,"FE_WORKSPACE_INPLACE invalid seed");rng=32'(seed);
    $readmemh("energy_counts.mem",counts);$readmemh("mel_terms.mem",term_ref);
    if(counts[0]!==232||counts[1]!==1609)$fatal(1,"FE_WORKSPACE_INPLACE fixture counts");
    for(integer t=0;t<493;t++)
      if((^term_ref[t]===1'bx)||term_ref[t][29:21]>256||term_ref[t][20:15]>39||term_ref[t][14:0]==0)
        $fatal(1,"FE_WORKSPACE_INPLACE invalid frozen term");
    if(term_ref[492][29:21]!==255||term_ref[492][20:15]!==39)$fatal(1,"FE_WORKSPACE_INPLACE fixture tail");
    for(integer p=0;p<2;p++)for(integer a=0;a<4040;a++)initialized[p][a]=0;
    force dut.cb=core_mode;force dut.q=cq;force dut.w=cw;force dut.bank=cbank;force dut.addr=caddr;
    force dut.data=cdata;force dut.tag=ctag;force dut.rr=cr;
    force dut.fq=tq;force dut.faddr=taddr;force dut.fa=tr;
    repeat(3)@(negedge clk);rst_n=1;
    for(integer b=0;b<5;b++)begin
      core_access(b,0,1,pattern(1,b,0));core_access(b,0,0,0);
      core_access(b,depth(b)-1,1,pattern(2,b,depth(b)-1));core_access(b,depth(b)-1,0,0);
      core_access(b,depth(b),0,0);core_access(b,depth(b),1,64'hffffffffffffffff);core_access(b,0,0,0);
    end
    for(integer writer=0;writer<4;writer++)begin
      core_access(writer,7,1,pattern(3,writer,7));
      for(integer reader=0;reader<4;reader++)begin core_access(reader,7,0,0);alias_checks++;end
    end
    for(integer k=0;k<7;k++)core_access(0,guard_address(k),1,pattern(4,0,guard_address(k)));
    for(integer b=0;b<4;b++)for(integer k=0;k<4;k++)begin
      core_access(b,illegal_address(b,k),1,64'hffffffffffffffff);core_access(b,illegal_address(b,k),0,0);
      for(integer g=0;g<7;g++)core_access(0,guard_address(g),0,0);
    end
    core_access(4,0,0,0);core_access(4,4039,0,0);
    lifecycle(0,1);lifecycle(1,2);
    for(integer band=0;band<40;band++)phase_read(4,band,pattern(1,12,band)&64'hff);
    lifecycle(0,3);
    for(integer a=0;a<80;a++)transport_access(a);
    transport_access(4039);transport_access(4040);transport_access(4095);
    for(integer b=0;b<5;b++)begin cancel_write(b,0,0);cancel_write(b,1,0);end
    for(integer b=2;b<4;b++)begin cancel_write(b,0,1);cancel_write(b,1,1);end
    for(integer b=0;b<5;b++)begin cancel_read(b,0);cancel_read(b,1);end
    for(integer b=0;b<4;b++)queued_alias(b);
    repeat(3)@(negedge clk);
    if(accepted!=33009||completed!=32985||cancelled!=24||core_completed!=32898||transport_completed!=87||
       error_responses!=48||flushes!=12||resets!=12||latency_checks!=33009||handoffs!=174||invalid_writes!=25||
       lifecycle_frames!=3||phase_reads!=16234||alias_checks!=16||recoveries!=24||queued_aliases!=4||
       fft_stages!=27||fft_reads!=13824||fft_overwrites!=13824||power_reads!=771||power_overwrites!=771||
       mel_reads!=1479||mel_overwrites!=120||log_reads!=120||window_writes!=1536||feature_writes!=120||
       bank_hits!=31||physical_hits!=3||stalls==0||request_stalls==0||alias_busy_checks==0||
       live||request_held||dut.response_select_q!=0||(|physical_valid))
      $fatal(1,"FE_WORKSPACE_INPLACE incomplete matrix accepted=%0d completed=%0d cancelled=%0d core=%0d transport=%0d errors=%0d latency=%0d handoffs=%0d invalidwrites=%0d phases=%0d recoveries=%0d fft=%0d power=%0d mel=%0d",
        accepted,completed,cancelled,core_completed,transport_completed,error_responses,latency_checks,handoffs,
        invalid_writes,phase_reads,recoveries,fft_overwrites,power_overwrites,mel_overwrites);
    release dut.cb;release dut.q;release dut.w;release dut.bank;release dut.addr;
    release dut.data;release dut.tag;release dut.rr;release dut.fq;release dut.faddr;release dut.fa;
    $display("FE_WORKSPACE_INPLACE_PASS accepted=33009 completed=32985 cancelled=24 core=32898 transport=87 errors=48 pending=0");
    $display("FE_WORKSPACE_INPLACE_COUNTS logical_banks=5 physical_banks=2 scratch_banks=1 alias_checks=16 lifecycle_frames=3 phase_reads=16234 invalid_writes=25 recoveries=24 flush=12 reset=12 latency_checks=33009 handoffs=174 queued_aliases=4");
    $display("FE_WORKSPACE_INPLACE_LIFETIME fft_stages=27 fft_reads=13824 fft_overwrites=13824 power_reads=771 power_overwrites=771 mel_reads=1479 mel_overwrites=120 log_reads=120 window_writes=1536 feature_writes=120");
    $display("FE_WORKSPACE_INPLACE_COVER response_stalls=%0d request_stalls=%0d alias_busy=%0d live_bank=%0d scope=mock_core_transport_real_single_scratch_lifetime",stalls,request_stalls,alias_busy_checks,live_bank_changes);
    $finish;
  end
  initial begin repeat(1000000)@(posedge clk);$fatal(1,"FE_WORKSPACE_INPLACE TB watchdog");end
endmodule
