`timescale 1ns/1ps
// Fast control-only suite. Mock operator is explicitly NOT numerical RTL.
module kws_fe_sequencer_tb;
  logic clk=0;always #5 clk=~clk;
  logic rst_n=0,flush=0,abort_job=0,cv=0,cr,ce,cmd=0,ready,busy,done,dr=0;
  logic [2:0] ci;logic [127:0] cd,program_mem[0:4];logic [15:0] epoch=16'hfffe,out_epoch,job_epoch;
  logic [3:0] nd=5;logic [7:0] nf=101;logic [31:0] mult=1233805362;logic [5:0] shift=47;logic resource=1;
  logic [1:0] status;logic [8:0] retired;logic ov,oready,oa,od,odready;logic [2:0] opcode,rop;logic [6:0] frame,rf;logic [15:0] re;logic [1:0] rs;
  bit pending=0,block_issue=0,block_rsp=0,seen_abort=0;integer delay_q=0,inject=0,seed=1,issued=0,returned=0,full_jobs=0,mutations=0,checks=0,stalls=0;
  logic [31:0] rng;logic [15:0] me;logic [6:0] mf;logic [2:0] mo;
  kws_fe_sequencer dut(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.abort_i(abort_job),
    .cfg_valid_i(cv),.cfg_ready_o(cr),.cfg_index_i(ci),.cfg_data_i(cd),.cfg_error_o(ce),
    .cmd_valid_i(cmd),.cmd_ready_o(ready),.epoch_i(epoch),.descriptor_count_i(nd),.frame_count_i(nf),.multiplier_i(mult),.shift_i(shift),.resources_ready_i(resource),
    .busy_o(busy),.done_valid_o(done),.done_ready_i(dr),.status_o(status),.epoch_o(out_epoch),.retired_o(retired),
    .op_valid_o(ov),.op_ready_i(oready),.op_abort_o(oa),.opcode_o(opcode),.frame_o(frame),
    .op_done_valid_i(od),.op_done_ready_o(odready),.op_status_i(rs),.op_epoch_i(re),.op_frame_i(rf),.op_opcode_i(rop));
  assign oready=rst_n&&!flush&&!pending&&!block_issue&&(rng[0]||rng[3]);
  assign od=rst_n&&!flush&&pending&&delay_q==0&&!block_rsp;
  assign re=me^(inject==1?16'd1:16'd0);assign rf=mf^(inject==2?7'd1:7'd0);assign rop=mo^(inject==3?3'd1:3'd0);
  assign rs=inject==4?2'd2:inject==5?2'd3:inject==6?2'd1:(seen_abort?2'd1:2'd0);
  always @(negedge clk) rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};
  always @(posedge clk) begin
    if(!rst_n||flush) begin pending<=0;delay_q<=0;seen_abort<=0;end
    else begin
      if(busy&&(cr||ready)) $fatal(1,"SEQ busy config/start unlocked");
      if(ov&&!oready) stalls++;
      if(ov&&oready) begin
        if(pending||issued!=returned||opcode!==3'(issued%5+1)||frame!==7'(issued/5)||out_epoch!==job_epoch) $fatal(1,"SEQ operator order mismatch");
        pending<=1;delay_q<=1+integer'(rng[2:1]);me<=out_epoch;mf<=frame;mo<=opcode;seen_abort<=oa;issued++;
      end
      if(pending) begin
        if(oa) seen_abort<=1;
        if(delay_q>0) delay_q<=delay_q-1;
        if(od&&odready) begin pending<=0;returned++;end
      end
    end
  end
  task automatic cfg(input integer index,input logic [127:0] data,input bit want_error=0);
    begin
      @(negedge clk);cv=1;ci=3'(index);cd=data;@(posedge clk);if(!cr) $fatal(1,"SEQ config not ready");
      @(negedge clk);cv=0;if(ce!==want_error) $fatal(1,"SEQ config error mismatch");
    end
  endtask
  task automatic configure;
    begin for(integer i=0;i<5;i++) cfg(i,program_mem[i]);end
  endtask
  task automatic start_job;
    begin
      @(negedge clk);epoch++;job_epoch=epoch;issued=0;returned=0;cmd=1;
      @(posedge clk);if(!ready) $fatal(1,"SEQ not idle");@(negedge clk);cmd=0;
    end
  endtask
  task automatic finish_job(input integer code);
    integer guard;logic [33:0] snapshot;
    begin
      guard=0;while(!done) begin @(negedge clk);guard++;if(guard>12000) $fatal(1,"SEQ timeout");end
      if(status!==2'(code)||out_epoch!==job_epoch||pending||issued!=returned) $fatal(1,"SEQ success mismatch status=%0d expected=%0d",status,code);
      if(code==0) begin if(retired!=505||issued!=505||frame!=100) $fatal(1,"SEQ retirement count");full_jobs++;end
      if(code==3&&issued!=0) $fatal(1,"SEQ invalid program issued operation");
      snapshot={status,out_epoch,retired,frame};cmd=1;abort_job=1;
      repeat(4) begin @(negedge clk);if(!done||{status,out_epoch,retired,frame}!==snapshot||ov) $fatal(1,"SEQ held completion changed");end
      cmd=0;abort_job=0;dr=1;@(negedge clk);dr=0;checks++;
    end
  endtask
  task automatic full_job;
    begin start_job();finish_job(0);end
  endtask
  task automatic reach(input integer target);
    integer guard;
    begin guard=0;while(dut.state_q!=target) begin @(negedge clk);guard++;if(guard>12000) $fatal(1,"SEQ state missing");end end
  endtask
  initial begin
    if($value$plusargs("SEED=%d",seed)) begin end
    rng=seed;$readmemh("program.mem",program_mem);
    repeat(3) @(negedge clk);rst_n=1;
    start_job();finish_job(3);configure();cfg(5,0,1);full_job();
    for(integer slot=0;slot<5;slot++) for(integer bitno=0;bitno<128;bitno++) begin
      cfg(slot,program_mem[slot]^(128'd1<<bitno));start_job();finish_job(3);cfg(slot,program_mem[slot]);mutations++;
    end
    for(integer field=0;field<5;field++) begin
      case(field) 0:nd=4;1:nf=100;2:mult=1233805361;3:shift=46;4:resource=0;endcase
      start_job();finish_job(3);nd=5;nf=101;mult=1233805362;shift=47;resource=1;
    end
    for(integer st=1;st<=5;st++) begin
      block_issue=st==3;block_rsp=st==4;start_job();reach(st);abort_job=1;
      repeat(4) @(negedge clk);abort_job=0;block_issue=0;block_rsp=0;finish_job(1);full_job();
    end
    for(integer st=1;st<=6;st++) begin
      start_job();reach(st);flush=1;@(negedge clk);flush=0;
      repeat(4) begin @(negedge clk);if(done||busy||ov||pending) $fatal(1,"SEQ stale after flush");end
      full_job();
    end
    for(integer fault=1;fault<=6;fault++) begin
      block_rsp=1;start_job();reach(4);inject=fault;abort_job=1;block_rsp=0;
      finish_job(fault==6?1:2);inject=0;full_job();
    end
    block_rsp=1;start_job();reach(4);rst_n=0;@(negedge clk);rst_n=1;block_rsp=0;
    start_job();finish_job(3);configure();full_job();
    // 2 initial +640 mutations +5 metadata +10 abort/recovery +6 flush
    // recovery +12 response-fault/recovery +2 reset/reload =677 completions.
    if(full_jobs!=19||mutations!=640||checks!=677||stalls==0) $fatal(1,"SEQ coverage/count mismatch jobs=%0d checks=%0d",full_jobs,checks);
    $display("FE_SEQ_PASS full_jobs=%0d mutations=%0d checks=%0d stalls=%0d pending=0",full_jobs,mutations,checks,stalls);$finish;
  end
  initial begin #10000000;$fatal(1,"SEQ global timeout");end
endmodule
