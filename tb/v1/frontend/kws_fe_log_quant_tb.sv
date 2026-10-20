`timescale 1ns/1ps
module kws_fe_log_quant_tb;
  logic clk=0;always #5 clk=~clk;
  logic rst_n=0,flush=0,valid=0,ready,rvalid,rready=0,error,sat;
  logic [63:0] mel;logic [31:0] log_value;logic [7:0] code;logic [39:0] tag,rtag;
  logic [63:0] vectors[0:16383];logic [43:0] expected[0:16383];
  logic [31:0] counts[0:1],rng;integer seed=1,bad_expect=0,total=0,stalls_hit=0,at_cycle[0:16383];
  bit [4095:0] indices='0;bit [63:0] exponents='0;
kws_fe_log_quant dut(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.req_valid_i(valid),.req_ready_o(ready),
    .mel_i(mel),.tag_i(tag),.rsp_valid_o(rvalid),.rsp_ready_i(rready),.log_q20_o(log_value),.code_o(code),.saturated_o(sat),.error_o(error),.tag_o(rtag),
    .mul_req_valid_o(),.mul_req_ready_i(1'b0),.mul_a_o(),.mul_b_o(),.mul_signed_o(),.mul_tag_o(),
    .mul_rsp_valid_i(1'b0),.mul_rsp_ready_o(),.mul_product_i(64'd0),.mul_tag_i('0));
  always @(posedge clk) if(rst_n&&!flush&&dut.state_q==9) begin indices[dut.index_q]=1;exponents[dut.exponent_q]=1;end
  task automatic run_vectors(input integer n,input bit stalls,input integer epoch);
    integer ins,outs,cycles;bit held;logic [81:0] snapshot;logic [43:0] oracle;
    begin
      ins=0;outs=0;cycles=0;held=0;
      while(outs<n) begin
        @(negedge clk);rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};valid=ins<n;rready=!stalls||rng[0];
        if(valid) begin mel=vectors[ins];tag=(40'(epoch)<<16)|40'(ins);end
        @(posedge clk);
        if(held&&(!rvalid||{error,sat,rtag,code,log_value}!==snapshot)) $fatal(1,"LOG stalled result changed");
        held=rvalid&&!rready;snapshot={error,sat,rtag,code,log_value};if(held) stalls_hit++;
        if(valid&&ready) begin at_cycle[ins]=cycles;ins++;end
        if(rvalid&&rready) begin
          oracle=expected[outs]^((bad_expect!=0&&outs==0)?44'd1:44'd0);
          if(outs>=ins||rtag!==((40'(epoch)<<16)|40'(outs))||{2'b0,error,sat,code,log_value}!==oracle)
            $fatal(1,"LOG oracle mismatch index=%0d got=%h expected=%h",outs,{2'b0,error,sat,code,log_value},oracle);
          if(!stalls&&cycles-at_cycle[outs]!=(error?2:21)) $fatal(1,"LOG latency mismatch got=%0d",cycles-at_cycle[outs]);
          outs++;total++;
        end
        cycles++;if(cycles>600000) $fatal(1,"LOG vector timeout");
      end
      @(negedge clk);valid=0;rready=1;
      repeat(6) begin @(posedge clk);if(rvalid) $fatal(1,"LOG extra result");end
    end
  endtask
  task automatic cancel(input integer target,input bit reset_case);
    integer guard;
    begin
      @(negedge clk);valid=1;rready=0;mel=vectors[10];tag=40'hdeadbeef01;
      @(posedge clk);if(!ready) $fatal(1,"LOG not idle");
      @(negedge clk);valid=0;guard=0;
      while(dut.state_q!=target) begin @(negedge clk);guard++;if(guard>35) $fatal(1,"LOG state missing");end
      if(reset_case) rst_n=0;else flush=1;
      @(negedge clk);rst_n=1;flush=0;rready=1;
      repeat(6) begin @(posedge clk);if(rvalid) $fatal(1,"LOG stale token");end
      run_vectors(1,0,100+target+16*reset_case);
    end
  endtask
  initial begin
    if($value$plusargs("SEED=%d",seed)) begin end
    if($value$plusargs("BAD_EXPECT=%d",bad_expect)) begin end
    rng=seed;$readmemh("log_counts.mem",counts);
    if((^counts[1]===1'bx)||counts[1]==0||counts[1]>16384) $fatal(1,"invalid LOG counts");
    $readmemh("log_input.mem",vectors,0,counts[1]-1);$readmemh("log_output.mem",expected,0,counts[1]-1);
    repeat(3) @(negedge clk);rst_n=1;run_vectors(counts[1],0,1);run_vectors(counts[1],1,2);
    for(integer s=1;s<=15;s++) begin cancel(s,0);cancel(s,1);end
    if(stalls_hit==0||indices!=={4096{1'b1}}||exponents!==64'h7ffffffffe000000) $fatal(1,"LOG coverage incomplete");
    $display("FE_LOG_PASS checked=%0d flush=15 reset=15 stalls=%0d lut=4096 exponents=38 latency=21 invalid_latency=2 pending=0",total,stalls_hit);$finish;
  end
  initial begin #15000000;$fatal(1,"LOG watchdog");end
endmodule
