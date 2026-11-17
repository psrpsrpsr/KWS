`timescale 1ns/1ps

// Compile 917a's unmodified arbiter with ONLY its module declaration renamed
// tcdm_arbiter_2x1_reference, beside the current production tcdm_arbiter_2x1.
// Grant and response stimuli never depend on either instance's request output.
module tcdm_arbiter_equiv_case #(
  parameter bit CANCEL_PORT1=1'b0
)(
  input logic clk,
  output logic done,
  output integer checks
);
  logic rst_n=1;
  logic req0=0, req1=0, downstream_gnt=0, downstream_valid=0, downstream_opc=0;
  logic [31:0] downstream_data=0;
  XBAR_TCDM_BUS new0(), new1(), new_out();
  XBAR_TCDM_BUS ref0(), ref1(), ref_out();

  assign new0.req=req0; assign ref0.req=req0;
  assign new1.req=req1; assign ref1.req=req1;
  assign new0.add=32'h10000100; assign ref0.add=32'h10000100;
  assign new1.add=32'h20000204; assign ref1.add=32'h20000204;
  assign new0.wen=1'b0; assign ref0.wen=1'b0;
  assign new1.wen=1'b1; assign ref1.wen=1'b1;
  assign new0.wdata=32'ha55a3cc3; assign ref0.wdata=32'ha55a3cc3;
  assign new1.wdata=32'h5aa5c33c; assign ref1.wdata=32'h5aa5c33c;
  assign new0.be=4'h5; assign ref0.be=4'h5;
  assign new1.be=4'ha; assign ref1.be=4'ha;
  assign new_out.gnt=downstream_gnt; assign ref_out.gnt=downstream_gnt;
  assign new_out.r_valid=downstream_valid; assign ref_out.r_valid=downstream_valid;
  assign new_out.r_opc=downstream_opc; assign ref_out.r_opc=downstream_opc;
  assign new_out.r_rdata=downstream_data; assign ref_out.r_rdata=downstream_data;

  tcdm_arbiter_2x1 #(.CANCEL_UNGRANTED_PORT1(CANCEL_PORT1)) dut (
    .clk_i(clk), .rst_ni(rst_n), .tcdm_bus_0_i(new0),
    .tcdm_bus_1_i(new1), .tcdm_bus_o(new_out)
  );
  tcdm_arbiter_2x1_reference #(.CANCEL_UNGRANTED_PORT1(CANCEL_PORT1)) reference (
    .clk_i(clk), .rst_ni(rst_n), .tcdm_bus_0_i(ref0),
    .tcdm_bus_1_i(ref1), .tcdm_bus_o(ref_out)
  );

  // Include every driven bus output, even idle payloads, and encoded state.
  // Case inequality detects mismatched X/Z behavior rather than hiding it.
  wire [142:0] observed_new={dut.offset_fsm_cs,
    new_out.req,new_out.add,new_out.wen,new_out.wdata,new_out.be,
    new0.gnt,new0.r_valid,new0.r_opc,new0.r_rdata,
    new1.gnt,new1.r_valid,new1.r_opc,new1.r_rdata};
  wire [142:0] observed_reference={reference.offset_fsm_cs,
    ref_out.req,ref_out.add,ref_out.wen,ref_out.wdata,ref_out.be,
    ref0.gnt,ref0.r_valid,ref0.r_opc,ref0.r_rdata,
    ref1.gnt,ref1.r_valid,ref1.r_opc,ref1.r_rdata};

  task automatic compare(input string phase);
    if (observed_new!==observed_reference)
      $fatal(1,"TCDM_EQUIV_MISMATCH cancel=%0d phase=%s t=%t new=%h ref=%h",
             CANCEL_PORT1,phase,$realtime,observed_new,observed_reference);
    checks=checks+1;
  endtask

  task automatic reset_pair;
    @(negedge clk);
    rst_n=0; req0=0; req1=0; downstream_gnt=0;
    downstream_valid=0; downstream_opc=0; downstream_data=0;
    #1; compare("reset asserted");
    @(negedge clk);
    rst_n=1;
    #1; compare("reset released");
  endtask

  // owner: 1=port0, 2=port1, -1=only differential check.
  // response_owner: 0=no response, 1=port0, 2=port1, -1=only compare.
  task automatic step(input logic p0, input logic p1, input logic grant,
                      input logic valid, input logic opc, input logic [31:0] data,
                      input integer owner, input integer response_owner,
                      input string phase);
    @(negedge clk);
    req0=p0; req1=p1; downstream_gnt=grant;
    downstream_valid=valid; downstream_opc=opc; downstream_data=data;
    #1; compare({phase," before edge"});
    if (owner==1 && {new_out.add,new_out.wen,new_out.wdata,new_out.be}!==
                    {new0.add,new0.wen,new0.wdata,new0.be})
      $fatal(1,"TCDM_EQUIV_PORT0_OWNER cancel=%0d phase=%s",CANCEL_PORT1,phase);
    if (owner==2 && {new_out.add,new_out.wen,new_out.wdata,new_out.be}!==
                    {new1.add,new1.wen,new1.wdata,new1.be})
      $fatal(1,"TCDM_EQUIV_PORT1_OWNER cancel=%0d phase=%s",CANCEL_PORT1,phase);
    if (response_owner==0 && {new1.r_valid,new0.r_valid}!==2'b00)
      $fatal(1,"TCDM_EQUIV_UNEXPECTED_RESPONSE cancel=%0d phase=%s",CANCEL_PORT1,phase);
    if (response_owner==1 && {new1.r_valid,new0.r_valid}!==2'b01)
      $fatal(1,"TCDM_EQUIV_PORT0_RESPONSE cancel=%0d phase=%s",CANCEL_PORT1,phase);
    if (response_owner==2 && {new1.r_valid,new0.r_valid}!==2'b10)
      $fatal(1,"TCDM_EQUIV_PORT1_RESPONSE cancel=%0d phase=%s",CANCEL_PORT1,phase);
    @(posedge clk);
    #1; compare({phase," after edge"});
  endtask

  logic [31:0] lfsr=32'h91a5d30b;
  logic random_req0, random_req1, random_gnt, random_valid;
  initial begin
    done=0;
    checks=0;
    reset_pair();
    step(1,1,0,0,0,0,1,0,"port0 priority");
    repeat(3) step(1,1,0,0,0,0,1,0,"port0 grant backpressure");
    step(1,1,1,0,0,0,1,0,"port0 grant");
    repeat(4) step(0,1,0,0,0,32'h11223344,1,0,"port0 late response ownership");
    step(0,1,0,1,1,32'h01234567,1,1,"port0 response");

    step(0,1,0,0,0,0,2,0,"port1 request");
    repeat(3) step(1,1,0,0,0,0,2,0,"port1 keeps ungranted ownership");
    step(1,0,0,0,0,0,2,0,"port1 withdraws before grant");
    step(1,0,0,0,0,0,CANCEL_PORT1?1:2,0,"cancel parameter controls release");

    reset_pair();
    step(0,1,1,0,0,0,2,0,"port1 grant on first request");
    repeat(5) step(1,0,0,0,0,32'h55667788,2,0,"granted port1 cannot cancel");
    step(1,0,0,1,1,32'h89abcdef,2,2,"granted port1 receives delayed response");
    step(1,0,0,0,0,0,1,0,"port0 follows retired port1");
    step(0,1,0,0,0,0,1,0,"port0 withdrawal cannot cancel");
    step(0,1,1,0,0,0,1,0,"port0 retained grant owner");
    step(0,1,0,1,0,32'hdeadbeef,1,1,"port0 retained response owner");

    reset_pair();
    step(0,1,0,0,0,0,2,0,"port1 before unknown request");
    step(1,1'bx,0,0,0,0,2,0,"unknown request does not satisfy procedural cancel");
    step(1,1,0,0,0,0,2,0,"unknown request retained owner");
    step(1,1,1,0,0,0,2,0,"port1 grant after unknown request");
    step(1,0,0,1,0,32'hcafef00d,2,2,"port1 response after unknown request");
    step(1'bx,1,0,0,0,0,2,0,"idle procedural if falls through unknown port0");
    step(0,1,1'bx,0,0,0,2,0,"unknown grant state encoding");
    step(0,0,0,0,0,0,-1,0,"invalid encoded state recovers to idle");

    reset_pair();
    step(0,1,0,0,0,0,2,0,"port1 before coincident withdraw grant");
    step(1,0,1,0,0,0,2,0,"withdraw and independent grant coincide");
    step(1,0,0,0,0,0,CANCEL_PORT1?1:2,0,"coincident cancellation state");

    reset_pair();
    // Deterministic external stimuli exercise every state and both complete
    // return paths. X/Z controls deliberately extend the comparison beyond
    // ordinary protocol traffic without feeding requests back into grants.
    for (integer i=0;i<512;i=i+1) begin
      lfsr={lfsr[30:0],lfsr[31]^lfsr[21]^lfsr[1]^lfsr[0]};
      random_req0=lfsr[0]; random_req1=lfsr[1];
      random_gnt=lfsr[2]; random_valid=lfsr[3];
      if (i%37==0) random_req1=1'bx;
      if (i%43==0) random_req0=1'bz;
      if (i%47==0) random_gnt=1'bx;
      if (i%53==0) random_valid=1'bx;
      step(random_req0,random_req1,random_gnt,random_valid,lfsr[4],lfsr,
           -1,-1,"deterministic four-state differential");
    end
    $display("TCDM_ARBITER_EQUIV_CASE_PASS cancel=%0d checks=%0d",CANCEL_PORT1,checks);
    done=1;
  end
endmodule

module tb_tcdm_arbiter_equiv;
  logic clk=0;
  always #5 clk=~clk;
  wire done0,done1;
  wire [31:0] checks0,checks1;
  tcdm_arbiter_equiv_case #(.CANCEL_PORT1(1'b0)) cancel_disabled (
    .clk(clk),.done(done0),.checks(checks0));
  tcdm_arbiter_equiv_case #(.CANCEL_PORT1(1'b1)) cancel_enabled (
    .clk(clk),.done(done1),.checks(checks1));
  initial begin
    wait(done0 && done1);
    $display("TCDM_ARBITER_EQUIV_PASS cancel0_checks=%0d cancel1_checks=%0d",checks0,checks1);
    $finish;
  end
  initial begin
    #20000;
    $fatal(1,"TCDM_ARBITER_EQUIV_TIMEOUT");
  end
endmodule
