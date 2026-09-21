`timescale 1ns/1ps
module abi2_coverage_probe_tb;
  int unsigned value=0, samples=0;
  real measured;
  covergroup observed_cg;
    option.per_instance=1;
    values: coverpoint value { bins legal[] = {[0:3]}; }
  endgroup
  observed_cg observed=new();
  initial begin
    for(int unsigned i=0;i<4;i++) begin
      #10; value=i; observed.sample(); samples++;
    end
    measured=observed.get_inst_coverage();
    if(samples!=4 || measured!=100.0)
      $fatal(1,"CHK_PROBE_COVERAGE: samples=%0d measured=%f",samples,measured);
    $display("ABI2_CAPABILITY_RESULT capability=covergroup checks=%0d measured_percent=%0.2f",samples,measured);
    $finish;
  end
endmodule
