`timescale 1ns/1ps
module kws_fe_arithmetic_tb;
  logic clk=0; always #5 clk=~clk;
  logic rst_n=0, flush=0;
  logic mv=0,mready,mo,mor=0, signed_mode;
  logic [31:0] a,b,mt,mtout; logic [63:0] prod;
  logic rv=0,rready,ro,ror=0,sat,err;
  logic [63:0] value; logic [5:0] shift; logic [1:0] width;
  logic [31:0] rt,rtout,result;
  logic [127:0] mi[0:16383],ri[0:16383];
  logic [63:0] me[0:16383]; logic [35:0] re[0:16383];
  logic [31:0] counts[0:2],rng;
  integer mat[0:16383],rat[0:16383];
  integer total_m=0,total_r=0,seed=1;
  string fixture;
  kws_fe_mul32 m(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.req_valid_i(mv),.req_ready_o(mready),
    .a_i(a),.b_i(b),.signed_i(signed_mode),.tag_i(mt),.rsp_valid_o(mo),.rsp_ready_i(mor),.product_o(prod),.tag_o(mtout));
  kws_fe_rne_sat r(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.req_valid_i(rv),.req_ready_o(rready),
    .value_i(value),.shift_i(shift),.width_i(width),.tag_i(rt),.rsp_valid_o(ro),.rsp_ready_i(ror),
    .value_o(result),.saturated_o(sat),.error_o(err),.tag_o(rtout));
  task automatic run_vectors(input integer round_id,input bit stalls);
    integer ins_m,outs_m,ins_r,outs_r,cycle;
    logic prev_m,prev_r; logic [95:0] held_m; logic [65:0] held_r;
    begin
      ins_m=0;outs_m=0;ins_r=0;outs_r=0;cycle=0;prev_m=0;prev_r=0;
      while (outs_m<counts[1] || outs_r<counts[2]) begin
        @(negedge clk);
        rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};
        mv=ins_m<counts[1]; rv=ins_r<counts[2];
        mor=!stalls || rng[0] || rng[2]; ror=!stalls || rng[3] || rng[5];
        if(mv) begin {signed_mode,a,b}=mi[ins_m][64:0]; mt=(round_id<<16)|ins_m; end
        if(rv) begin value=ri[ins_r][63:0];shift=ri[ins_r][69:64];width=ri[ins_r][71:70]; rt=(round_id<<16)|ins_r; end
        @(posedge clk);
        if(prev_m && (!mo || {mtout,prod}!==held_m)) $fatal(1,"MUL stalled response changed");
        if(prev_r && (!ro || {rtout,err,sat,result}!==held_r)) $fatal(1,"RNE stalled response changed");
        prev_m=mo&&!mor; held_m={mtout,prod}; prev_r=ro&&!ror; held_r={rtout,err,sat,result};
        if(mv&&mready) begin mat[ins_m]=cycle; ins_m++; end
        if(rv&&rready) begin rat[ins_r]=cycle; ins_r++; end
        if(mo&&mor) begin
          if(outs_m>=ins_m || mtout!==((round_id<<16)|outs_m) || prod!==me[outs_m])
            $fatal(1,"MUL oracle mismatch index=%0d got=%h expected=%h tag=%h",outs_m,prod,me[outs_m],mtout);
          if(!stalls && cycle-mat[outs_m]!=4) $fatal(1,"MUL edge latency");
          outs_m++;total_m++;
        end
        if(ro&&ror) begin
          if(outs_r>=ins_r || rtout!==((round_id<<16)|outs_r) || {2'b0,err,sat,result}!==re[outs_r])
            $fatal(1,"RNE oracle mismatch index=%0d got=%h expected=%h",outs_r,{2'b0,err,sat,result},re[outs_r]);
          if(!stalls && cycle-rat[outs_r]!=4) $fatal(1,"RNE edge latency");
          outs_r++;total_r++;
        end
        cycle++;if(cycle>200000) $fatal(1,"arithmetic timeout");
      end
      @(negedge clk);mv=0;rv=0;mor=1;ror=1;
      repeat(5) begin @(posedge clk);if(mo||ro) $fatal(1,"extra arithmetic response");end
    end
  endtask
  task automatic cancel_pipeline(input bit reset_case);
    begin
      @(negedge clk);mv=1;rv=1;mor=0;ror=0;a=32'h80000000;b=32'hffffffff;signed_mode=1;
      mt=32'hdeadbeef;value=64'h8000000000000000;shift=63;width=2;rt=32'hdeadbeef;
      repeat(6) @(negedge clk); // fill and stall the output, with tokens in all stages
      if(!mo||!ro||mready||rready) $fatal(1,"pipeline was not full/stalled");
      mv=0;rv=0;if(reset_case) rst_n=0;else flush=1;
      @(negedge clk);rst_n=1;flush=0;mor=1;ror=1;
      repeat(6) begin @(posedge clk);if(mo||ro) $fatal(1,"stale response after cancellation");end
    end
  endtask
  initial begin
    if($value$plusargs("SEED=%d",seed)) begin end
    rng=seed;
    $readmemh("counts.mem",counts);
    if((^counts[1]===1'bx)||(^counts[2]===1'bx)||counts[1]==0||counts[2]==0||counts[1]>16384||counts[2]>16384)
      $fatal(1,"invalid/unloaded vector counts");
    $readmemh("mul_in.mem",mi,0,counts[1]-1);$readmemh("mul_out.mem",me,0,counts[1]-1);
    $readmemh("rne_in.mem",ri,0,counts[2]-1);$readmemh("rne_out.mem",re,0,counts[2]-1);
    repeat(3) @(negedge clk);rst_n=1;
    run_vectors(1,0);cancel_pipeline(0);run_vectors(2,1);cancel_pipeline(1);run_vectors(3,1);
    $display("FE_ARITH_PASS mul=%0d rne=%0d flush=1 reset=1 pending=0",total_m,total_r);$finish;
  end
  initial begin #100000000; $fatal(1,"watchdog");end
endmodule
