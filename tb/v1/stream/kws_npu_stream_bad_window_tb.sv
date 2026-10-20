`timescale 1ns/1ps
// Checker self-test only. The original DUT and scoreboard are unchanged.
module kws_npu_stream_bad_window_tb;
  kws_npu_stream_tb u_test();
  initial begin
    wait (u_test.rst_ni === 1'b1);
    wait (u_test.output_valid_o === 1'b1);
    // The first causal result must have window_end=100. Force only the
    // observed output sideband, then let the original handshake checker fire.
    force u_test.output_window_end_o = 32'hffffffff;
    $display("CHECKER_INJECTION window_end first_valid forced=4294967295");
  end
endmodule
