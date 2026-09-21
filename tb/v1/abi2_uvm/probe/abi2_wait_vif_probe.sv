`timescale 1ns/1ps
interface wait_probe_if(input bit clk);
  int count=0;
endinterface
class wait_probe_state;
  int count;
endclass
class wait_probe_test;
  virtual wait_probe_if vif;
  wait_probe_state state;
  bit event_seen,clock_seen;
  task check_event();
    wait(state.count==505 && vif.count>0);
    event_seen=1; $display("WAIT_EVENT woke at %0t",$time);
  endtask
  task check_clock();
    while(!(state.count==505 && vif.count>0)) @(negedge vif.clk);
    clock_seen=1; $display("WAIT_CLOCK woke at %0t",$time);
  endtask
endclass
module abi2_wait_vif_probe;
  bit clk=0;
  always #5 clk=~clk;
  wait_probe_if bus(clk);
  wait_probe_test test;
  initial begin
    test=new; test.state=new; test.vif=bus;
    fork
      test.check_event();
      test.check_clock();
      begin
        #20; test.state.count=505;
        #20; bus.count=1;
        #20;
        $display("WAIT_PROBE event=%0d clock=%0d state=%0d vif=%0d",test.event_seen,test.clock_seen,test.state.count,bus.count);
        $finish;
      end
    join
  end
endmodule
