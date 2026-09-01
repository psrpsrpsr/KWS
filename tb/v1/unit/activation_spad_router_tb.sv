`timescale 1ns/1ps

module activation_spad_router_tb;
  import kws_npu_pkg::*;

  localparam logic [1:0] RD_NONE   = 2'd0;
  localparam logic [1:0] RD_OUTPUT = 2'd1;
  localparam logic [1:0] RD_NFU    = 2'd2;
  localparam logic [1:0] RD_CIM    = 2'd3;
  localparam logic [1:0] WR_NONE   = 2'd0;
  localparam logic [1:0] WR_INPUT  = 2'd1;
  localparam logic [1:0] WR_POSTOP = 2'd2;

  logic clk_i;
  logic rst_ni;
  logic flush_i;
  logic src_role_is_b_i;
  logic spad_src_role_is_b_o;
  logic [1:0] read_owner_i;
  logic [1:0] write_owner_i;
  logic [6:0] active_desc_index_i;
  npu_ctrl_state_e controller_state_i;

  logic output_rd_valid_i;
  logic output_rd_ready_o;
  npu_buffer_e output_rd_buffer_i;
  logic [3:0] output_rd_lane_valid_i;
  logic [3:0][12:0] output_rd_addr_i;
  logic output_rsp_valid_o;
  logic output_rsp_ready_i;
  logic [3:0] output_rsp_lane_valid_o;
  logic [3:0][23:0] output_rsp_data_o;
  logic output_rsp_bounds_error_o;

  logic nfu_rd_valid_i;
  logic nfu_rd_ready_o;
  npu_buffer_e nfu_rd_buffer_i;
  logic [3:0] nfu_rd_lane_valid_i;
  logic [3:0][12:0] nfu_rd_addr_i;
  logic nfu_rsp_valid_o;
  logic nfu_rsp_ready_i;
  logic [3:0] nfu_rsp_lane_valid_o;
  logic [3:0][23:0] nfu_rsp_data_o;
  logic nfu_rsp_bounds_error_o;

  logic cim_rd_valid_i;
  logic cim_rd_ready_o;
  npu_buffer_e cim_rd_buffer_i;
  logic [3:0] cim_rd_lane_valid_i;
  logic [3:0][12:0] cim_rd_addr_i;
  logic cim_rsp_valid_o;
  logic cim_rsp_ready_i;
  logic [3:0] cim_rsp_lane_valid_o;
  logic [3:0][23:0] cim_rsp_data_o;
  logic cim_rsp_bounds_error_o;

  logic input_wr_valid_i;
  logic input_wr_ready_o;
  npu_buffer_e input_wr_buffer_i;
  logic [3:0] input_wr_lane_valid_i;
  logic [3:0][12:0] input_wr_addr_i;
  logic [3:0][23:0] input_wr_data_i;
  logic input_wr_commit_o;
  logic input_wr_bounds_error_o;

  logic postop_wr_valid_i;
  logic postop_wr_ready_o;
  npu_buffer_e postop_wr_buffer_i;
  logic [3:0] postop_wr_lane_valid_i;
  logic [3:0][12:0] postop_wr_addr_i;
  logic [3:0][23:0] postop_wr_data_i;
  logic postop_wr_commit_o;
  logic postop_wr_bounds_error_o;

  logic spad_rd_req_valid_o;
  logic spad_rd_req_ready_i;
  npu_buffer_e spad_rd_buffer_o;
  logic [3:0] spad_rd_lane_valid_o;
  logic [3:0][12:0] spad_rd_addr_o;
  logic spad_rd_rsp_valid_i;
  logic spad_rd_rsp_ready_o;
  logic [3:0] spad_rd_rsp_lane_valid_i;
  logic [3:0][23:0] spad_rd_rsp_data_i;
  logic spad_rd_rsp_bounds_error_i;

  logic spad_wr_valid_o;
  logic spad_wr_ready_i;
  npu_buffer_e spad_wr_buffer_o;
  logic [3:0] spad_wr_lane_valid_o;
  logic [3:0][12:0] spad_wr_addr_o;
  logic [3:0][23:0] spad_wr_data_o;
  logic spad_wr_commit_i;
  logic spad_wr_bounds_error_i;
  logic error_event_valid_o;
  npu_error_event_t error_event_o;

  logic rd_req_stalled_q;
  npu_buffer_e rd_buffer_stalled_q;
  logic [3:0] rd_lanes_stalled_q;
  logic [3:0][12:0] rd_addr_stalled_q;
  logic wr_req_stalled_q;
  npu_buffer_e wr_buffer_stalled_q;
  logic [3:0] wr_lanes_stalled_q;
  logic [3:0][12:0] wr_addr_stalled_q;
  logic [3:0][23:0] wr_data_stalled_q;
  logic output_rsp_stalled_q;
  logic [3:0] output_rsp_lanes_stalled_q;
  logic [3:0][23:0] output_rsp_data_stalled_q;
  logic output_rsp_bounds_stalled_q;

  activation_spad_router dut (
    .clk_i,
    .rst_ni,
    .flush_i,
    .src_role_is_b_i,
    .spad_src_role_is_b_o,
    .read_owner_i,
    .write_owner_i,
    .active_desc_index_i,
    .controller_state_i,
    .output_rd_valid_i,
    .output_rd_ready_o,
    .output_rd_buffer_i,
    .output_rd_lane_valid_i,
    .output_rd_addr_i,
    .output_rsp_valid_o,
    .output_rsp_ready_i,
    .output_rsp_lane_valid_o,
    .output_rsp_data_o,
    .output_rsp_bounds_error_o,
    .nfu_rd_valid_i,
    .nfu_rd_ready_o,
    .nfu_rd_buffer_i,
    .nfu_rd_lane_valid_i,
    .nfu_rd_addr_i,
    .nfu_rsp_valid_o,
    .nfu_rsp_ready_i,
    .nfu_rsp_lane_valid_o,
    .nfu_rsp_data_o,
    .nfu_rsp_bounds_error_o,
    .cim_rd_valid_i,
    .cim_rd_ready_o,
    .cim_rd_buffer_i,
    .cim_rd_lane_valid_i,
    .cim_rd_addr_i,
    .cim_rsp_valid_o,
    .cim_rsp_ready_i,
    .cim_rsp_lane_valid_o,
    .cim_rsp_data_o,
    .cim_rsp_bounds_error_o,
    .input_wr_valid_i,
    .input_wr_ready_o,
    .input_wr_buffer_i,
    .input_wr_lane_valid_i,
    .input_wr_addr_i,
    .input_wr_data_i,
    .input_wr_commit_o,
    .input_wr_bounds_error_o,
    .postop_wr_valid_i,
    .postop_wr_ready_o,
    .postop_wr_buffer_i,
    .postop_wr_lane_valid_i,
    .postop_wr_addr_i,
    .postop_wr_data_i,
    .postop_wr_commit_o,
    .postop_wr_bounds_error_o,
    .spad_rd_req_valid_o,
    .spad_rd_req_ready_i,
    .spad_rd_buffer_o,
    .spad_rd_lane_valid_o,
    .spad_rd_addr_o,
    .spad_rd_rsp_valid_i,
    .spad_rd_rsp_ready_o,
    .spad_rd_rsp_lane_valid_i,
    .spad_rd_rsp_data_i,
    .spad_rd_rsp_bounds_error_i,
    .spad_wr_valid_o,
    .spad_wr_ready_i,
    .spad_wr_buffer_o,
    .spad_wr_lane_valid_o,
    .spad_wr_addr_o,
    .spad_wr_data_o,
    .spad_wr_commit_i,
    .spad_wr_bounds_error_i,
    .error_event_valid_o,
    .error_event_ready_i (1'b1),
    .error_event_o
  );

  always #5 clk_i = ~clk_i;

  task automatic fail(input string message);
    $error("activation_spad_router_tb failure: %s", message);
    $fatal(1);
  endtask

  always @(posedge clk_i) begin
    if (!rst_ni) begin
      rd_req_stalled_q    <= 1'b0;
      wr_req_stalled_q    <= 1'b0;
      output_rsp_stalled_q <= 1'b0;
    end else begin
      if ((output_rd_ready_o && (read_owner_i != RD_OUTPUT)) ||
          (nfu_rd_ready_o && (read_owner_i != RD_NFU)) ||
          (cim_rd_ready_o && (read_owner_i != RD_CIM)))
        fail("read ready leaked to a non-owner");
      if ((input_wr_ready_o && (write_owner_i != WR_INPUT)) ||
          (postop_wr_ready_o && (write_owner_i != WR_POSTOP)))
        fail("write ready leaked to a non-owner");

      if (rd_req_stalled_q &&
          ((!spad_rd_req_valid_o) ||
           (spad_rd_buffer_o !== rd_buffer_stalled_q) ||
           (spad_rd_lane_valid_o !== rd_lanes_stalled_q) ||
           (spad_rd_addr_o !== rd_addr_stalled_q)))
        fail("SPAD read request changed under backpressure");
      rd_req_stalled_q <= spad_rd_req_valid_o && !spad_rd_req_ready_i;
      if (spad_rd_req_valid_o && !spad_rd_req_ready_i) begin
        rd_buffer_stalled_q <= spad_rd_buffer_o;
        rd_lanes_stalled_q  <= spad_rd_lane_valid_o;
        rd_addr_stalled_q   <= spad_rd_addr_o;
      end

      if (wr_req_stalled_q &&
          ((!spad_wr_valid_o) ||
           (spad_wr_buffer_o !== wr_buffer_stalled_q) ||
           (spad_wr_lane_valid_o !== wr_lanes_stalled_q) ||
           (spad_wr_addr_o !== wr_addr_stalled_q) ||
           (spad_wr_data_o !== wr_data_stalled_q)))
        fail("SPAD write request changed under backpressure");
      wr_req_stalled_q <= spad_wr_valid_o && !spad_wr_ready_i;
      if (spad_wr_valid_o && !spad_wr_ready_i) begin
        wr_buffer_stalled_q <= spad_wr_buffer_o;
        wr_lanes_stalled_q  <= spad_wr_lane_valid_o;
        wr_addr_stalled_q   <= spad_wr_addr_o;
        wr_data_stalled_q   <= spad_wr_data_o;
      end

      if (output_rsp_stalled_q &&
          ((!output_rsp_valid_o) ||
           (output_rsp_lane_valid_o !== output_rsp_lanes_stalled_q) ||
           (output_rsp_data_o !== output_rsp_data_stalled_q) ||
           (output_rsp_bounds_error_o !== output_rsp_bounds_stalled_q)))
        fail("locked output response changed under backpressure");
      output_rsp_stalled_q <= output_rsp_valid_o && !output_rsp_ready_i;
      if (output_rsp_valid_o && !output_rsp_ready_i) begin
        output_rsp_lanes_stalled_q  <= output_rsp_lane_valid_o;
        output_rsp_data_stalled_q   <= output_rsp_data_o;
        output_rsp_bounds_stalled_q <= output_rsp_bounds_error_o;
      end
    end
  end

  task automatic send_output_read;
    @(negedge clk_i);
    output_rd_valid_i = 1'b1;
    while (!output_rd_ready_o) @(negedge clk_i);
    @(posedge clk_i);
    @(negedge clk_i);
    output_rd_valid_i = 1'b0;
  endtask

  task automatic send_nfu_read;
    @(negedge clk_i);
    nfu_rd_valid_i = 1'b1;
    while (!nfu_rd_ready_o) @(negedge clk_i);
    @(posedge clk_i);
    @(negedge clk_i);
    nfu_rd_valid_i = 1'b0;
  endtask

  task automatic send_cim_read;
    @(negedge clk_i);
    cim_rd_valid_i = 1'b1;
    while (!cim_rd_ready_o) @(negedge clk_i);
    @(posedge clk_i);
    @(negedge clk_i);
    cim_rd_valid_i = 1'b0;
  endtask

  task automatic accept_spad_read_request(
    input npu_buffer_e expected_buffer,
    input logic [3:0] expected_lanes,
    input logic [3:0][12:0] expected_addr,
    input int unsigned stall_cycles
  );
    while (!spad_rd_req_valid_o) @(negedge clk_i);
    repeat (stall_cycles) begin
      @(posedge clk_i);
      @(negedge clk_i);
      if (!spad_rd_req_valid_o) fail("read pending request was dropped");
    end
    if ((spad_rd_buffer_o !== expected_buffer) ||
        (spad_rd_lane_valid_o !== expected_lanes) ||
        (spad_rd_addr_o !== expected_addr))
      fail("SPAD read request payload mismatch");
    spad_rd_req_ready_i = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    spad_rd_req_ready_i = 1'b0;
  endtask

  task automatic drive_output_response(input int unsigned stall_cycles);
    @(negedge clk_i);
    spad_rd_rsp_lane_valid_i = 4'b0101;
    spad_rd_rsp_data_i[0] = 24'h000123;
    spad_rd_rsp_data_i[1] = 24'h100123;
    spad_rd_rsp_data_i[2] = 24'h800123;
    spad_rd_rsp_data_i[3] = 24'hf00123;
    spad_rd_rsp_bounds_error_i = 1'b1;
    spad_rd_rsp_valid_i = 1'b1;
    repeat (stall_cycles) begin
      @(posedge clk_i);
      @(negedge clk_i);
      if (!output_rsp_valid_o || nfu_rsp_valid_o || cim_rsp_valid_o)
        fail("read response was not routed only to locked output owner");
      if (spad_rd_rsp_ready_o)
        fail("SPAD response ready ignored output backpressure");
    end
    output_rsp_ready_i = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    output_rsp_ready_i = 1'b0;
    spad_rd_rsp_valid_i = 1'b0;
    spad_rd_rsp_bounds_error_i = 1'b0;
  endtask

  task automatic drive_cim_response;
    @(negedge clk_i);
    spad_rd_rsp_lane_valid_i = 4'b1111;
    spad_rd_rsp_data_i = {24'h4, 24'h3, 24'h2, 24'h1};
    spad_rd_rsp_bounds_error_i = 1'b0;
    spad_rd_rsp_valid_i = 1'b1;
    cim_rsp_ready_i = 1'b1;
    @(posedge clk_i);
    if (!cim_rsp_valid_o || output_rsp_valid_o || nfu_rsp_valid_o)
      fail("flush drain response did not use locked CIM owner");
    @(negedge clk_i);
    cim_rsp_ready_i = 1'b0;
    spad_rd_rsp_valid_i = 1'b0;
  endtask

  task automatic send_input_write;
    @(negedge clk_i);
    input_wr_valid_i = 1'b1;
    while (!input_wr_ready_o) @(negedge clk_i);
    @(posedge clk_i);
    @(negedge clk_i);
    input_wr_valid_i = 1'b0;
  endtask

  task automatic send_postop_write;
    @(negedge clk_i);
    postop_wr_valid_i = 1'b1;
    while (!postop_wr_ready_o) @(negedge clk_i);
    @(posedge clk_i);
    @(negedge clk_i);
    postop_wr_valid_i = 1'b0;
  endtask

  task automatic accept_spad_write_request(
    input npu_buffer_e expected_buffer,
    input logic [3:0] expected_lanes,
    input logic [3:0][12:0] expected_addr,
    input logic [3:0][23:0] expected_data,
    input int unsigned stall_cycles
  );
    while (!spad_wr_valid_o) @(negedge clk_i);
    repeat (stall_cycles) begin
      @(posedge clk_i);
      @(negedge clk_i);
      if (!spad_wr_valid_o) fail("write pending request was dropped");
    end
    if ((spad_wr_buffer_o !== expected_buffer) ||
        (spad_wr_lane_valid_o !== expected_lanes) ||
        (spad_wr_addr_o !== expected_addr) ||
        (spad_wr_data_o !== expected_data))
      fail("SPAD atomic write payload mismatch");
    spad_wr_ready_i = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    spad_wr_ready_i = 1'b0;
  endtask

  task automatic expect_error(input logic [7:0] expected_detail);
    while (!error_event_valid_o) @(negedge clk_i);
    if ((error_event_o.code !== NPU_ERR_INTERNAL) ||
        (error_event_o.desc_index !== active_desc_index_i) ||
        (error_event_o.controller_state !== controller_state_i) ||
        (error_event_o.detail !== expected_detail))
      fail($sformatf("error event detail got 0x%02x expected 0x%02x",
                     error_event_o.detail, expected_detail));
  endtask

  initial begin
    clk_i = 1'b0;
    rst_ni = 1'b0;
    flush_i = 1'b0;
    src_role_is_b_i = 1'b0;
    read_owner_i = RD_NONE;
    write_owner_i = WR_NONE;
    active_desc_index_i = 7'd23;
    controller_state_i = CTRL_RUN;

    output_rd_valid_i = 1'b0;
    output_rd_buffer_i = BUF_ACT_SRC;
    output_rd_lane_valid_i = 4'b0011;
    output_rd_addr_i = {13'd4, 13'd3, 13'd2, 13'd1};
    output_rsp_ready_i = 1'b0;
    nfu_rd_valid_i = 1'b0;
    nfu_rd_buffer_i = BUF_ACT_DST;
    nfu_rd_lane_valid_i = 4'b1100;
    nfu_rd_addr_i = {13'd14, 13'd13, 13'd12, 13'd11};
    nfu_rsp_ready_i = 1'b0;
    cim_rd_valid_i = 1'b0;
    cim_rd_buffer_i = BUF_F1_P0;
    cim_rd_lane_valid_i = 4'b1111;
    cim_rd_addr_i = {13'd24, 13'd23, 13'd22, 13'd21};
    cim_rsp_ready_i = 1'b0;

    input_wr_valid_i = 1'b0;
    input_wr_buffer_i = BUF_ACT_SRC;
    input_wr_lane_valid_i = 4'b1111;
    input_wr_addr_i = {13'd34, 13'd33, 13'd32, 13'd31};
    input_wr_data_i = {24'h444444, 24'h333333, 24'h222222, 24'h111111};
    postop_wr_valid_i = 1'b0;
    postop_wr_buffer_i = BUF_ACT_DST;
    postop_wr_lane_valid_i = 4'b0101;
    postop_wr_addr_i = {13'd44, 13'd43, 13'd42, 13'd41};
    postop_wr_data_i = {24'haaaaaa, 24'hbbbbbb, 24'hcccccc, 24'hdddddd};

    spad_rd_req_ready_i = 1'b0;
    spad_rd_rsp_valid_i = 1'b0;
    spad_rd_rsp_lane_valid_i = 4'b0;
    spad_rd_rsp_data_i = '0;
    spad_rd_rsp_bounds_error_i = 1'b0;
    spad_wr_ready_i = 1'b0;
    spad_wr_commit_i = 1'b0;
    spad_wr_bounds_error_i = 1'b0;

    repeat (5) @(posedge clk_i);
    @(negedge clk_i);
    rst_ni = 1'b1;

    // Role is a pure pass-through; the router never resolves logical buffers.
    src_role_is_b_i = 1'b1;
    #1;
    if (!spad_src_role_is_b_o) fail("role pass-through failed");
    src_role_is_b_i = 1'b0;

    // Capture an output request, change live owner while SPAD is stalled, and
    // prove both pending request and response retain the captured owner.
    read_owner_i = RD_OUTPUT;
    send_output_read();
    read_owner_i = RD_NFU;
    accept_spad_read_request(BUF_ACT_SRC, 4'b0011,
                             {13'd4, 13'd3, 13'd2, 13'd1}, 3);
    drive_output_response(3);

    // flush blocks new requests but drains a request already accepted.
    read_owner_i = RD_CIM;
    send_cim_read();
    flush_i = 1'b1;
    read_owner_i = RD_NFU;
    output_rd_valid_i = 1'b1; // Non-owner is ignored during flush, not faulted.
    repeat (2) begin
      @(posedge clk_i);
      @(negedge clk_i);
      if (output_rd_ready_o || nfu_rd_ready_o || cim_rd_ready_o)
        fail("flush exposed a source ready");
      if (error_event_valid_o)
        fail("flush incorrectly reported a blocked request as an error");
    end
    accept_spad_read_request(BUF_F1_P0, 4'b1111,
                             {13'd24, 13'd23, 13'd22, 13'd21}, 1);
    drive_cim_response();
    output_rd_valid_i = 1'b0;
    flush_i = 1'b0;

    // A four-lane input write remains atomic through the holding register;
    // changing live write owner cannot steal the registered outcome.
    write_owner_i = WR_INPUT;
    send_input_write();
    write_owner_i = WR_POSTOP;
    accept_spad_write_request(BUF_ACT_SRC, 4'b1111,
                              {13'd34, 13'd33, 13'd32, 13'd31},
                              {24'h444444, 24'h333333,
                               24'h222222, 24'h111111}, 3);
    spad_wr_commit_i = 1'b1;
    @(posedge clk_i);
    if (!input_wr_commit_o || postop_wr_commit_o ||
        input_wr_bounds_error_o || postop_wr_bounds_error_o)
      fail("write commit did not use locked input owner");
    @(negedge clk_i);
    spad_wr_commit_i = 1'b0;

    // POSTOP bounds response routes only to POSTOP.
    write_owner_i = WR_POSTOP;
    send_postop_write();
    accept_spad_write_request(BUF_ACT_DST, 4'b0101,
                              {13'd44, 13'd43, 13'd42, 13'd41},
                              {24'haaaaaa, 24'hbbbbbb,
                               24'hcccccc, 24'hdddddd}, 1);
    spad_wr_bounds_error_i = 1'b1;
    @(posedge clk_i);
    if (!postop_wr_bounds_error_o || input_wr_bounds_error_o ||
        input_wr_commit_o || postop_wr_commit_o)
      fail("write bounds response did not use locked POSTOP owner");
    @(negedge clk_i);
    spad_wr_bounds_error_i = 1'b0;

    // Simultaneous read and write conflicts are aggregated.  No requester is
    // granted and no request is silently selected by priority.
    read_owner_i = RD_NFU;
    write_owner_i = WR_INPUT;
    nfu_rd_valid_i = 1'b1;
    cim_rd_valid_i = 1'b1;
    input_wr_valid_i = 1'b1;
    postop_wr_valid_i = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    if (nfu_rd_ready_o || cim_rd_ready_o || input_wr_ready_o ||
        postop_wr_ready_o || spad_rd_req_valid_o || spad_wr_valid_o)
      fail("conflicting requests were partially accepted");
    expect_error(8'h0f);
    nfu_rd_valid_i = 1'b0;
    cim_rd_valid_i = 1'b0;
    input_wr_valid_i = 1'b0;
    postop_wr_valid_i = 1'b0;
    @(posedge clk_i);
    @(negedge clk_i);

    // A lone non-owner read request is rejected without forwarding.
    read_owner_i = RD_NFU;
    output_rd_valid_i = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    if (output_rd_ready_o || spad_rd_req_valid_o)
      fail("non-owner read was forwarded");
    expect_error(8'h02);
    output_rd_valid_i = 1'b0;
    @(posedge clk_i);
    @(negedge clk_i);

    // Simultaneous stray read and write responses become one lossless event
    // with both category bits set; no owner observes a response.
    read_owner_i = RD_NONE;
    write_owner_i = WR_NONE;
    spad_rd_rsp_valid_i = 1'b1;
    spad_wr_commit_i = 1'b1;
    @(posedge clk_i);
    if (!spad_rd_rsp_ready_o) fail("stray read response was not drained");
    @(negedge clk_i);
    if (output_rsp_valid_o || nfu_rsp_valid_o || cim_rsp_valid_o ||
        input_wr_commit_o || postop_wr_commit_o)
      fail("stray response leaked to an owner");
    expect_error(8'h30);
    spad_rd_rsp_valid_i = 1'b0;
    spad_wr_commit_i = 1'b0;
    @(posedge clk_i);
    @(negedge clk_i);

    // Inconsistent commit+bounds on a valid write is reported, routed to no
    // owner, and retires the outstanding slot so drain cannot deadlock.
    write_owner_i = WR_INPUT;
    send_input_write();
    accept_spad_write_request(BUF_ACT_SRC, 4'b1111,
                              {13'd34, 13'd33, 13'd32, 13'd31},
                              {24'h444444, 24'h333333,
                               24'h222222, 24'h111111}, 0);
    spad_wr_commit_i = 1'b1;
    spad_wr_bounds_error_i = 1'b1;
    @(posedge clk_i);
    if (input_wr_commit_o || input_wr_bounds_error_o)
      fail("conflicting write outcome leaked to owner");
    @(negedge clk_i);
    expect_error(8'h40);
    spad_wr_commit_i = 1'b0;
    spad_wr_bounds_error_i = 1'b0;

    $display("activation_spad_router_tb PASS");
    $finish;
  end

endmodule
