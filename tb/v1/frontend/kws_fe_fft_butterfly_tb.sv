`timescale 1ns/1ps
module kws_fe_fft_butterfly_tb;
  logic clk=0; always #5 clk=~clk;
  logic rst_n=0,flush=0,valid=0,ready,rvalid,rready=0,error;
  logic [63:0] even_in,odd_in,even_out,odd_out;
  logic [15:0] wr,wi;
  logic [39:0] tag,rtag;
  logic [159:0] vectors[0:4095];logic [127:0] expected[0:4095];
  logic [31:0] counts[0:1],rng;
  integer seed=1,bad_expect=0,total=0,at_cycle[0:4095],stall_hits=0;
kws_fe_fft_butterfly dut(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),
    .req_valid_i(valid),.req_ready_o(ready),.even_i(even_in),.odd_i(odd_in),.wr_i(wr),.wi_i(wi),.tag_i(tag),
    .rsp_valid_o(rvalid),.rsp_ready_i(rready),.even_o(even_out),.odd_o(odd_out),.tag_o(rtag),.error_o(error),
    .mul_req_valid_o(),.mul_req_ready_i(1'b0),.mul_a_o(),.mul_b_o(),.mul_signed_o(),.mul_tag_o(),
    .mul_rsp_valid_i(1'b0),.mul_rsp_ready_o(),.mul_product_i(64'd0),.mul_tag_i('0));
  task automatic run_vectors(input integer n,input bit stalls,input integer epoch);
    integer ins,outs,cycles;bit held;logic [168:0] snapshot;logic [127:0] oracle;
    begin
      ins=0;outs=0;cycles=0;held=0;
      while(outs<n) begin
        @(negedge clk);rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};
        valid=ins<n;rready=!stalls || rng[0];
        if(valid) begin {wi,wr,odd_in,even_in}=vectors[ins];tag=(40'(epoch)<<16)|40'(ins);end
        @(posedge clk);
        if(held && (!rvalid || {error,rtag,odd_out,even_out}!==snapshot)) $fatal(1,"BF stalled result changed");
        held=rvalid&&!rready;snapshot={error,rtag,odd_out,even_out};if(held) stall_hits++;
        if(valid&&ready) begin at_cycle[ins]=cycles;ins++;end
        if(rvalid&&rready) begin
          oracle=expected[outs]^((bad_expect!=0&&outs==0)?128'd1:128'd0);
          if(outs>=ins || error || rtag!==((40'(epoch)<<16)|40'(outs)) || {odd_out,even_out}!==oracle)
            $fatal(1,"BF oracle mismatch index=%0d got=%h expected=%h",outs,{odd_out,even_out},oracle);
          if(!stalls && cycles-at_cycle[outs]!=15) $fatal(1,"BF latency got=%0d expected=15",cycles-at_cycle[outs]);
          outs++;total++;
        end
        cycles++;if(cycles>200000) $fatal(1,"BF timeout");
      end
      @(negedge clk);valid=0;rready=1;
      repeat(6) begin @(posedge clk);if(rvalid) $fatal(1,"BF extra result");end
    end
  endtask
  task automatic cancel(input integer target,input bit reset_case);
    integer guard;
    begin
      @(negedge clk);valid=1;rready=0;{wi,wr,odd_in,even_in}=vectors[123];tag=40'hdeadbeef01;
      @(posedge clk);if(!ready) $fatal(1,"BF not idle");
      @(negedge clk);valid=0;guard=0;
      while(dut.state_q!=target) begin @(negedge clk);guard++;if(guard>40) $fatal(1,"BF cancel state missing");end
      if(reset_case) rst_n=0;else flush=1;
      @(negedge clk);rst_n=1;flush=0;rready=1;
      repeat(6) begin @(posedge clk);if(rvalid) $fatal(1,"BF stale after cancellation");end
      run_vectors(1,0,100+target+16*reset_case);
    end
  endtask
  initial begin
    if($value$plusargs("SEED=%d",seed)) begin end
    if($value$plusargs("BAD_EXPECT=%d",bad_expect)) begin end
    rng=seed;$readmemh("fft_counts.mem",counts);
    if((^counts[1]===1'bx)||counts[1]==0||counts[1]>4096) $fatal(1,"invalid FFT counts");
    $readmemh("bf_input.mem",vectors,0,counts[1]-1);$readmemh("bf_output.mem",expected,0,counts[1]-1);
    repeat(3) @(negedge clk);rst_n=1;
    run_vectors(counts[1],0,1);run_vectors(counts[1],1,2);
    for(integer s=1;s<=8;s++) begin cancel(s,0);cancel(s,1);end
    if(stall_hits==0) $fatal(1,"BF no stall coverage");
    $display("FE_BF_PASS checked=%0d flush=8 reset=8 stalls=%0d latency=15 pending=0",total,stall_hits);$finish;
  end
  initial begin #10000000;$fatal(1,"BF watchdog");end
endmodule
