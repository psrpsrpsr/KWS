`timescale 1ns/1ps
module kws_fe_energy_mac_tb;
  logic clk=0;always #5 clk=~clk;
  logic rst_n=0,flush=0,valid=0,ready,rvalid,rready=0,error,op;
  logic [63:0] data,acc,value;logic [14:0] coeff;logic [39:0] tag,rtag;
  logic [143:0] vectors[0:4095];logic [64:0] expected[0:4095];
  logic [31:0] counts[0:1],rng;integer seed=1,total=0,stalls_hit=0,at_cycle[0:4095];
kws_fe_energy_mac dut(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.req_valid_i(valid),.req_ready_o(ready),
    .op_i(op),.data_i(data),.acc_i(acc),.coeff_i(coeff),.tag_i(tag),.rsp_valid_o(rvalid),.rsp_ready_i(rready),
    .value_o(value),.error_o(error),.tag_o(rtag),
    .mul_req_valid_o(),.mul_req_ready_i(1'b0),.mul_a_o(),.mul_b_o(),.mul_signed_o(),.mul_tag_o(),
    .mul_rsp_valid_i(1'b0),.mul_rsp_ready_o(),.mul_product_i(64'd0),.mul_tag_i('0));
  task automatic run_vectors(input integer n,input bit stalls,input integer epoch);
    integer ins,outs,cycles;bit held;logic [104:0] snapshot;
    begin
      ins=0;outs=0;cycles=0;held=0;
      while(outs<n) begin
        @(negedge clk);rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};valid=ins<n;rready=!stalls||rng[0];
        if(valid) begin {op,coeff,acc,data}=vectors[ins];tag=(40'(epoch)<<16)|40'(ins);end
        @(posedge clk);
        if(held&&(!rvalid||{error,rtag,value}!==snapshot)) $fatal(1,"ENERGY stalled result changed");
        held=rvalid&&!rready;snapshot={error,rtag,value};if(held) stalls_hit++;
        if(valid&&ready) begin at_cycle[ins]=cycles;ins++;end
        if(rvalid&&rready) begin
          if(outs>=ins||rtag!==((40'(epoch)<<16)|40'(outs))||{error,value}!==expected[outs])
            $fatal(1,"ENERGY oracle mismatch index=%0d got=%h expected=%h",outs,{error,value},expected[outs]);
          if(!stalls&&cycles-at_cycle[outs]!=10) $fatal(1,"ENERGY latency mismatch");outs++;total++;
        end
        cycles++;if(cycles>100000) $fatal(1,"ENERGY vector timeout");
      end
      @(negedge clk);valid=0;rready=1;
      repeat(6) begin @(posedge clk);if(rvalid) $fatal(1,"ENERGY extra result");end
    end
  endtask
  task automatic cancel(input integer target,input bit reset_case);
    integer guard;
    begin
      @(negedge clk);valid=1;rready=0;{op,coeff,acc,data}=vectors[800];tag=40'hdeadbeef01;
      @(posedge clk);if(!ready) $fatal(1,"ENERGY not idle");
      @(negedge clk);valid=0;guard=0;
      while(dut.state_q!=target) begin @(negedge clk);guard++;if(guard>30) $fatal(1,"ENERGY state missing");end
      if(reset_case) rst_n=0;else flush=1;
      @(negedge clk);rst_n=1;flush=0;rready=1;
      repeat(6) begin @(posedge clk);if(rvalid) $fatal(1,"ENERGY stale token");end
      run_vectors(1,0,100+target+16*reset_case);
    end
  endtask
  initial begin
    if($value$plusargs("SEED=%d",seed)) begin end
    rng=seed;$readmemh("energy_counts.mem",counts);
    if((^counts[1]===1'bx)||counts[1]==0||counts[1]>4096) $fatal(1,"invalid ENERGY counts");
    $readmemh("energy_input.mem",vectors,0,counts[1]-1);$readmemh("energy_output.mem",expected,0,counts[1]-1);
    repeat(3) @(negedge clk);rst_n=1;run_vectors(counts[1],0,1);run_vectors(counts[1],1,2);
    for(integer s=1;s<=5;s++) begin cancel(s,0);cancel(s,1);end
    if(stalls_hit==0) $fatal(1,"ENERGY no stalls");
    $display("FE_ENERGY_PASS checked=%0d flush=5 reset=5 stalls=%0d latency=10 pending=0",total,stalls_hit);$finish;
  end
  initial begin #10000000;$fatal(1,"ENERGY watchdog");end
endmodule
