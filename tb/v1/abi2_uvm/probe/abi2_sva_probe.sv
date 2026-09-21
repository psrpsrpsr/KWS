`timescale 1ns/1ps
module abi2_sva_probe_tb;
  logic clk=0, reset_n=0, valid=0, ready=0;
  logic [7:0] data=0;
  int unsigned antecedents=0, failures=0;
  always #5 clk=~clk;
  always @(posedge clk) if(reset_n && valid && !ready) antecedents++;
  stable_while_stalled: assert property (@(posedge clk) disable iff(!reset_n)
    valid && !ready |=> valid && $stable(data))
    else begin
      failures++;
      $display("ABI2_SVA_NEGATIVE_WITNESS antecedents=%0d",antecedents);
      $error("CHK_PROBE_SVA_STABLE: stalled payload changed");
    end
  initial begin
    repeat(2) @(negedge clk);
    reset_n=1; valid=1; data=8'h5a;
    repeat(2) @(negedge clk);
    if($test$plusargs("ABI2_INJECT_BAD")) data=8'ha5;
    @(negedge clk); ready=1;
    @(negedge clk); valid=0;
    repeat(2) @(negedge clk);
    if(antecedents!=3) $fatal(1,"CHK_PROBE_SVA_COUNTS: antecedents=%0d",antecedents);
    $display("ABI2_CAPABILITY_RESULT capability=sva checks=%0d failures=%0d",antecedents,failures);
    if(failures!=0) $fatal(1,"CHK_PROBE_SVA_STABLE: negative case rejected");
    $finish;
  end
endmodule
