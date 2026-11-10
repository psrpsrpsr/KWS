`timescale 1ns/1ps
module soc_debug_guard_tb;
  logic clk=0,rst=0,req=0,read_op=1;
  logic task_active=0;
  logic [31:0] addr=0;
  wire [4:0] gnt,valid,error,mreq;
  logic [4:0] ret=0;
  logic grant=0;
  wire [31:0] maddr[5],data[5];
  integer checks=0;
  always #5 clk=~clk;
  for(genvar i=0;i<5;i++)begin:g
    soc_access_guard #(.SOURCE_ID(i)) dut(
      .clk_i(clk),.rst_ni(rst),.task_active_i(task_active),
      .s_req_i(req),.s_add_i(addr),.s_wen_i(read_op),.s_wdata_i(32'h12345678),.s_be_i(4'hf),
      .s_gnt_o(gnt[i]),.s_r_valid_o(valid[i]),.s_r_rdata_o(data[i]),.s_r_opc_o(error[i]),
      .m_req_o(mreq[i]),.m_add_o(maddr[i]),.m_wen_o(),.m_wdata_o(),.m_be_o(),
      .m_gnt_i(grant),.m_r_valid_i(ret[i]),.m_r_rdata_i(32'h76543210),.m_r_opc_i(1'b0),
      .cpu_owned_i(16'hffff),.npu_owned_i(16'd0),.reserved_i(16'd0),.freeze_i(16'd0),.supported_i(16'hffff),
      .resource_busy_o(),.idle_o(),.fault_o(),.fault_addr_o(),.fault_reason_o());
    always @(posedge clk)ret[i]<=rst && mreq[i] && grant;
  end
  task automatic access(input logic[31:0] a,input logic rd,input logic[4:0] allow);
    logic[4:0] seen;
    @(negedge clk);addr=a;read_op=rd;req=1;grant=0;seen=0;
    @(posedge clk);if(gnt!==5'b11111)$fatal(1,"not ready");
    @(negedge clk);req=0;
    if(mreq!==allow)$fatal(1,"permissions addr=%h rd=%b got=%b want=%b",a,rd,mreq,allow);
    for(integer i=0;i<5;i++)if(!allow[i])begin
      if(!valid[i]||!error[i]||data[i]!==0)$fatal(1,"rejection missing");seen[i]=1;
    end
    repeat(3)begin
      @(negedge clk);
      if(mreq!==allow)$fatal(1,"request changed while stalled");
      for(integer i=0;i<5;i++)if(allow[i]&&maddr[i]!==a)$fatal(1,"stalled address changed");
    end
    grant=1;
    repeat(4)begin
      @(negedge clk);
      for(integer i=0;i<5;i++)if(valid[i]&&!seen[i])begin
        if(!allow[i]||error[i]||data[i]!==32'h76543210)$fatal(1,"response mismatch");seen[i]=1;
      end
    end
    if(seen!==5'b11111)$fatal(1,"missing completion");checks++;
  endtask
  initial begin
    repeat(3)@(negedge clk);rst=1;
    access(32'h1a110300,1,5'b01101);
    access(32'h1a110338,1,5'b01101);access(32'h1a11037c,1,5'b01101);
    access(32'h1a110800,1,5'b01101);access(32'h1a110894,1,5'b01101);
    access(32'h1a1102fc,1,5'b00101);access(32'h1a110304,1,5'b01101);
    access(32'h1a110308,1,5'b00101);access(32'h1a110304,0,5'b00101);
    access(32'h1a110334,1,5'b00101);access(32'h1a110380,1,5'b00101);
    access(32'h1a1107fc,1,5'b00101);access(32'h1a110898,1,5'b01101);
    access(32'h1a11089c,1,5'b01101);access(32'h1a1108a0,1,5'b00101);
    access(32'h1a110100,1,5'b00101);access(32'h1a110400,1,5'b00101);
    access(32'h1a110800,0,5'b00101);access(32'h1a110338,0,5'b00101);
    access(32'h1a110802,1,5'b00000);
    access(32'h1a104000,1,5'b00101);
    access(32'h1c008000,1,5'b11111);access(32'h1c008000,0,5'b10111);
    access(32'h1a000080,1,5'b11111);access(32'h1a000080,0,5'b00000);
    // Active task permits only IRQ service writes for CPU/debug. CU remains
    // authorized; instruction and other untrusted ports stay prohibited.
    task_active=1;
    access(32'h10000010,0,5'b00111);access(32'h10000014,0,5'b00111);
    access(32'h10000014,1,5'b00111);
    access(32'h10000004,0,5'b00010);access(32'h10000018,0,5'b00010);
    access(32'h10000804,0,5'b00010);access(32'h10000904,0,5'b00010);
    access(32'h10000012,0,5'b00000);
    $display("SOC_DEBUG_GUARD_PASS checks=%0d sources=5 backpressure=3",checks);$finish;
  end
  initial begin #100us;$fatal(1,"guard watchdog");end
endmodule
