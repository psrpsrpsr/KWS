`timescale 1ns/1ps
// Independent request/response checks for the production CU control master.
// The target is deliberately delayed and returns both OKAY and SLVERR.
module tb_cu_per_classify #(
  parameter bit GATING=1'b1,
  parameter bit ATTR_VALID=1'b1,
  parameter bit OPTIONAL_I2C=1'b0
);
  localparam integer I2S_SLOT=OPTIONAL_I2C?4:3;
  localparam integer LEAVES=OPTIONAL_I2C?5:4;
  localparam logic [31:0] ACTIVE=OPTIONAL_I2C?32'h17:32'h0b;
  localparam logic [31:0] PER_MASK=OPTIONAL_I2C?32'h07:32'h03;
  localparam logic [15:0] RESOURCE_MASK=OPTIONAL_I2C?16'h0007:16'h0003;
  localparam logic [31:0] I2S_ADDR=32'h1a102080+I2S_SLOT*128;
  localparam logic [31:0] I2S_CG=32'h1<<I2S_SLOT;
  localparam logic [31:0] HOLE_ADDR=32'h1a102080+(I2S_SLOT-1)*128;
  logic clk=0,rst_n=0;
  always #5 clk=~clk;
  logic req_valid=0,req_ready,req_write=0;
  logic [31:0] req_addr=0,req_data=0;
  logic rsp_valid,rsp_ready=0;
  logic [31:0] rsp_data;
  logic [1:0] rsp_resp;
  logic idle,per_ready=0,wake;
  logic [31:0] awaddr,wdata,araddr;
  logic [3:0] wstrb;
  logic awvalid,wvalid,arvalid,bready,rready;
  logic awready=0,wready=0,arready=0,bvalid=0,rvalid=0;
  logic [1:0] bresp=0,rresp=0;
  logic [31:0] rdata=0;
  integer checks=0,operations=0;
  kws_soc_ctrl_master #(
    .PER_CLK_GATING_ENABLE(GATING),.PER_ATTR_CONFIG_VALID(ATTR_VALID),
    .PER_CG_MASK(PER_MASK),.PER_RESOURCE_MASK(RESOURCE_MASK),
    .UDMA_ACTIVE_SLOT_MASK(ACTIVE),.N_UDMA_PERIPHS(LEAVES)
  ) dut (
    .clk_i(clk),.rst_ni(rst_n),.req_valid_i(req_valid),.req_ready_o(req_ready),
    .req_write_i(req_write),.req_addr_i(req_addr),.req_data_i(req_data),
    .rsp_valid_o(rsp_valid),.rsp_ready_i(rsp_ready),.rsp_data_o(rsp_data),.rsp_resp_o(rsp_resp),
    .idle_o(idle),.per_clk_ready_i(per_ready),.per_wake_req_o(wake),
    .awaddr_o(awaddr),.wdata_o(wdata),.araddr_o(araddr),.wstrb_o(wstrb),
    .awvalid_o(awvalid),.wvalid_o(wvalid),.arvalid_o(arvalid),.bready_o(bready),.rready_o(rready),
    .awready_i(awready),.wready_i(wready),.arready_i(arready),.bvalid_i(bvalid),.rvalid_i(rvalid),
    .bresp_i(bresp),.rresp_i(rresp),.rdata_i(rdata)
  );
  task automatic tick;
    @(posedge clk);#1;
  endtask
  task automatic check(input logic ok,input string why);
    checks++;
    if(ok!==1'b1)$fatal(1,"CU_PER_CLASSIFY_FAIL check=%0d op=%0d %s",checks,operations,why);
  endtask
  function automatic logic wanted_wake(input logic precise,input logic conservative);
    return GATING&&(ATTR_VALID?precise:conservative);
  endfunction
  task automatic transact(
    input logic write_op,input logic [31:0] address,input logic [31:0] value,
    input logic precise_wake,input logic conservative_wake,input logic [1:0] target_resp,
    input logic w_first,input logic ready_initial
  );
    logic expected_wake,local_error;
    logic [31:0] expected_data;
    expected_wake=wanted_wake(precise_wake,conservative_wake);
    local_error=|address[1:0];
    if(local_error)expected_wake=0;
    expected_data=write_op||local_error?32'b0:32'hac001234;
    operations++;
    @(negedge clk);
    check(req_ready&&idle,"ready before accepting request");
    req_valid=1;req_write=write_op;req_addr=address;req_data=value;per_ready=ready_initial;
    tick();
    check(wake==expected_wake,"accepted request wake classification");
    check(!req_ready,"one operation outstanding");
    if(expected_wake)check(!awvalid&&!wvalid&&!arvalid,"full initial WAIT_PER cycle even if ready was high");
    else if(!local_error)check(write_op?(awvalid&&wvalid):arvalid,"SYS request proceeds with root not ready");
    @(negedge clk);
    req_valid=0;req_write=!write_op;req_addr=32'hffffffff;req_data=32'hdeadbeef;
    if(expected_wake)begin
      if(!ready_initial)repeat(3)begin
        tick();check(wake&&!awvalid&&!wvalid&&!arvalid&&!rsp_valid,"wait for fresh root readiness");
      end
      @(negedge clk);per_ready=1;
      tick();
      check(wake&&(write_op?(awvalid&&wvalid):arvalid),"root ready releases retained request");
    end
    if(local_error)begin
      check(rsp_valid&&rsp_resp==2'b10&&!awvalid&&!wvalid&&!arvalid,"unaligned request is local SLVERR with no wake or AXI");
    end else if(write_op)begin
      repeat(2)begin
        tick();
        check(awvalid&&wvalid&&awaddr==address&&wdata==value&&wstrb==4'hf,
              "write payload held despite mutated upstream input");
        check(wake==expected_wake,"wake retained during write address/data stalls");
      end
      @(negedge clk);awready=!w_first;wready=w_first;
      tick();
      check(awvalid==w_first&&wvalid==!w_first&&!bready,"AW and W retire independently");
      repeat(2)begin
        tick();check(awvalid==w_first&&wvalid==!w_first&&wake==expected_wake,"unaccepted write channel stays valid");
      end
      @(negedge clk);awready=w_first;wready=!w_first;
      tick();
      check(!awvalid&&!wvalid&&bready,"write enters B response only after both handshakes");
      @(negedge clk);awready=0;wready=0;
      repeat(2)begin
        tick();check(bready&&!rsp_valid&&wake==expected_wake,"wake covers delayed B response");
      end
      @(negedge clk);bresp=target_resp;bvalid=1;
      tick();
      @(negedge clk);bvalid=0;
    end else begin
      repeat(2)begin
        tick();check(arvalid&&araddr==address&&wake==expected_wake,"read address held under AR backpressure");
      end
      @(negedge clk);arready=1;
      tick();
      check(!arvalid&&rready,"one AR transfer then wait R");
      @(negedge clk);arready=0;
      repeat(2)begin
        tick();check(rready&&!rsp_valid&&wake==expected_wake,"wake covers delayed R response");
      end
      @(negedge clk);rdata=32'hac001234;rresp=target_resp;rvalid=1;
      tick();
      @(negedge clk);rvalid=0;
    end
    repeat(3)begin
      tick();
      check(rsp_valid&&rsp_resp==(local_error?2'b10:target_resp)&&rsp_data==expected_data,
            "exact target response retained under internal backpressure");
      check(wake==expected_wake&&!req_ready&&!awvalid&&!wvalid&&!arvalid,
            "wake retained until internal response retirement");
    end
    @(negedge clk);rsp_ready=1;
    tick();
    check(req_ready&&idle&&!rsp_valid&&!wake,"internal response retirement releases wake once");
    @(negedge clk);rsp_ready=0;per_ready=0;
  endtask
  initial begin
    repeat(3)tick();@(negedge clk);rst_n=1;tick();
    transact(0,I2S_ADDR,0,0,1,0,0,0);
    transact(1,I2S_ADDR+4,32'h12345678,0,1,0,1,0);
    transact(0,32'h1a102080,0,1,1,0,0,0); // UART CG slot0
    transact(1,32'h1a102100,32'h55,1,1,0,0,1); // QSPI, ready initially high
    transact(0,32'h1a107088,0,0,0,0,0,0); // SYS manager ownership status
    transact(0,32'h10000070,0,0,0,0,0,0); // SYS NPU IRQ status
    transact(1,32'h10000070,2,0,0,0,1,0); // SYS IRQ W1C service
    transact(1,32'h1a107080,16,0,1,0,0,0); // I2S resource bit4
    transact(1,32'h1a107084,16,0,1,0,1,0);
    transact(1,32'h1a107080,1,1,1,0,1,0);
    transact(1,32'h1a107084,17,1,1,0,0,0); // mixed resource mask
    transact(1,32'h1a107044,16,0,1,0,0,0); // CPU OFFER alias still target checked
    transact(1,32'h1a107048,1,1,1,2,1,0); // propagate target SLVERR
    transact(1,32'h1a107420,I2S_CG,0,1,0,0,0);
    transact(1,32'h1a107424,I2S_CG,0,1,0,1,0);
    transact(1,32'h1a107420,1,1,1,0,1,0);
    transact(1,32'h1a107424,1,1,1,0,0,0); // CG CLR also requires PER
    transact(1,32'h1a107420,I2S_CG|2,1,1,0,0,0);
    transact(1,32'h1a107400,I2S_CG,0,1,2,0,0); // CPU alias, no permission bypass
    transact(1,32'h1a107404,2,1,1,2,1,0);
    transact(1,32'h1a102000,I2S_CG,1,1,0,0,0); // whole CG replaces old PER bits
    transact(1,32'h1a102000,0,1,1,0,1,0);
    transact(0,32'h1a102000,0,0,1,0,0,0); // CG status remains SYS
    transact(0,HOLE_ADDR,0,0,1,2,0,0); // inactive in-range slot
    transact(1,32'h1a102080+LEAVES*128,1,0,1,2,1,0); // out-of-range slot
    transact(1,32'h1a107080,32'h00010001,0,1,2,0,0); // malformed bitmap preserved
    transact(1,32'h1a107420,32'h80000000,0,1,2,0,0); // absent clock bit preserved
    transact(0,I2S_ADDR+1,0,0,1,0,0,0);
    transact(1,32'h1a107421,1,1,1,0,0,0);
    if(OPTIONAL_I2C)begin
      transact(0,32'h1a102180,0,1,1,0,0,0);
      transact(1,32'h1a107080,4,1,1,0,1,0);
    end
    // Reset while waiting is the only way to discard a retained command.
    @(negedge clk);req_valid=1;req_write=0;req_addr=32'h1a102080;req_data=0;
    tick();
    check(wake==GATING,"reset scenario wake classification");
    @(negedge clk);req_valid=0;rst_n=0;#1;
    check(!wake&&!awvalid&&!wvalid&&!arvalid&&!rsp_valid,"reset removes all request/response outputs");
    repeat(2)tick();@(negedge clk);rst_n=1;tick();
    check(idle&&req_ready&&!wake&&!rsp_valid,"reset request never reappears");
    $display("CU_PER_CLASSIFY_PASS gating=%0d attr_valid=%0d i2c=%0d checks=%0d operations=%0d",GATING,ATTR_VALID,OPTIONAL_I2C,checks,operations);
    $finish;
  end
  initial begin #100000;$fatal(1,"CU_PER_CLASSIFY_TIMEOUT");end
endmodule
module tb_cu_per_classify_i2c;
  tb_cu_per_classify #(.OPTIONAL_I2C(1'b1)) u_test();
endmodule
module tb_cu_per_classify_fallback;
  tb_cu_per_classify #(.ATTR_VALID(1'b0)) u_test();
endmodule
module tb_cu_per_classify_disabled;
  tb_cu_per_classify #(.GATING(1'b0)) u_test();
endmodule
