`timescale 1ns/1ps

module cim_cmd_param_fetch_tb;
  import kws_npu_pkg::*;

  logic clk_i;
  logic rst_ni;
  logic flush_i;
  logic cmd_valid_i;
  logic cmd_ready_o;
  op_cmd_t cmd_i;
  logic launch_valid_o;
  logic launch_ready_i;
  op_cmd_t launch_cmd_o;
  logic signed [15:0] cim_pre_mult_o;
  logic [5:0] cim_pre_shift_o;
  npu_round_e cim_pre_round_o;
  logic param_req_valid_o;
  logic param_req_ready_i;
  logic [PARAM_ROW_W-1:0] param_req_row_o;
  logic param_rsp_valid_i;
  logic param_rsp_ready_o;
  logic [511:0] param_rsp_data_i;
  logic busy_o;

  logic req_stalled_q;
  logic [PARAM_ROW_W-1:0] req_row_stalled_q;
  logic launch_stalled_q;
  op_cmd_t launch_cmd_stalled_q;
  logic signed [15:0] mult_stalled_q;
  logic [5:0] shift_stalled_q;
  npu_round_e round_stalled_q;

  cim_cmd_param_fetch dut (
    .clk_i,
    .rst_ni,
    .flush_i,
    .cmd_valid_i,
    .cmd_ready_o,
    .cmd_i,
    .launch_valid_o,
    .launch_ready_i,
    .launch_cmd_o,
    .cim_pre_mult_o,
    .cim_pre_shift_o,
    .cim_pre_round_o,
    .param_req_valid_o,
    .param_req_ready_i,
    .param_req_row_o,
    .param_rsp_valid_i,
    .param_rsp_ready_o,
    .param_rsp_data_i,
    .busy_o
  );

  always #5 clk_i = ~clk_i;

  task automatic fail(input string message);
    $fatal(1, "cim_cmd_param_fetch_tb failure: %s", message);
  endtask

  function automatic logic [127:0] make_record(
    input logic signed [15:0] multiplier,
    input logic [5:0] shift,
    input npu_round_e round_mode,
    input logic [31:0] marker
  );
    logic [127:0] record;
    begin
      record = '0;
      record[31:0]  = marker;
      record[79:64] = multiplier;
      record[85:80] = shift;
      record[87:86] = round_mode;
      record[127:96] = ~marker;
      return record;
    end
  endfunction

  function automatic logic signed [15:0] bank_multiplier(
    input int unsigned bank
  );
    case (bank)
      0: return 16'sd1234;
      1: return -16'sd2345;
      2: return 16'sd30001;
      default: return -16'sd30002;
    endcase
  endfunction

  function automatic logic [5:0] bank_shift(input int unsigned bank);
    case (bank)
      0: return 6'd3;
      1: return 6'd11;
      2: return 6'd27;
      default: return 6'd39;
    endcase
  endfunction

  function automatic npu_round_e bank_round(input int unsigned bank);
    return bank[0] ? ROUND_TIES_AWAY : ROUND_ARSHIFT;
  endfunction

  function automatic logic [511:0] make_param_line;
    logic [511:0] line;
    begin
      for (int unsigned bank = 0; bank < 4; bank++) begin
        line[bank*128 +: 128] = make_record(
            bank_multiplier(bank), bank_shift(bank), bank_round(bank),
            32'hca00_0000 + bank);
      end
      return line;
    end
  endfunction

  always @(posedge clk_i) begin
    if (!rst_ni) begin
      req_stalled_q    <= 1'b0;
      launch_stalled_q <= 1'b0;
    end else begin
      if (!flush_i && req_stalled_q &&
          ((!param_req_valid_o) ||
           (param_req_row_o !== req_row_stalled_q)))
        fail("parameter request changed while backpressured");
      req_stalled_q <= param_req_valid_o && !param_req_ready_i;
      if (param_req_valid_o && !param_req_ready_i)
        req_row_stalled_q <= param_req_row_o;

      if (!flush_i && launch_stalled_q &&
          ((!launch_valid_o) ||
           (launch_cmd_o !== launch_cmd_stalled_q) ||
           (cim_pre_mult_o !== mult_stalled_q) ||
           (cim_pre_shift_o !== shift_stalled_q) ||
           (cim_pre_round_o !== round_stalled_q)))
        fail("launch command/P2 parameters changed while backpressured");
      launch_stalled_q <= launch_valid_o && !launch_ready_i;
      if (launch_valid_o && !launch_ready_i) begin
        launch_cmd_stalled_q <= launch_cmd_o;
        mult_stalled_q       <= cim_pre_mult_o;
        shift_stalled_q      <= cim_pre_shift_o;
        round_stalled_q      <= cim_pre_round_o;
      end
    end
  end

  task automatic send_command(
    input logic [PARAM_INDEX_W-1:0] param_base,
    input logic [15:0] job_id,
    input logic [6:0] tag
  );
    @(negedge clk_i);
    cmd_i = '0;
    cmd_i.job_id          = job_id;
    cmd_i.op_tag          = tag;
    cmd_i.desc_index      = tag;
    cmd_i.desc.opcode     = OP_PWCONV;
    cmd_i.desc.engine     = ENG_CIM;
    cmd_i.desc.param_base = param_base;
    cmd_i.desc.cin        = 6'd16;
    cmd_i.desc.cout       = 6'd16;
    cmd_i.desc.hin        = 6'd1;
    cmd_i.desc.hout       = 6'd1;
    cmd_i.desc.width      = 7'd8;
    cmd_i.expected_output_count = 17'd128;
    cmd_valid_i = 1'b1;
    while (!cmd_ready_o) @(negedge clk_i);
    @(posedge clk_i);
    @(negedge clk_i);
    cmd_valid_i = 1'b0;
  endtask

  task automatic accept_param_request(
    input logic [PARAM_ROW_W-1:0] expected_row,
    input int unsigned stall_cycles
  );
    while (!param_req_valid_o) @(negedge clk_i);
    repeat (stall_cycles) begin
      @(posedge clk_i);
      @(negedge clk_i);
      if (!param_req_valid_o || (param_req_row_o !== expected_row))
        fail("parameter request did not remain stable during stall");
    end
    param_req_ready_i = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    param_req_ready_i = 1'b0;
  endtask

  task automatic return_param_line(input int unsigned response_delay);
    repeat (response_delay) begin
      @(posedge clk_i);
      @(negedge clk_i);
      if (param_rsp_ready_o && param_rsp_valid_i)
        fail("unexpected parameter response handshake during delay");
    end
    param_rsp_data_i  = make_param_line();
    param_rsp_valid_i = 1'b1;
    while (!param_rsp_ready_o) @(negedge clk_i);
    @(posedge clk_i);
    @(negedge clk_i);
    param_rsp_valid_i = 1'b0;
  endtask

  task automatic accept_launch(
    input op_cmd_t expected_cmd,
    input int unsigned bank,
    input int unsigned stall_cycles
  );
    while (!launch_valid_o) @(negedge clk_i);
    repeat (stall_cycles) begin
      @(posedge clk_i);
      @(negedge clk_i);
      if (!launch_valid_o) fail("launch valid dropped during stall");
    end
    if (launch_cmd_o !== expected_cmd)
      fail("launch command did not preserve accepted command");
    if (cim_pre_mult_o !== bank_multiplier(bank))
      fail($sformatf("bank %0d P2 multiplier mismatch", bank));
    if (cim_pre_shift_o !== bank_shift(bank))
      fail($sformatf("bank %0d P2 shift mismatch", bank));
    if (cim_pre_round_o !== bank_round(bank))
      fail($sformatf("bank %0d P2 round mode mismatch", bank));
    launch_ready_i = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    launch_ready_i = 1'b0;
  endtask

  task automatic run_bank_case(
    input int unsigned bank,
    input logic [PARAM_ROW_W-1:0] row,
    input logic [15:0] job_id
  );
    op_cmd_t expected_cmd;
    logic [PARAM_INDEX_W-1:0] param_base;
    begin
      param_base = {row, bank[1:0]};
      send_command(param_base, job_id, 7'(bank + 10));
      expected_cmd = cmd_i;
      accept_param_request(row, bank + 1);
      return_param_line(2);
      accept_launch(expected_cmd, bank, 4 - bank);
      if (busy_o) fail("fetch block remained busy after launch handshake");
    end
  endtask

  initial begin
    clk_i = 1'b0;
    rst_ni = 1'b0;
    flush_i = 1'b0;
    cmd_valid_i = 1'b0;
    cmd_i = '0;
    launch_ready_i = 1'b0;
    param_req_ready_i = 1'b0;
    param_rsp_valid_i = 1'b0;
    param_rsp_data_i = '0;

    repeat (5) @(posedge clk_i);
    @(negedge clk_i);
    rst_ni = 1'b1;

    if ((PARAM_BANK_DEPTH != 512) || (PARAM_RECORDS != 2048) ||
        (PARAM_INDEX_W != 11) || (PARAM_ROW_W != 9))
      fail("parameter SRAM capacity/width constants mismatch");

    // Four rows deliberately differ so both row decode and all four bank
    // slices of the 512-bit line are independently exercised.
    run_bank_case(0, 9'd3, 16'h1000);
    run_bank_case(1, 9'd17, 16'h1001);
    run_bank_case(2, 9'd65, 16'h1002);
    // Record 511 is bank 3 / row 127; record 512 crosses into row 128.
    run_bank_case(3, 9'd127, 16'h1511);
    run_bank_case(0, 9'd128, 16'h0512);
    // Record 2047 is the final representable/valid parameter record.
    run_bank_case(3, 9'd511, 16'h2047);

    // Flush while the parameter request is stalled: the old transaction is
    // cancelled and IDLE/ready must be restored after flush deassertion.
    send_command({9'd22, 2'd2}, 16'h2000, 7'd40);
    while (!param_req_valid_o) @(negedge clk_i);
    repeat (2) @(posedge clk_i);
    @(negedge clk_i);
    flush_i = 1'b1;
    #1;
    if (param_req_valid_o || cmd_ready_o || launch_valid_o)
      fail("flush did not suppress request/command interfaces");
    @(posedge clk_i);
    @(negedge clk_i);
    flush_i = 1'b0;
    #1;
    if (!cmd_ready_o || busy_o)
      fail("block did not recover to IDLE after request-stage flush");

    // Flush an already prepared but backpressured launch, then prove that a
    // fresh command/parameter sequence completes without stale output.
    send_command({9'd23, 2'd1}, 16'h2001, 7'd41);
    accept_param_request(9'd23, 1);
    return_param_line(0);
    while (!launch_valid_o) @(negedge clk_i);
    repeat (2) @(posedge clk_i);
    @(negedge clk_i);
    flush_i = 1'b1;
    #1;
    if (launch_valid_o || cmd_ready_o)
      fail("flush did not cancel stalled launch");
    @(posedge clk_i);
    @(negedge clk_i);
    flush_i = 1'b0;
    #1;
    if (!cmd_ready_o) fail("block did not recover after output-stage flush");

    run_bank_case(3, 9'd31, 16'h3003);

    $display("cim_cmd_param_fetch_tb PASS");
    $finish;
  end

endmodule
