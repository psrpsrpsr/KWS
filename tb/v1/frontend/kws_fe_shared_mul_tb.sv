`timescale 1ns/1ps
// Standalone shared-service verification, NOT integration with real operators.
// Golden products use independently widened signed/unsigned SV multiplication.
module kws_fe_shared_mul_tb;
  logic clk=0; always #5 clk=~clk;
  logic rst_n=0,flush=0;
  logic [1:0] owner=0;
  logic [3:0] qv=0,qr,smode=0,rv,rr=0;
  logic [31:0] a[0:3],b[0:3];
  logic [39:0] tag[0:3],rt[0:3];
  logic [63:0] product[0:3];
  logic [2:0] pending;
  logic idle,error;
  logic [31:0] rng;
  bit expect_error=0,strict_latency=0;
  integer seed=1,bad_expect=0,ticks=0;
  integer accepted=0,checked=0,cancelled=0,head=0,tail=0,queued=0;
  integer flushes=0,resets=0,diagnostics=0,fft_bursts=0;
  integer request_stalls=0,response_stalls=0,simultaneous=0,max_pending=0;
  logic [3:0] clients_seen=0;
  logic [63:0] expected_product[0:511];
  logic [39:0] expected_tag[0:511];
  logic [1:0] expected_owner[0:511];
  integer accepted_at[0:511];
  bit expected_strict[0:511];
  bit response_held=0,request_held=0;
  logic [105:0] held_response;
  logic [106:0] held_request;
  logic [1:0] response_owner,request_owner;
  integer qcount,rcount,qi,ri;

  kws_fe_shared_mul dut (
    .clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.owner_i(owner),
    .req_valid_i(qv),.req_ready_o(qr),.a_i(a),.b_i(b),.signed_i(smode),.tag_i(tag),
    .rsp_valid_o(rv),.rsp_ready_i(rr),.product_o(product),.tag_o(rt),
    .pending_o(pending),.idle_o(idle),.protocol_error_o(error)
  );

  function automatic [63:0] oracle(input logic [31:0] x,y,input bit signed_mode);
    logic signed [63:0] sx,sy;
    logic [63:0] ux,uy;
    begin
      sx={{32{x[31]}},x};sy={{32{y[31]}},y};ux={32'b0,x};uy={32'b0,y};
      oracle=signed_mode ? (sx*sy) : (ux*uy);
    end
  endfunction
  function automatic [31:0] operand_a(input integer i);
    case(i%16)
      0,2,3,8:operand_a=32'h80000000;
      1,5,9:operand_a=32'hffffffff;
      4,10:operand_a=32'h7fffffff;
      6,7:operand_a=0;
      11:operand_a=32'hffff0000;
      12:operand_a=32'h0000ffff;
      13:operand_a=32'h00010001;
      14:operand_a=32'ha5a55a5a;
      default:operand_a=32'h12345678;
    endcase
  endfunction
  function automatic [31:0] operand_b(input integer i);
    case(i%16)
      0,3,7:operand_b=32'h80000000;
      1,2,5,6,10:operand_b=32'hffffffff;
      4:operand_b=32'h7fffffff;
      8,9:operand_b=1;
      11:operand_b=32'h0000ffff;
      12:operand_b=32'hffff0000;
      13:operand_b=32'h00010001;
      14:operand_b=32'h5a5aa5a5;
      default:operand_b=32'h87654321;
    endcase
  endfunction
  function automatic bit vector_signed(input integer i);
    case(i%16)
      1,3,6,9,11,13,15:vector_signed=0;
      default:vector_signed=1;
    endcase
  endfunction

  // Sample only accepted transactions at positive edges; all stimulus changes
  // on negative edges. Pending is compared before the current edge's updates.
  always @(posedge clk) begin
    ticks++;
    if(!rst_n||flush) begin
      cancelled+=queued;queued=0;head=0;tail=0;
      response_held=0;request_held=0;
      if(qr!==0||rv!==0||pending!==0||idle!==0) $fatal(1,"SHARED disabled interface active");
    end else begin
      if(!expect_error&&error) $fatal(1,"SHARED unexpected protocol error");
      if(pending!==3'(queued)) $fatal(1,"SHARED pending mismatch got=%0d expected=%0d",pending,queued);
      if(pending>max_pending) max_pending=pending;
      qcount=0;rcount=0;qi=0;ri=0;
      for(integer k=0;k<4;k++) begin
        if(qv[k]&&qr[k]) begin qcount++;qi=k;end
        if(rv[k]&&rr[k]) begin rcount++;ri=k;end
      end
      if(qcount>1||rcount>1||((rv&(rv-4'd1))!=0)) $fatal(1,"SHARED non-onehot transfer");
      if(response_held&&(!rv[response_owner]||{response_owner,rt[response_owner],product[response_owner]}!==held_response))
        $fatal(1,"SHARED stalled response changed");
      if(request_held&&!expect_error&&(!qv[request_owner]||owner!==request_owner||
          {owner,smode[owner],tag[owner],a[owner],b[owner]}!==held_request))
        $fatal(1,"SHARED source violated held request");
      response_held=0;request_held=0;
      for(integer k=0;k<4;k++) begin
        if(rv[k]&&!rr[k]) begin
          response_held=1;response_owner=2'(k);
          held_response={2'(k),rt[k],product[k]};response_stalls++;
        end
        if(qv[k]&&!qr[k]&&!expect_error) begin
          request_held=1;request_owner=2'(k);
          held_request={owner,smode[k],tag[k],a[k],b[k]};request_stalls++;
        end
      end
      if(rcount==1) begin
        if(queued==0||ri!=expected_owner[head]||rt[ri]!==expected_tag[head]||product[ri]!==expected_product[head])
          $fatal(1,"SHARED oracle mismatch owner=%0d tag=%h got=%h expected=%h",ri,rt[ri],product[ri],expected_product[head]);
        if(expected_strict[head]&&ticks-accepted_at[head]!=4) $fatal(1,"SHARED service latency changed");
        head++;queued--;checked++;
      end
      if(qcount==1) begin
        if(qi!=owner||tail>=512) $fatal(1,"SHARED wrong accepted owner/scoreboard capacity");
        expected_owner[tail]=2'(qi);expected_tag[tail]=tag[qi];
        expected_product[tail]=oracle(a[qi],b[qi],smode[qi]);
        if(bad_expect!=0&&accepted==0) expected_product[tail]^=64'd1;
        accepted_at[tail]=ticks;expected_strict[tail]=strict_latency;
        tail++;queued++;accepted++;clients_seen[qi]=1;
      end
      if(qcount==1&&rcount==1) simultaneous++;
      if(queued<0||queued>4) $fatal(1,"SHARED capacity exceeded");
    end
  end

  task automatic run_burst(input integer client,n,input bit stalls,input integer epoch);
    integer ins,outs,cycle;
    begin
      ins=0;outs=0;cycle=0;
      @(negedge clk);if(!idle) $fatal(1,"SHARED burst started before drain");
      owner=2'(client);strict_latency=!stalls;
      while(outs<n) begin
        if(cycle!=0) @(negedge clk);
        rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};
        qv=0;if(ins<n) qv[client]=1;
        a[client]=operand_a(ins);b[client]=operand_b(ins);smode[client]=vector_signed(ins);
        tag[client]=(40'(epoch)<<24)|40'(ins);
        rr=4'b1111;rr[client]=!stalls||(cycle>=9&&(rng[0]||rng[3]));
        @(posedge clk);
        if(qv[client]&&qr[client]) ins++;
        if(rv[client]&&rr[client]) outs++;
        cycle++;if(cycle>1000) $fatal(1,"SHARED burst timeout");
      end
      @(negedge clk);qv=0;rr=15;strict_latency=0;
      repeat(2) @(negedge clk);
      if(!idle||pending!=0||rv!=0) $fatal(1,"SHARED burst did not drain");
    end
  endtask

  task automatic clear_domain(input bit reset_case);
    begin
      @(negedge clk);qv=0;rr=0;strict_latency=0;
      if(reset_case) begin rst_n=0;resets++;end
      else begin flush=1;flushes++;end
      @(negedge clk);rst_n=1;flush=0;rr=15;expect_error=0;
      repeat(6) @(negedge clk);
      if(rv!=0||pending!=0||error||!idle) $fatal(1,"SHARED stale after common cancellation");
    end
  endtask

  task automatic cancel_stage(input integer stage,input bit reset_case);
    begin
      @(negedge clk);owner=2'(stage%4);qv=4'b0001<<owner;rr=0;
      a[owner]=32'h80000000;b[owner]=32'hffffffff;smode[owner]=1;tag[owner]=40'hac00000000|40'(stage);
      @(posedge clk);if(!qr[owner]) $fatal(1,"SHARED cancellation request blocked");
      @(negedge clk);qv=0;
      repeat(stage-1) @(negedge clk);
      // Cancel here, without a further edge, to hit stages 0,1,2,3 exactly.
      if(reset_case) begin rst_n=0;resets++;end
      else begin flush=1;flushes++;end
      @(negedge clk);rst_n=1;flush=0;rr=15;
      repeat(6) @(negedge clk);
      if(rv!=0||pending!=0||error||!idle) $fatal(1,"SHARED stale after stage cancellation");
      run_burst(stage%4,1,0,100+stage+16*reset_case);
    end
  endtask

  task automatic wrong_requester();
    begin
      @(negedge clk);expect_error=1;owner=0;qv=4'b0100;rr=15;
      @(posedge clk);if(qr!=0||rv!=0) $fatal(1,"SHARED accepted non-owner request");
      @(negedge clk);qv=0;if(!error) $fatal(1,"SHARED non-owner diagnostic missing");
      diagnostics++;clear_domain(0);
    end
  endtask

  task automatic switch_live_owner();
    begin
      @(negedge clk);owner=0;qv=1;rr=0;
      a[0]=32'hffffffff;b[0]=32'hffffffff;smode[0]=0;tag[0]=40'hba00000001;
      @(posedge clk);if(!qr[0]) $fatal(1,"SHARED live-owner setup blocked");
      @(negedge clk);qv=0;
      while(!rv[0]) @(negedge clk);
      expect_error=1;owner=1;qv=2;a[1]=2;b[1]=3;smode[1]=0;tag[1]=40'hba00000002;
      @(posedge clk);if(qr!=0||rv!=1||pending!=1) $fatal(1,"SHARED live owner switch escaped lock");
      @(negedge clk);if(!error) $fatal(1,"SHARED owner-switch diagnostic missing");
      // Old response must drain by its embedded owner even though owner_i=1.
      qv=0;rr=1;
      @(posedge clk);if(rv!=1) $fatal(1,"SHARED wrong response route after owner violation");
      @(negedge clk);rr=15;
      repeat(2) @(negedge clk);
      if(pending!=0||rv!=0||!error) $fatal(1,"SHARED diagnostic blocked drain or was not sticky");
      diagnostics++;clear_domain(0);
    end
  endtask

  initial begin
    if($value$plusargs("SEED=%d",seed)) begin end
    if($value$plusargs("BAD_EXPECT=%d",bad_expect)) begin end
    rng=seed==0?32'd1:32'(seed);
    for(integer k=0;k<4;k++) begin a[k]=0;b[k]=0;tag[k]=0;end
    repeat(3) @(negedge clk);rst_n=1;
    for(integer client=0;client<4;client++) begin
      run_burst(client,16,0,1+client);
      run_burst(client,32,1,11+client);
    end
    run_burst(1,4,0,21);fft_bursts++;
    for(integer stage=1;stage<=4;stage++) begin cancel_stage(stage,0);cancel_stage(stage,1);end
    wrong_requester();switch_live_owner();
    if(accepted!=213||checked!=205||cancelled!=8||queued!=0||pending!=0||
       accepted!=checked+cancelled||flushes!=6||resets!=4||diagnostics!=2||fft_bursts!=1||
       clients_seen!=15||max_pending!=4||request_stalls==0||response_stalls==0||simultaneous==0)
      $fatal(1,"SHARED incomplete matrix accepted=%0d checked=%0d cancelled=%0d pending=%0d",accepted,checked,cancelled,pending);
    $display("FE_SHARED_MUL_PASS accepted=213 checked=205 cancelled=8 clients=4 fft_bursts=1 flush=6 reset=4 diagnostics=2 max_pending=4 latency=4 pending=0");
    $display("FE_SHARED_MUL_COVER request_stalls=%0d response_stalls=%0d simultaneous=%0d",request_stalls,response_stalls,simultaneous);
    $finish;
  end
  initial begin #1000000;$fatal(1,"SHARED TB watchdog");end
endmodule
