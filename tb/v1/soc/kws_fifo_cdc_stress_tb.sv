`timescale 1ns/1ps
// Digital protocol verification only. Common reset discards both domains' data.
module kws_fifo_cdc_stress_tb #(parameter integer ADDR_BITS=9, SEED=1);
  localparam integer DEPTH=1<<ADDR_BITS;
  logic rst=0,src=0,dst=0,src_run=1,dst_run=1;
  realtime sh=3,dh=11;
  initial forever begin #(sh); if(src_run)src=~src; end
  initial begin #1; forever begin #(dh); if(dst_run)dst=~dst; end end
  logic sv=0,sr,dv,dr=0,empty,attached;
  logic [48:0] sd=0,dd,expected[$],taken,held;
  bit drive=0,consume=0,randomize_io=0,stalled=0;
  integer sent=0,received=0,total_sent=0,total_received=0,epoch=0;
  integer full_cycles=0,empty_cycles=0,stall_cycles=0;
  bit source_held=0;
  logic [48:0] source_data;
  logic [ADDR_BITS:0] prev_w=0,prev_r=0,prev_wg=0,prev_rg=0;
  bit prev_wh=0,prev_rh=0;
  logic [31:0] rng_s=SEED+1,rng_d=SEED+77;
  function automatic [31:0] step(input [31:0] x);
    x=x^(x<<13); x=x^(x>>17); return x^(x<<5);
  endfunction
  kws_i2s_async_fifo #(.ADDR_BITS(ADDR_BITS)) dut(.rst_ni(rst),.src_clk_i(src),.dst_clk_i(dst),
    .src_data_i(sd),.src_valid_i(sv),.src_ready_o(sr),.dst_data_o(dd),
    .dst_valid_o(dv),.dst_ready_i(dr),.dst_empty_o(empty),.attached_o(attached));
  always @(negedge src) begin
    rng_s=step(rng_s);
    if(!source_held) begin
      sv=rst&&drive&&(!randomize_io||rng_s[0]||rng_s[3]);
      sd={16'(step(rng_s)^32'(epoch)),rng_s[0],rng_s^32'(sent)};
    end
  end
  always @(negedge dst) begin
    rng_d=step(rng_d);dr=rst&&consume&&(!randomize_io||rng_d[2]);
  end
  always @(negedge rst) begin
    expected.delete();sent=0;received=0;epoch++;
    stalled=0;source_held=0;sv=0;dr=0;
    prev_w=0;prev_r=0;prev_wg=0;prev_rg=0;prev_wh=0;prev_rh=0;
  end
  always @(posedge src) if(rst) begin
    if(dut.wbin !== (prev_w+prev_wh)) $fatal(1,"write pointer without handshake");
    if(!$onehot0(dut.wgray^prev_wg)) $fatal(1,"source Gray transition");
    if(dut.wgray !== ((dut.wbin>>1)^dut.wbin)) $fatal(1,"write Gray encoding");
    if(source_held && (!sv||sd!==source_data)) $fatal(1,"invalid test producer");
    prev_w=dut.wbin;prev_wg=dut.wgray;prev_wh=sv&&sr;
    if(sv&&sr) begin expected.push_back(sd);sent++;total_sent++;end
    // Sync-read RAM + 1-word FWFT prefetch holds up to DEPTH+1 words in flight.
    if(expected.size()>(DEPTH+1)) $fatal(1,"accepted write into full FIFO");
    if(!sr&&dut.src_reset_q[1])full_cycles++;
    source_held=sv&&!sr;source_data=sd;
  end
  always @(posedge dst) if(rst) begin
    if(dut.rbin !== (prev_r+prev_rh)) $fatal(1,"read pointer without RAM prefetch");
    if(!$onehot0(dut.rgray^prev_rg)) $fatal(1,"destination Gray transition");
    if(dut.rgray !== ((dut.rbin>>1)^dut.rbin)) $fatal(1,"read Gray encoding");
    prev_r=dut.rbin;prev_rg=dut.rgray;prev_rh=dut.ram_read_en;
    if(stalled && (!dv||dd!==held)) $fatal(1,"stalled payload changed");
    if(dv&&dr) begin
      if(expected.size()==0)$fatal(1,"read before accepted write");
      taken=expected.pop_front();if(dd!==taken)$fatal(1,"FIFO data/order mismatch");
      received++;total_received++;
    end
    stalled=dv&&!dr;held=dd;
    if(stalled)stall_cycles++;
    if(empty)empty_cycles++;
  end
  task automatic drain;
    // Keep producer contract: an already offered word must be accepted first.
    drive=0;consume=1;randomize_io=0;
    repeat(8)@(negedge src);
    wait(!sv);
    wait(expected.size()==0);
    repeat(8)@(negedge dst);
    if(!empty||dv||received!=sent)$fatal(1,"drain mismatch");
  endtask
  initial begin
    #43;rst=1;drive=1;
    // Wait until FIFO asserts full (DEPTH in RAM + up to 1 word prefetched in FWFT stage).
    wait(sent>=DEPTH && !sr);repeat(8)@(negedge src);
    if(sr||expected.size()<DEPTH||expected.size()>(DEPTH+1))$fatal(1,"full boundary");
    @(negedge src);#0.001;src_run=0;consume=1;
    wait(received==sent);repeat(8)@(negedge dst);
    if(!empty||dv)$fatal(1,"source stopped drain");
    src_run=1;drive=1;consume=1;randomize_io=1;
    // Clock switches occur at low edges: no truncated active pulses.
    for(integer mode=0;mode<6;mode++)begin
      @(negedge src);#0.001;
      case(mode) 0:sh=2;1:sh=13;2:sh=7;3:sh=7;4:sh=5;5:sh=3;endcase
      @(negedge dst);#0.001;
      case(mode) 0:dh=17;1:dh=3;2:dh=7;3:dh=7.001;4:dh=11;5:dh=2;endcase
      repeat(DEPTH*20+200)@(negedge src);
    end
    drain();
    // Full destination-stop, common reset while destination remains stopped.
    @(negedge dst);#0.001;dst_run=0;drive=1;
    wait(!sr);repeat(6)@(negedge src);
    #0.123;rst=0;drive=0;consume=0;
    repeat(6)@(negedge src);#0.123;rst=1;
    repeat(6)@(negedge src);
    if(attached||dv)$fatal(1,"destination attached without clock");
    dst_run=1;drive=1;consume=1;
    wait(received>=DEPTH*3);drain();
    // Reverse stopped-clock reset; source release must await source clocks.
    @(negedge src);#0.001;src_run=0;
    #0.123;rst=0;
    repeat(6)@(negedge dst);#0.123;rst=1;
    repeat(6)@(negedge dst);
    if(sr)$fatal(1,"source ready without clock");
    src_run=1;drive=1;consume=1;
    wait(received>=DEPTH*3);drain();
    if(full_cycles==0||empty_cycles==0||stall_cycles==0)$fatal(1,"missing boundary coverage");
    $display("FIFO_STRESS_PASS depth=%0d seed=%0d writes=%0d reads=%0d full=%0d empty=%0d stalls=%0d",DEPTH,SEED,total_sent,total_received,full_cycles,empty_cycles,stall_cycles);
    $finish;
  end
  initial begin #100000000;$fatal(1,"FIFO stress watchdog");end
endmodule
