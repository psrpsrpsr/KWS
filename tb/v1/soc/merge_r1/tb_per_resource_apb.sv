// Adapted from imported SoC v4 directed tests for the current production tree.
`timescale 1ns/1ps

// The production manager APB wake path drives the production sleep guard
// and root gate. Resource endpoints capture only side effects actually issued.
module tb_per_resource_apb;
  logic sys_clk=0, raw_clk=0, rst_n=0;
  always #5 sys_clk=~sys_clk;
  always #37 raw_clk=~raw_clk;
  logic per_clk, per_ready, sleep_req, wake, pready, error;
  logic psel=0, penable=0, write_cmd=0;
  logic [11:0] addr=0;
  logic [31:0] wdata=0, rdata;
  logic [3:0] strobe=4'hf;
  logic set_valid, clr_valid, cpu_valid, npu_valid;
  logic [31:0] set_mask, clr_mask;
  logic [31:0] cg_value=32'h8, cg_ack=32'h8;
  integer edges=0, checks=0, sets=0, clears=0, cpu_commands=0, npu_commands=0, wake_accesses=0;

  soc_per_root_gate u_root(.sys_clk_i(sys_clk),.sys_rst_ni(rst_n),.per_clk_raw_i(raw_clk),
    .per_rst_ni(rst_n),.test_en_i(1'b0),.sleep_req_i(sleep_req),.per_clk_o(per_clk),
    .per_clk_ready_o(per_ready));
  soc_per_sleep_guard #(.PER_CG_MASK(32'hf7),.PER_RESOURCE_MASK(16'h00ef)) u_guard(
    .sleep_ok_i(1'b1),.wake_req_i(wake),.cg_value_i(cg_value),.cg_ack_i(cg_ack),
    .resource_busy_i(16'h0010),.sleep_req_o(sleep_req));
  soc_resource_apb #(.PULP_N_I2C(0),.PULP_N_I2S(1),
    .PER_CG_MASK(32'hf7),.PER_RESOURCE_MASK(16'h00ef)) u_manager(
    .clk_i(sys_clk),.rst_ni(rst_n),.per_clk_ready_i(per_ready),.per_wake_req_o(wake),
    .psel_i(psel),.penable_i(penable),.pwrite_i(write_cmd),.paddr_i(addr),.pwdata_i(wdata),
    .pstrb_i(strobe),.prdata_o(rdata),.pready_o(pready),.pslverr_o(error),
    .cpu_cmd_valid_o(cpu_valid),.cpu_cmd_ready_i(1'b1),.cpu_cmd_op_o(),.cpu_cmd_mask_o(),
    .npu_cmd_valid_o(npu_valid),.npu_cmd_ready_i(1'b1),.npu_reclaim_i(1'b0),
    .npu_cmd_op_o(),.npu_cmd_mask_o(),.cpu_seq_i(32'd0),.cpu_result_i(4'd0),
    .npu_seq_i(32'hdefaced0),.npu_result_i(4'd0),.present_i(16'h0011),.supported_i(16'h0011),
    .authorized_i(16'h0011),.cpu_owned_i(16'h0001),.npu_owned_i(16'h0010),.reserved_i(16'b0),
    .freeze_i(16'b0),.periph_idle_i(16'h0011),.guard_busy_i(16'b0),.event_pending_i(16'b0),
    .fault_mask_i(16'b0),.fault_i(1'b0),.fault_addr_i(32'b0),.fault_source_i(4'b0),
    .fault_reason_i(4'b0),.fault_irq_o(),.event_index_o(),.cpu_event_index_o(),
    .event_status_i(32'b0),.cpu_event_status_i(32'b0),.event_cmd_valid_o(),.event_cmd_id_o(),
    .event_cmd_op_o(),.event_cmd_error_i(1'b0),.cg_set_valid_o(set_valid),.cg_clr_valid_o(clr_valid),
    .cg_set_mask_o(set_mask),.cg_clr_mask_o(clr_mask),.cg_value_i(cg_value),.cg_ack_i(cg_ack),
    .cfg_valid_o(),.cfg_write_o(),.cfg_addr_o(),.cfg_wdata_o(),.cfg_wstrb_o(),
    .cfg_ready_i(1'b1),.cfg_rdata_i(32'b0),.cfg_error_i(1'b0));

  task automatic check(input logic condition, input string description);
    if (condition !== 1'b1) $fatal(1,"RESOURCE_CHECK_FAIL %s addr=%h",description,addr);
    checks++;
  endtask

  always @(posedge per_clk) if(rst_n) edges++;
  always @(posedge sys_clk) begin
    if (rst_n && psel) begin
      if (wake && !per_ready) check(!pready&&!set_valid&&!clr_valid&&!cpu_valid&&!npu_valid,
                                     "PER wait masks manager acceptance and all side effects");
      if (set_valid) begin cg_value<=cg_value|set_mask; sets++; end
      if (clr_valid) begin cg_value<=cg_value&~clr_mask; clears++; end
      if (cpu_valid) cpu_commands++;
      if (npu_valid) npu_commands++;
    end
  end

  task automatic wait_off;
    integer before_edges;
    wait(!per_ready);
    repeat(14)@(negedge raw_clk);
    before_edges=edges;
    repeat(4)@(negedge raw_clk);
    check(!per_clk&&edges==before_edges,"actual PER root is stopped");
  endtask

  task automatic access(input logic write_op, input logic [11:0] offset, input logic [31:0] payload,
                        input logic [3:0] strobes, input logic wakes, input logic fails,
                        input logic [31:0] expected_read=0);
    integer edges_before;
    logic root_was_off;
    @(negedge sys_clk);
    edges_before=edges;
    root_was_off=!per_ready;
    psel=1;penable=0;write_cmd=write_op;addr=offset;wdata=payload;strobe=strobes;
    @(posedge sys_clk);
    check(wake==wakes,"manager wake is visible during APB SETUP");
    check(!set_valid&&!clr_valid&&!cpu_valid&&!npu_valid,"APB SETUP never commits a side effect");
    @(negedge sys_clk);
    penable=1;
    do @(posedge sys_clk); while (!pready);
    check(error==fails,"manager APB response matches request legality");
    if (!write_op) check(rdata==expected_read,"SYS manager read payload");
    if (wakes && root_was_off) begin
      check(per_ready&&edges>edges_before,"fresh PER edge before manager commit");
      wake_accesses++;
    end
    if (!wakes && root_was_off) check(!per_ready&&edges==edges_before,"SYS or malformed access leaves PER off");
    @(negedge sys_clk);
    psel=0;penable=0;
  endtask

  initial begin
    repeat(8)@(negedge sys_clk);
    rst_n=1;
    wait(per_ready);
    wait_off();
    access(0,12'h090,0,4'hf,0,0,32'hdefaced0);
    access(1,12'h400,1,4'h3,0,1);
    access(0,12'h428,0,4'hf,0,0,32'h8); // SYS read of I2S CG VALUE.
    access(1,12'h420,8,4'hf,0,0); // NPU SET of only the SYS I2S leaf.
    access(1,12'h080,16,4'hf,0,0); // I2S-only resource command stays on SYS.
    access(1,12'h400,1,4'hf,1,0); // CPU sets the UART PER leaf while the root is off.
    cg_ack[0]=1;
    repeat(8)@(negedge raw_clk);
    check(per_ready&&cg_value==9,"accepted SET keeps the production sleep guard awake");
    access(1,12'h404,1,4'hf,1,0);
    repeat(8)@(negedge raw_clk);
    check(per_ready&&cg_value==8&&cg_ack==9,"pending leaf ACK prevents early close after CLR");
    @(negedge sys_clk);
    cg_ack[0]=0;
    wait_off();
    access(1,12'h404,1,4'hf,1,0); // Idempotent CLR still follows the PER wake path.
    wait_off();
    access(1,12'h044,1,4'hf,1,0);
    wait_off();
    access(1,12'h080,1,4'hf,1,0);
    wait_off();
    access(1,12'h084,1,4'hf,1,0);
    wait_off();
    check(sets==2&&clears==2&&cpu_commands==1&&npu_commands==3,"one side effect per accepted command");
    $display("PER_GATE_RESOURCE_PASS checks=%0d wake_accesses=%0d sets=%0d clears=%0d cpu=%0d npu=%0d",
             checks,wake_accesses,sets,clears,cpu_commands,npu_commands);
    $finish;
  end

  initial begin #100000; $fatal(1,"RESOURCE_WATCHDOG addr=%h wake=%b ready=%b",addr,wake,per_ready); end
endmodule
