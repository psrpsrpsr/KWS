`timescale 1ns/1ps
module kws_soc_resource_tb;
  import kws_soc_pkg::*;
  logic clk=0,rst=0,begin_req=0,run_req=0,stop_req=0,release_req=0,quiesce=0,reclaim=0;
  always #5 clk=~clk;
  logic configured,started,stopped,done,idle;
  logic [31:0] seq,error;
  logic [63:0] count;
  logic qv,qr,qw,rv=0,rr,stall=0;
  logic [31:0] qa,qd,rd=0;
  logic [1:0] rp=0;
  logic pending=0,active=0,inject=0,allow_redundant_release=0,allow_noop_claim=0;
  logic [31:0] manager_seq=0,grant=0,source_seq=0,event_index=0,event_mask=0;
  integer delay_q=0,claims=0,releases=0,starts=0,stops=0,cycles=0,event_pending=0,flushes=0;
  integer noop_claims=0,saved_claims=0,saved_stops=0;
  logic [31:0] saved_manager_seq;
  kws_soc_resource_ctrl dut(.clk_i(clk),.rst_ni(rst),.begin_i(begin_req),.run_i(run_req),
    .stop_i(stop_req),.release_i(release_req),.quiesce_i(quiesce),.reclaim_i(reclaim),.clkcfg_i(32'd0),
    .configured_o(configured),.started_o(started),.stopped_o(stopped),.done_o(done),.idle_o(idle),
    .source_seq_o(seq),.source_count_o(count),.error_o(error),
    .req_valid_o(qv),.req_ready_i(qr),.req_write_o(qw),.req_addr_o(qa),.req_data_o(qd),
    .rsp_valid_i(rv),.rsp_ready_o(rr),.rsp_data_i(rd),.rsp_resp_i(rp));
  assign qr=rst&&!pending&&!rv&&!stall;
  always @(posedge clk)if(rst)begin
    cycles<=cycles+1;
    if(event_pending!=0&&event_mask[0])event_pending<=event_pending-1;
    if(qv&&qr)begin
      pending<=1;delay_q<=2+cycles%4;rd<=0;rp<=0;
      if(inject&&qw&&qa==32'h1a102228)rp<=2;
      else if(qw)case(qa)
        32'h1a107080:begin
          if(allow_noop_claim&&reclaim)begin
            if(grant!=0)$fatal(1,"no-op CLAIM already owned");
            noop_claims<=noop_claims+1;
          end else begin grant<=16;manager_seq<=manager_seq+1;claims<=claims+1;end
        end
        32'h1a107084:begin
          if(active||event_mask!=0||(reclaim&&!allow_redundant_release))$fatal(1,"unsafe RELEASE");
          // The actual SoC treats a RELEASE already offered when CPU reclaim
          // wins as a harmless acknowledgement. CPU owns the handback.
          if(!reclaim)begin grant<=0;releases<=releases+1;end
        end
        32'h1a107200:event_index<=qd;
        32'h1a107208:begin
          if(qd==1)event_mask[event_index-12]<=1;
          else if(qd==2)event_mask[event_index-12]<=0;
          else if(qd==4)begin
            if(!reclaim||active)$fatal(1,"unsafe event FLUSH");
            event_pending<=0;flushes<=flushes+1;
          end
          else $fatal(1,"event command");
        end
        32'h1a102250:begin active<=1;source_seq<=source_seq+1;starts<=starts+1;end
        32'h1a102248:begin active<=0;stops<=stops+1;end
        default:begin end
      endcase
      else case(qa)
        32'h1a107090:rd<=manager_seq;
        32'h1a107088:rd<=grant;
        32'h1a10708c,32'h1a10720c:rd<=0;
        32'h1a107204:rd<=32'h400|(event_mask[event_index-12]?32'h200:0)|(event_index==12?event_pending:0);
        32'h1a102254:rd<={31'b0,active};
        32'h1a102258:rd<=88;
        32'h1a102260:rd<=0;
        32'h1a10225c:rd<=source_seq;
        default:$fatal(1,"unexpected read %h",qa);
      endcase
    end
    if(pending)begin
      if(delay_q!=0)delay_q<=delay_q-1;
      else begin pending<=0;rv<=1;end
    end
    if(rv&&rr)rv<=0;
  end
  task automatic begin_session;
    @(negedge clk);stop_req=0;run_req=0;release_req=0;quiesce=0;reclaim=0;begin_req=1;
    @(negedge clk);begin_req=0;
  endtask
  task automatic drain_session;
    wait(stopped);@(negedge clk);release_req=1;wait(done);@(negedge clk);
    if(!idle||active||event_mask!=0||error!=0)$fatal(1,"drain error=%h idle=%b",error,idle);
  endtask
  initial begin
    repeat(4)@(negedge clk);rst=1;
    begin_session();wait(configured);@(negedge clk);run_req=1;wait(started);
    @(negedge clk);stop_req=1;drain_session();
    if(claims!=1||releases!=1||seq!=1||count!=88)$fatal(1,"normal lifecycle");
    // CPU quiesce before START: no source launch, no competing CU RELEASE.
    begin_session();wait(configured);@(negedge clk);quiesce=1;reclaim=1;drain_session();
    if(starts!=1||releases!=1||count!=0)$fatal(1,"pre-start reclaim");
    grant=0;
    // A pending event acquired before SUBSCRIBE must be flushed under freeze,
    // after source retirement; otherwise event drain would wait forever.
    begin_session();wait(claims==3);@(negedge clk);quiesce=1;reclaim=1;event_pending=3;
    drain_session();
    if(flushes!=1||event_pending!=0||starts!=1||releases!=1)$fatal(1,"early pending event reclaim");
    grant=0;
    // VALID already offered while backpressured must remain stable on quiesce.
    begin_session();wait(configured);@(negedge clk);stall=1;run_req=1;
    @(negedge clk);quiesce=1;reclaim=1;
    repeat(5)begin @(negedge clk);if(!qv||!qw||qa!=32'h1a102250||qd!=1)$fatal(1,"held START withdrawn");end
    stall=0;drain_session();
    if(starts!=2||releases!=1||count!=88)$fatal(1,"held START reclaim");
    grant=0;
    // An external quiesce has no manager RECLAIM transaction. It must still
    // return ownership with RELEASE after the source and events drain.
    begin_session();wait(configured);@(negedge clk);run_req=1;wait(started);
    @(negedge clk);quiesce=1;drain_session();
    if(starts!=3||releases!=2||grant!=0)$fatal(1,"external quiesce failed to release");
    // External early stop may subscribe pending events; FLUSH requires a real
    // manager freeze and would be illegal for an external-only quiesce.
    begin_session();wait(claims==6);@(negedge clk);quiesce=1;event_pending=3;
    drain_session();
    if(flushes!=1||event_pending!=0||releases!=3||grant!=0)$fatal(1,"external early event drain");
    // CPU reclaim wins while an already offered RELEASE is backpressured.
    // Retire that request, then ACK drain before the manager clears ownership.
    begin_session();wait(configured);@(negedge clk);run_req=1;wait(started);
    @(negedge clk);stop_req=1;wait(stopped);@(negedge clk);release_req=1;
    wait(dut.step_q==25);@(negedge clk);stall=1;
    @(negedge clk);quiesce=1;reclaim=1;allow_redundant_release=1;
    repeat(5)begin @(negedge clk);if(!qv||!qw||qa!=32'h1a107084||qd!=16)$fatal(1,"held RELEASE withdrawn");end
    stall=0;drain_session();
    if(grant!=16||releases!=3)$fatal(1,"reclaim ACK waited for ownership clear");
    grant=0;allow_redundant_release=0;
    // CPU reclaim before a CLAIM has been offered needs no peripheral access.
    // The already accepted sequence read still retires before drain ACK.
    saved_claims=claims;saved_stops=stops;saved_manager_seq=manager_seq;
    begin_session();wait(dut.step_q==0&&dut.waiting_q);
    @(negedge clk);quiesce=1;reclaim=1;drain_session();
    if(claims!=saved_claims||stops!=saved_stops||manager_seq!=saved_manager_seq||count!=0)
      $fatal(1,"pre-CLAIM reclaim touched unowned peripheral");
    // A CLAIM already presented on the bus cannot be withdrawn. The actual
    // SoC can ACK it without changing sequence/owner after CPU reclaim wins.
    // NPU must read ownership, then ACK drain without trying STOP or RELEASE.
    begin_session();wait(dut.step_q==1);@(negedge clk);stall=1;
    @(negedge clk);quiesce=1;reclaim=1;allow_noop_claim=1;
    repeat(5)begin @(negedge clk);if(!qv||!qw||qa!=32'h1a107080||qd!=16)$fatal(1,"held CLAIM withdrawn");end
    stall=0;drain_session();allow_noop_claim=0;
    if(noop_claims!=1||claims!=saved_claims||manager_seq!=saved_manager_seq||grant!=0||stops!=saved_stops||count!=0)
      $fatal(1,"held CLAIM reclaim failed to retire no-op");
    // Failed side effect: ownership is uncertain, so keep the backend isolated.
    begin_session();inject=1;wait(error!=0);
    repeat(30)@(negedge clk);
    if(idle||done||error!=ERR_RESOURCE)$fatal(1,"failed side effect fabricated retirement");
    $display("kws_soc_resource_tb PASS claims=%0d starts=%0d stops=%0d releases=%0d",claims,starts,stops,releases);$finish;
  end
  initial begin #1000000;$fatal(1,"resource watchdog step=%0d",dut.step_q);end
endmodule
