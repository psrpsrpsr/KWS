`timescale 1ns/1ps

module nfu_core_tb;

  import kws_npu_pkg::*;

  logic clk;
  logic rst_n;
  logic flush;
  integer failures;
  integer lane;
  integer w;
  integer h;
  integer group;
  integer read_handshakes;
  integer reads_at_start;
  integer result_handshakes;
  integer last_handshakes;
  integer weight_handshakes;
  logic   accepted_last_result;
  logic   busy;

  logic             op_valid;
  logic             op_ready;
  op_cmd_t          op_cmd;
  logic             result_valid;
  logic             result_ready;
  eng_result_t      result;
  logic             rsp_valid;
  logic             rsp_ready;
  engine_rsp_t      rsp;
  logic             err_valid;
  logic             err_ready;
  npu_error_event_t err;

  logic             spad_role;
  logic             spad_rd_req_valid;
  logic             spad_rd_req_ready;
  logic             spad_mem_rd_req_valid;
  logic             spad_mem_rd_req_ready;
  logic             spad_req_allow;
  npu_buffer_e      spad_rd_buffer;
  logic [3:0]       spad_rd_lane_valid;
  logic [3:0][12:0] spad_rd_addr;
  logic             spad_rd_rsp_valid;
  logic             spad_rd_rsp_ready;
  logic [3:0]       spad_rd_rsp_lane_valid;
  logic [3:0][23:0] spad_rd_rsp_data;
  logic             spad_rd_rsp_bounds_error;

  logic             spad_wr_valid;
  logic             spad_wr_ready;
  npu_buffer_e      spad_wr_buffer;
  logic [3:0]       spad_wr_lane_valid;
  logic [3:0][12:0] spad_wr_addr;
  logic [3:0][23:0] spad_wr_data;
  logic             spad_wr_commit;
  logic             spad_wr_bounds_error;
  logic             spad_bounds_error;

  logic             weight_req_valid;
  logic             weight_req_ready;
  logic [8:0]       weight_req_row;
  logic             weight_rsp_valid;
  logic             weight_rsp_ready;
  logic [127:0]     weight_rsp_data;
  logic [127:0]     weight_mem [0:511];
  logic             weight_req_allow;
  logic             weight_rsp_pending_q;
  logic [127:0]     weight_rsp_data_q;
  integer           weight_rsp_delay_q;
  integer           weight_rsp_delay_cfg;

  integer signed pw_act [0:9];
  integer signed pw_weight [0:29];
  integer signed fc_act [0:2];
  integer signed fc_weight [0:14];

  nfu_core u_dut (
    .clk_i                        (clk),
    .rst_ni                       (rst_n),
    .flush_i                      (flush),
    .busy_o                       (busy),
    .op_cmd_valid_i               (op_valid),
    .op_cmd_ready_o               (op_ready),
    .op_cmd_i                     (op_cmd),
    .eng_result_valid_o           (result_valid),
    .eng_result_ready_i           (result_ready),
    .eng_result_o                 (result),
    .engine_rsp_valid_o           (rsp_valid),
    .engine_rsp_ready_i           (rsp_ready),
    .engine_rsp_o                 (rsp),
    .err_valid_o                  (err_valid),
    .err_ready_i                  (err_ready),
    .err_o                        (err),
    .spad_src_role_is_b_o         (spad_role),
    .spad_rd_req_valid_o          (spad_rd_req_valid),
    .spad_rd_req_ready_i          (spad_rd_req_ready),
    .spad_rd_buffer_o             (spad_rd_buffer),
    .spad_rd_lane_valid_o         (spad_rd_lane_valid),
    .spad_rd_addr_o               (spad_rd_addr),
    .spad_rd_rsp_valid_i          (spad_rd_rsp_valid),
    .spad_rd_rsp_ready_o          (spad_rd_rsp_ready),
    .spad_rd_rsp_lane_valid_i     (spad_rd_rsp_lane_valid),
    .spad_rd_rsp_data_i           (spad_rd_rsp_data),
    .spad_rd_rsp_bounds_error_i   (spad_rd_rsp_bounds_error),
    .weight_req_valid_o           (weight_req_valid),
    .weight_req_ready_i           (weight_req_ready),
    .weight_req_row_o             (weight_req_row),
    .weight_rsp_valid_i           (weight_rsp_valid),
    .weight_rsp_ready_o           (weight_rsp_ready),
    .weight_rsp_data_i            (weight_rsp_data)
  );

  activation_spad u_spad (
    .clk_i                    (clk),
    .rst_ni                   (rst_n),
    .src_role_is_b_i          (spad_role),
    .rd_req_valid_i           (spad_mem_rd_req_valid),
    .rd_req_ready_o           (spad_mem_rd_req_ready),
    .rd_buffer_i              (spad_rd_buffer),
    .rd_lane_valid_i          (spad_rd_lane_valid),
    .rd_addr_i                (spad_rd_addr),
    .rd_rsp_valid_o           (spad_rd_rsp_valid),
    .rd_rsp_ready_i           (spad_rd_rsp_ready),
    .rd_rsp_lane_valid_o      (spad_rd_rsp_lane_valid),
    .rd_rsp_data_o            (spad_rd_rsp_data),
    .rd_rsp_bounds_error_o    (spad_rd_rsp_bounds_error),
    .wr_valid_i               (spad_wr_valid),
    .wr_ready_o               (spad_wr_ready),
    .wr_buffer_i              (spad_wr_buffer),
    .wr_lane_valid_i          (spad_wr_lane_valid),
    .wr_addr_i                (spad_wr_addr),
    .wr_data_i                (spad_wr_data),
    .wr_commit_o              (spad_wr_commit),
    .wr_bounds_error_o        (spad_wr_bounds_error),
    .bounds_error_o           (spad_bounds_error)
  );

  assign spad_mem_rd_req_valid = spad_rd_req_valid && spad_req_allow;
  assign spad_rd_req_ready     = spad_mem_rd_req_ready && spad_req_allow;

  assign weight_req_ready = rst_n && weight_req_allow &&
                            !weight_rsp_pending_q;
  assign weight_rsp_valid = weight_rsp_pending_q &&
                            (weight_rsp_delay_q == 0);
  assign weight_rsp_data  = weight_rsp_data_q;

  always #5 clk = ~clk;

  // A compact synchronous 4-bank/common-row weight model.  The request row
  // selects 16 consecutive linear bytes; response valid can be delayed and is
  // held until the NFU accepts it.
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      weight_rsp_pending_q <= 1'b0;
      weight_rsp_data_q    <= '0;
      weight_rsp_delay_q   <= 0;
    end else begin
      if (weight_rsp_pending_q && (weight_rsp_delay_q > 0)) begin
        weight_rsp_delay_q <= weight_rsp_delay_q - 1;
      end
      if (weight_rsp_valid && weight_rsp_ready) begin
        weight_rsp_pending_q <= 1'b0;
      end
      if (weight_req_valid && weight_req_ready) begin
        weight_rsp_pending_q <= 1'b1;
        weight_rsp_data_q    <= weight_mem[weight_req_row];
        weight_rsp_delay_q   <= weight_rsp_delay_cfg;
      end
    end
  end

  always @(posedge clk) begin
    if (rst_n) begin
      if (spad_rd_req_valid && spad_rd_req_ready) begin
        read_handshakes = read_handshakes + 1;
      end
      if (weight_req_valid && weight_req_ready) begin
        weight_handshakes = weight_handshakes + 1;
        if (weight_req_row !== u_dut.dot_weight_byte_addr_wide[12:4]) begin
          $error("weight row did not match linear byte mapping");
          failures = failures + 1;
        end
      end
      if (op_valid && op_ready) begin
        result_handshakes    = 0;
        last_handshakes      = 0;
        accepted_last_result = 1'b0;
      end
      if (result_valid && result_ready) begin
        result_handshakes = result_handshakes + 1;
        if (result.last_elem) begin
          last_handshakes       = last_handshakes + 1;
          accepted_last_result  = 1'b1;
        end
      end
      if (rsp_valid && !accepted_last_result) begin
        $error("engine response preceded acceptance of last eng_result");
        failures = failures + 1;
      end
      if ((result_valid || rsp_valid || err_valid) && !busy) begin
        $error("busy_o dropped while an architectural item was pending");
        failures = failures + 1;
      end
      if (busy && op_ready) begin
        $error("busy_o and op_cmd_ready_o overlapped");
        failures = failures + 1;
      end
    end
  end

  task automatic check(input logic condition, input string message);
    begin
      if (condition !== 1'b1) begin
        $error("CHECK FAILED: %s", message);
        failures = failures + 1;
      end
    end
  endtask

  function automatic op_cmd_t make_cmd(
    input npu_opcode_e opcode,
    input npu_buffer_e src_sel,
    input npu_buffer_e dst_sel,
    input npu_buffer_e aux_sel,
    input int unsigned src_base,
    input int unsigned dst_base,
    input int unsigned cin,
    input int unsigned cout,
    input int unsigned hin,
    input int unsigned hout,
    input int unsigned width,
    input logic shortcut
  );
    op_cmd_t value;
    integer unsigned count;
    begin
      value = '0;
      value.job_id            = 16'h4b57;
      value.op_tag            = 7'd12;
      value.desc_index        = 7'd12;
      value.src_role_is_b     = 1'b0;
      value.desc.opcode       = opcode;
      value.desc.engine       = ENG_NFU;
      value.desc.src_sel      = src_sel;
      value.desc.dst_sel      = dst_sel;
      value.desc.aux_sel      = aux_sel;
      value.desc.src_base     = src_base[12:0];
      value.desc.dst_base     = dst_base[12:0];
      value.desc.param_base   = 11'd20;
      value.desc.cin          = cin[5:0];
      value.desc.cout         = cout[5:0];
      value.desc.hin          = hin[5:0];
      value.desc.hout         = hout[5:0];
      value.desc.width        = width[6:0];
      value.desc.kernel_h     = 3'd1;
      value.desc.kernel_w     = 3'd1;
      value.desc.pad_mode     = PAD_VALID;
      value.desc.has_shortcut = shortcut;
      case (opcode)
        OP_AVGPOOL_H: count = width * cout;
        OP_GAP_W:     count = cout;
        default:      count = width * hout * cout;
      endcase
      value.expected_output_count = count[16:0];
      return value;
    end
  endfunction

  task automatic write_spad_group(
    input npu_buffer_e buffer,
    input logic [3:0] lane_mask,
    input logic [12:0] address,
    input logic [3:0][23:0] data
  );
    begin
      @(negedge clk);
      spad_wr_buffer     = buffer;
      spad_wr_lane_valid = lane_mask;
      for (lane = 0; lane < 4; lane = lane + 1) begin
        spad_wr_addr[lane] = address;
      end
      spad_wr_data  = data;
      spad_wr_valid = 1'b1;
      do begin
        @(posedge clk);
      end while (!spad_wr_ready);
      #1;
      check(spad_wr_commit, "SPAD preload did not commit");
      check(!spad_wr_bounds_error && !spad_bounds_error,
            "SPAD preload bounds error");
      spad_wr_valid = 1'b0;
    end
  endtask

  task automatic set_weight_byte(
    input integer byte_address,
    input integer signed value
  );
    integer row_index;
    integer byte_index;
    begin
      row_index  = byte_address >> 4;
      byte_index = byte_address & 15;
      weight_mem[row_index][byte_index*8 +: 8] = value[7:0];
    end
  endtask

  task automatic send_command(input op_cmd_t value);
    begin
      @(negedge clk);
      op_cmd   = value;
      op_valid = 1'b1;
      do begin
        @(posedge clk);
      end while (!op_ready);
      #1;
      op_valid = 1'b0;
      reads_at_start = read_handshakes;
      check(busy && !op_ready, "busy_o did not assert after command accept");
    end
  endtask

  task automatic wait_result;
    integer timeout;
    begin
      timeout = 0;
      while (!result_valid && (timeout < 200)) begin
        @(negedge clk);
        timeout = timeout + 1;
      end
      if (!result_valid) begin
        $display("NFU timeout debug: state=%0d err_valid=%0b code=%0h detail=%0h agu_err=%0b agu_detail=%0h produced=%0d",
                 u_dut.state_q, err_valid, err.code, err.detail,
                 u_dut.agu_err_valid, u_dut.agu_err.detail,
                 u_dut.produced_count_q);
      end
      check(result_valid, "eng_result timeout");
      check(!err_valid, "eng_result and error asserted together");
    end
  endtask

  task automatic accept_result;
    begin
      @(negedge clk);
      result_ready = 1'b1;
      @(posedge clk);
      #1;
      result_ready = 1'b0;
    end
  endtask

  task automatic expect_response(input int unsigned expected_count);
    engine_rsp_t snapshot;
    integer timeout;
    begin
      timeout = 0;
      while (!rsp_valid && (timeout < 50)) begin
        @(negedge clk);
        timeout = timeout + 1;
      end
      check(rsp_valid, "engine response timeout");
      snapshot = rsp;
      check((rsp.status == NPU_ERR_NONE) &&
            (rsp.produced_count == expected_count), "engine response mismatch");
      check(last_handshakes == 1, "last_elem was not unique");
      repeat (2) begin
        @(posedge clk);
        #1;
        check(rsp_valid && (rsp === snapshot),
              "engine response changed under backpressure");
      end
      @(negedge clk);
      rsp_ready = 1'b1;
      @(posedge clk);
      #1;
      rsp_ready = 1'b0;
      check(!busy && op_ready, "busy_o did not clear after response accept");
    end
  endtask

  task automatic expect_error(input npu_error_e code, input logic [7:0] detail);
    npu_error_event_t snapshot;
    integer timeout;
    begin
      timeout = 0;
      while (!err_valid && (timeout < 100)) begin
        @(negedge clk);
        timeout = timeout + 1;
      end
      check(err_valid, "runtime error timeout");
      snapshot = err;
      check((err.code == code) && (err.detail == detail), "runtime error mismatch");
      check(!rsp_valid, "failed opcode produced engine response");
      repeat (2) begin
        @(posedge clk);
        #1;
        check(err_valid && (err === snapshot), "runtime error changed under stall");
      end
      @(negedge clk);
      err_ready = 1'b1;
      @(posedge clk);
      #1;
      err_ready = 1'b0;
      while (!op_ready) @(negedge clk);
      check(!busy, "busy_o did not clear after error drain");
    end
  endtask

  initial begin
    op_cmd_t command;
    logic [3:0][23:0] data;
    eng_result_t result_snapshot;
    integer address;
    integer expected;
    integer k;
    integer oc;
    integer weight_start;
    integer read_start;
    integer row_init;
    logic [8:0] stalled_weight_row;
    npu_buffer_e stalled_spad_buffer;
    logic [3:0] stalled_spad_lane_valid;
    logic [3:0][12:0] stalled_spad_addr;

    clk                  = 1'b0;
    rst_n                = 1'b0;
    flush                = 1'b0;
    failures             = 0;
    read_handshakes      = 0;
    reads_at_start       = 0;
    result_handshakes    = 0;
    last_handshakes      = 0;
    weight_handshakes    = 0;
    accepted_last_result = 1'b0;
    op_valid             = 1'b0;
    op_cmd               = '0;
    result_ready         = 1'b0;
    rsp_ready            = 1'b0;
    err_ready            = 1'b0;
    spad_wr_valid        = 1'b0;
    spad_wr_buffer       = BUF_ACT_SRC;
    spad_wr_lane_valid   = '0;
    spad_wr_addr         = '0;
    spad_wr_data         = '0;
    spad_req_allow       = 1'b1;
    weight_req_allow     = 1'b1;
    weight_rsp_delay_cfg = 0;
    for (row_init = 0; row_init < 512; row_init = row_init + 1) begin
      weight_mem[row_init] = '0;
    end

    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    repeat (2) @(posedge clk);

    // COPY C=6: exact data, tail lanes, metadata, result backpressure and
    // response-after-last ordering.
    data = '0;
    data[0] = 24'sd1; data[1] = -24'sd2;
    data[2] = 24'sd3; data[3] = -24'sd4;
    write_spad_group(BUF_ACT_SRC, 4'hf, 13'd0, data);
    data = '0;
    data[0] = 24'sd5; data[1] = -24'sd6;
    write_spad_group(BUF_ACT_SRC, 4'b0011, 13'd1, data);

    command = make_cmd(OP_COPY, BUF_ACT_SRC, BUF_ACT_DST, BUF_ACT_SRC,
                       0, 100, 6, 6, 1, 1, 1, 1'b0);
    send_command(command);
    wait_result();
    result_snapshot = result;
    repeat (3) begin
      @(posedge clk);
      #1;
      check(result_valid && (result === result_snapshot),
            "COPY result changed under backpressure");
      check(!rsp_valid, "COPY responded before result acceptance");
    end
    check((result.lane_valid == 4'hf) && !result.last_elem &&
          ($signed(result.lane_data[0]) == 40'sd1) &&
          ($signed(result.lane_data[1]) == -40'sd2) &&
          (result.dst_addr[0] == 100) && (result.param_index[0] == 20),
          "COPY packet zero mismatch");
    accept_result();
    wait_result();
    check((result.lane_valid == 4'b0011) && result.last_elem &&
          ($signed(result.lane_data[0]) == 40'sd5) &&
          ($signed(result.lane_data[1]) == -40'sd6) &&
          (result.dst_addr[0] == 101) && (result.param_index[1] == 25),
          "COPY tail packet mismatch");
    repeat (2) begin
      @(posedge clk);
      #1;
      check(!rsp_valid, "response asserted while last result was blocked");
    end
    accept_result();
    expect_response(6);

    // SSN parameter addressing follows the architectural output H coordinate,
    // not packet count or W.  Hout=7 is deliberately not divisible by five:
    // floor(h*5/7) produces groups 0,0,1,2,2,3,4 and covers every h exactly
    // once. C=6 also exercises the two-lane tail. param_base=2018 makes the
    // highest valid index exactly 2047, the final Parameter SRAM record.
    for (h = 0; h < 7; h = h + 1) begin
      for (group = 0; group < 2; group = group + 1) begin
        data = '0;
        for (lane = 0; lane < 4; lane = lane + 1) begin
          if ((group * 4 + lane) < 6) begin
            data[lane] = (100 * h) + (group * 4) + lane + 1;
          end
        end
        write_spad_group(BUF_ACT_SRC, group ? 4'b0011 : 4'hf,
                         1000 + h*2 + group, data);
      end
    end
    command = make_cmd(OP_COPY, BUF_ACT_SRC, BUF_ACT_DST, BUF_ACT_SRC,
                       1000, 1100, 6, 6, 7, 7, 1, 1'b0);
    command.desc.fuse_ssn  = 1'b1;
    command.desc.param_base = 11'd2018;
    send_command(command);
    for (h = 0; h < 7; h = h + 1) begin
      for (group = 0; group < 2; group = group + 1) begin
        wait_result();
        expected = (h * 5) / 7;
        check(result.lane_valid == (group ? 4'b0011 : 4'hf),
              "SSN tail lane mask mismatch");
        check(result.dst_addr[0] == (1100 + h*2 + group),
              "SSN WHC/H-coordinate order mismatch");
        check(result.last_elem == ((h == 6) && (group == 1)),
              "SSN last_elem mismatch");
        for (lane = 0; lane < 4; lane = lane + 1) begin
          oc = group * 4 + lane;
          if (oc < 6) begin
            check(result.param_index[lane] ==
                  (2018 + oc*5 + expected),
                  "SSN five-subband parameter index mismatch");
            check($signed(result.lane_data[lane]) ==
                  ((100 * h) + oc + 1),
                  "SSN COPY payload mismatch");
          end else begin
            check(result.param_index[lane] == 0,
                  "SSN invalid tail lane referenced a parameter");
          end
        end
        accept_result();
      end
    end
    expect_response(42);

    // FC has no explicit output-H loop in the NFU schedule.  It must reject
    // SSN rather than silently treating every channel as frequency group 0.
    command = make_cmd(OP_FC, BUF_F1_P0, BUF_F1_P1, BUF_ACT_SRC,
                       0, 0, 3, 5, 1, 1, 1, 1'b0);
    command.desc.fuse_ssn = 1'b1;
    send_command(command);
    check((read_handshakes - reads_at_start) == 0,
          "unsupported FC+SSN issued an SPAD read");
    expect_error(NPU_ERR_NFU, 8'h21);

    // Cancel a completed ALU result while architectural result ready is low.
    // The following operation uses different tags so any stale private/core
    // response is unambiguous.
    command = make_cmd(OP_COPY, BUF_ACT_SRC, BUF_ACT_DST, BUF_ACT_SRC,
                       0, 120, 4, 4, 1, 1, 1, 1'b0);
    command.job_id     = 16'hca11;
    command.op_tag     = 7'd30;
    command.desc_index = 7'd30;
    send_command(command);
    wait_result();
    check((result.job_id == 16'hca11) && (result.op_tag == 7'd30),
          "pre-flush result tag mismatch");
    result_snapshot = result;
    repeat (2) begin
      @(posedge clk);
      #1;
      check(result_valid && (result === result_snapshot),
            "pre-flush result was not held under backpressure");
    end
    @(negedge clk);
    flush = 1'b1;
    #1;
    check(!result_valid && !rsp_valid && !err_valid && !op_ready && !busy,
          "core exposed ready/valid/busy while flush was asserted");
    @(posedge clk);
    #1;
    check((u_dut.state_q == 0) &&
          !u_dut.u_agu.running_q && !u_dut.u_alu.result_valid_q &&
          !u_dut.u_alu.err_valid_q && !u_dut.u_alu.group_active_q &&
          (u_dut.u_alu.acc_q == '0),
          "flush did not clear core/AGU/ALU state");
    @(negedge clk);
    flush = 1'b0;
    #1;
    check(op_ready && !busy && !result_valid && !rsp_valid && !err_valid,
          "core did not return cleanly after flush");
    repeat (2) begin
      @(posedge clk);
      #1;
      check(!result_valid && !rsp_valid && !err_valid,
            "cancelled operation emitted a stale response");
    end

    command = make_cmd(OP_COPY, BUF_ACT_SRC, BUF_ACT_DST, BUF_ACT_SRC,
                       0, 124, 4, 4, 1, 1, 1, 1'b0);
    command.job_id     = 16'hbeef;
    command.op_tag     = 7'd31;
    command.desc_index = 7'd31;
    send_command(command);
    wait_result();
    check((result.job_id == 16'hbeef) && (result.op_tag == 7'd31) &&
          (result.desc_index == 7'd31) && (result.dst_addr[0] == 124) &&
          ($signed(result.lane_data[0]) == 40'sd1),
          "post-flush operation saw stale context or data");
    accept_result();
    expect_response(4);

    // RESADD without shortcut: f2 ACT_DST + broadcast f1 P0.
    for (h = 0; h < 2; h = h + 1) begin
      data = '0;
      for (lane = 0; lane < 4; lane = lane + 1) begin
        data[lane] = (10 * h) + lane + 1;
      end
      write_spad_group(BUF_ACT_DST, 4'hf, 10 + h, data);
    end
    data = '0;
    data[0] = 24'sd100; data[1] = 24'sd200;
    data[2] = -24'sd50; data[3] = 24'sd7;
    write_spad_group(BUF_F1_P0, 4'hf, 13'd10, data);

    // dst aliases f2 at the same logical buffer/base. nfu_core must capture
    // every source before publishing a result that post-op may write in place.
    command = make_cmd(OP_RESADD, BUF_ACT_DST, BUF_ACT_DST, BUF_F1_P0,
                       10, 10, 4, 4, 2, 2, 1, 1'b0);
    send_command(command);
    for (h = 0; h < 2; h = h + 1) begin
      wait_result();
      check((read_handshakes - reads_at_start) == ((h + 1) * 2),
            "RESADD emitted before src+aux read capture");
      check(($signed(result.lane_data[0]) == (101 + 10*h)) &&
            ($signed(result.lane_data[1]) == (202 + 10*h)) &&
            ($signed(result.lane_data[2]) == (-47 + 10*h)) &&
            ($signed(result.lane_data[3]) == (11 + 10*h)),
            "RESADD no-shortcut arithmetic mismatch");
      check(result.dst_addr[0] == (10 + h),
            "RESADD in-place destination mismatch");
      accept_result();
    end
    expect_response(8);

    // Optional shortcut is captured from logical ACT_SRC before any result.
    for (h = 0; h < 2; h = h + 1) begin
      data = '0;
      for (lane = 0; lane < 4; lane = lane + 1) begin
        data[lane] = (1000 * (h + 1)) + lane;
      end
      write_spad_group(BUF_ACT_SRC, 4'hf, 10 + h, data);
    end
    command.desc.has_shortcut = 1'b1;
    send_command(command);
    for (h = 0; h < 2; h = h + 1) begin
      wait_result();
      check((read_handshakes - reads_at_start) == ((h + 1) * 3),
            "shortcut RESADD did not capture all three reads");
      check($signed(result.lane_data[0]) ==
            ((101 + 10*h) + (1000 * (h + 1))),
            "shortcut RESADD arithmetic mismatch");
      accept_result();
    end
    expect_response(8);

    // AVGPOOL_H: W=2, H=3, C=5. Primitive returns sums; post-op supplies
    // reciprocal. Addresses are WHC and the second channel group is a tail.
    for (w = 0; w < 2; w = w + 1) begin
      for (h = 0; h < 3; h = h + 1) begin
        for (group = 0; group < 2; group = group + 1) begin
          data = '0;
          for (lane = 0; lane < 4; lane = lane + 1) begin
            if ((group * 4 + lane) < 5) begin
              data[lane] = (100 * w) + (10 * h) + (group * 4 + lane) + 1;
            end
          end
          address = 100 + ((w * 3 + h) * 2) + group;
          write_spad_group(BUF_ACT_SRC, group ? 4'b0001 : 4'hf,
                           address[12:0], data);
        end
      end
    end
    command = make_cmd(OP_AVGPOOL_H, BUF_ACT_SRC, BUF_ACT_DST, BUF_ACT_SRC,
                       100, 300, 5, 5, 3, 1, 2, 1'b0);
    send_command(command);
    for (w = 0; w < 2; w = w + 1) begin
      for (group = 0; group < 2; group = group + 1) begin
        wait_result();
        expected = (300 * w) + (3 * (group * 4 + 1)) + 30;
        check($signed(result.lane_data[0]) == expected,
              "AVGPOOL_H reduction mismatch");
        check(result.lane_valid == (group ? 4'b0001 : 4'hf),
              "AVGPOOL_H tail mask mismatch");
        check(result.dst_addr[0] == (300 + w*2 + group),
              "AVGPOOL_H destination order mismatch");
        for (lane = 0; lane < 4; lane = lane + 1) begin
          if (result.lane_valid[lane]) begin
            check(result.param_index[lane] == 20,
                  "AVGPOOL_H parameter record was not broadcast");
          end
        end
        check(result.last_elem == ((w == 1) && (group == 1)),
              "AVGPOOL_H last mismatch");
        accept_result();
      end
    end
    expect_response(10);

    // GAP_W: W=3, C=5, again emits sums for shared-post-op scaling.
    for (w = 0; w < 3; w = w + 1) begin
      for (group = 0; group < 2; group = group + 1) begin
        data = '0;
        for (lane = 0; lane < 4; lane = lane + 1) begin
          if ((group * 4 + lane) < 5) begin
            data[lane] = (10 * w) + (group * 4 + lane) + 1;
          end
        end
        write_spad_group(BUF_ACT_SRC, group ? 4'b0001 : 4'hf,
                         (200 + w*2 + group), data);
      end
    end
    command = make_cmd(OP_GAP_W, BUF_ACT_SRC, BUF_ACT_DST, BUF_ACT_SRC,
                       200, 400, 5, 5, 1, 1, 3, 1'b0);
    send_command(command);
    for (group = 0; group < 2; group = group + 1) begin
      wait_result();
      expected = 30 + (3 * (group * 4 + 1));
      check(($signed(result.lane_data[0]) == expected) &&
            (result.dst_addr[0] == (400 + group)), "GAP_W result mismatch");
      for (lane = 0; lane < 4; lane = lane + 1) begin
        if (result.lane_valid[lane]) begin
          check(result.param_index[lane] == 20,
                "GAP_W parameter record was not broadcast");
        end
      end
      check(result.last_elem == (group == 1), "GAP_W last mismatch");
      accept_result();
    end
    expect_response(5);

    // PWCONV DOT fallback: Cin=5 and Cout=6 exercise both K and Cout tails;
    // W=2 proves architectural WHC order and reuse of the same linear
    // W[oc][k] matrix at multiple spatial positions.
    pw_act[0] = 1;  pw_act[1] = -2; pw_act[2] = 3;
    pw_act[3] = -4; pw_act[4] = 5;
    pw_act[5] = -1; pw_act[6] = 2; pw_act[7] = -3;
    pw_act[8] = 4;  pw_act[9] = -5;

    pw_weight[0]  = 1;    pw_weight[1]  = 2;
    pw_weight[2]  = 3;    pw_weight[3]  = 4;
    pw_weight[4]  = 5;
    pw_weight[5]  = -1;   pw_weight[6]  = 1;
    pw_weight[7]  = -1;   pw_weight[8]  = 1;
    pw_weight[9]  = -1;
    pw_weight[10] = 2;    pw_weight[11] = 0;
    pw_weight[12] = -2;   pw_weight[13] = 0;
    pw_weight[14] = 2;
    pw_weight[15] = -3;   pw_weight[16] = -2;
    pw_weight[17] = -1;   pw_weight[18] = 0;
    pw_weight[19] = 1;
    pw_weight[20] = 127;  pw_weight[21] = -128;
    pw_weight[22] = 1;    pw_weight[23] = -1;
    pw_weight[24] = 2;
    pw_weight[25] = 1;    pw_weight[26] = 1;
    pw_weight[27] = 1;    pw_weight[28] = 1;
    pw_weight[29] = 1;

    for (oc = 0; oc < 6; oc = oc + 1) begin
      for (k = 0; k < 5; k = k + 1) begin
        set_weight_byte((oc * 5) + k, pw_weight[(oc * 5) + k]);
      end
    end
    for (w = 0; w < 2; w = w + 1) begin
      for (group = 0; group < 2; group = group + 1) begin
        data = '0;
        for (lane = 0; lane < 4; lane = lane + 1) begin
          if ((group * 4 + lane) < 5) begin
            data[lane] = pw_act[(w * 5) + (group * 4) + lane];
          end
        end
        write_spad_group(BUF_ACT_SRC, group ? 4'b0001 : 4'hf,
                         500 + w*2 + group, data);
      end
    end

    command = make_cmd(OP_PWCONV, BUF_ACT_SRC, BUF_ACT_DST, BUF_ACT_SRC,
                       500, 600, 5, 6, 1, 1, 2, 1'b0);
    command.desc.weight_base = 13'd0;
    read_start   = read_handshakes;
    weight_start = weight_handshakes;
    spad_req_allow       = 1'b0;
    weight_req_allow     = 1'b0;
    weight_rsp_delay_cfg = 1;
    send_command(command);

    // Activation request payload must remain stable while SPAD backpressures.
    while (!spad_rd_req_valid) @(negedge clk);
    stalled_spad_buffer     = spad_rd_buffer;
    stalled_spad_lane_valid = spad_rd_lane_valid;
    stalled_spad_addr       = spad_rd_addr;
    repeat (3) begin
      @(posedge clk);
      #1;
      check(spad_rd_req_valid &&
            (spad_rd_buffer == stalled_spad_buffer) &&
            (spad_rd_lane_valid == stalled_spad_lane_valid) &&
            (spad_rd_addr == stalled_spad_addr),
            "PW SPAD request changed under backpressure");
    end
    @(negedge clk);
    spad_req_allow = 1'b1;

    // The first weight request is independently stalled and must likewise be
    // stable. The returned line is then delayed by the weight model.
    while (!weight_req_valid) @(negedge clk);
    stalled_weight_row = weight_req_row;
    repeat (3) begin
      @(posedge clk);
      #1;
      check(weight_req_valid && (weight_req_row == stalled_weight_row),
            "PW weight request changed under backpressure");
    end
    @(negedge clk);
    weight_req_allow = 1'b1;

    for (w = 0; w < 2; w = w + 1) begin
      for (group = 0; group < 2; group = group + 1) begin
        wait_result();
        check(result.lane_valid == (group ? 4'b0011 : 4'hf),
              "PW Cout-tail lane mask mismatch");
        check(result.dst_addr[0] == (600 + w*2 + group),
              "PW WHC destination order mismatch");
        check(result.last_elem == ((w == 1) && (group == 1)),
              "PW last_elem mismatch");
        for (lane = 0; lane < 4; lane = lane + 1) begin
          oc = group * 4 + lane;
          if (oc < 6) begin
            expected = 0;
            for (k = 0; k < 5; k = k + 1) begin
              expected = expected +
                         (pw_act[w*5+k] * pw_weight[oc*5+k]);
            end
            check($signed(result.lane_data[lane]) == expected,
                  "PW signed DOT result mismatch");
            check(result.param_index[lane] == (20 + oc),
                  "PW parameter index mismatch");
          end
        end
        if ((w == 0) && (group == 0)) begin
          result_snapshot = result;
          repeat (2) begin
            @(posedge clk);
            #1;
            check(result_valid && (result === result_snapshot),
                  "PW result changed under backpressure");
          end
        end
        accept_result();
      end
    end
    expect_response(12);
    check((read_handshakes - read_start) == 8,
          "PW did not issue one four-lane SPAD read per K group");
    check((weight_handshakes - weight_start) == 16,
          "PW 128-bit line-cache request count mismatch");

    // Normal BCResBlock PW consumes the height-reduced CxW tensor directly
    // from F1_P0 and may commit another H=1 tensor to F1_P1.  Keep the ACT
    // PW above intact so both selector families are covered.
    for (w = 0; w < 2; w = w + 1) begin
      for (k = 0; k < 5; k = k + 1) begin
        pw_act[w*5+k] = w ? -(k + 1) : (k + 1);
      end
    end
    for (oc = 0; oc < 4; oc = oc + 1) begin
      for (k = 0; k < 5; k = k + 1) begin
        pw_weight[oc*5+k] = (((oc + 1) * (k + 1)) % 7) - 3;
        set_weight_byte(768 + (oc * 5) + k, pw_weight[oc*5+k]);
      end
    end
    for (w = 0; w < 2; w = w + 1) begin
      for (group = 0; group < 2; group = group + 1) begin
        data = '0;
        for (lane = 0; lane < 4; lane = lane + 1) begin
          if ((group * 4 + lane) < 5) begin
            data[lane] = pw_act[w*5 + group*4 + lane];
          end
        end
        write_spad_group(BUF_F1_P0, group ? 4'b0001 : 4'hf,
                         350 + w*2 + group, data);
      end
    end
    command = make_cmd(OP_PWCONV, BUF_F1_P0, BUF_F1_P1, BUF_ACT_SRC,
                       350, 360, 5, 4, 1, 1, 2, 1'b0);
    command.desc.weight_base = 13'd768;
    read_start = read_handshakes;
    send_command(command);
    for (w = 0; w < 2; w = w + 1) begin
      wait_result();
      check((result.lane_valid == 4'hf) &&
            (result.dst_addr[0] == (360 + w)) &&
            (result.last_elem == (w == 1)),
            "F1 PW result metadata mismatch");
      for (lane = 0; lane < 4; lane = lane + 1) begin
        expected = 0;
        for (k = 0; k < 5; k = k + 1) begin
          expected = expected + pw_act[w*5+k] * pw_weight[lane*5+k];
        end
        check($signed(result.lane_data[lane]) == expected,
              "F1 PW signed DOT mismatch");
      end
      accept_result();
    end
    expect_response(8);
    check((read_handshakes - read_start) == 4,
          "F1 PW did not issue one CxW read per K group");

    // FC shares the DOT accumulator but has no AGU spatial loop. Use P0 input,
    // a three-channel K tail, signed extreme weights, and a one-lane Cout tail.
    fc_act[0] = -2; fc_act[1] = 3; fc_act[2] = 4;
    fc_weight[0]  = 1;    fc_weight[1]  = 2;    fc_weight[2]  = 3;
    fc_weight[3]  = -1;   fc_weight[4]  = -2;   fc_weight[5]  = -3;
    fc_weight[6]  = 127;  fc_weight[7]  = -128; fc_weight[8]  = 1;
    fc_weight[9]  = 0;    fc_weight[10] = 5;    fc_weight[11] = -5;
    fc_weight[12] = 2;    fc_weight[13] = 2;    fc_weight[14] = 2;
    for (oc = 0; oc < 5; oc = oc + 1) begin
      for (k = 0; k < 3; k = k + 1) begin
        set_weight_byte(256 + (oc * 3) + k,
                        fc_weight[(oc * 3) + k]);
      end
    end
    data = '0;
    data[0] = fc_act[0]; data[1] = fc_act[1]; data[2] = fc_act[2];
    write_spad_group(BUF_F1_P0, 4'b0111, 13'd300, data);

    command = make_cmd(OP_FC, BUF_F1_P0, BUF_F1_P1, BUF_ACT_SRC,
                       300, 400, 3, 5, 1, 1, 1, 1'b0);
    command.desc.weight_base = 13'd256;
    read_start   = read_handshakes;
    weight_start = weight_handshakes;
    weight_rsp_delay_cfg = 2;
    send_command(command);
    for (group = 0; group < 2; group = group + 1) begin
      wait_result();
      check(result.lane_valid == (group ? 4'b0001 : 4'hf),
            "FC Cout-tail lane mask mismatch");
      check(result.dst_addr[0] == (400 + group),
            "FC destination order mismatch");
      for (lane = 0; lane < 4; lane = lane + 1) begin
        oc = group * 4 + lane;
        if (oc < 5) begin
          expected = 0;
          for (k = 0; k < 3; k = k + 1) begin
            expected = expected + (fc_act[k] * fc_weight[oc*3+k]);
          end
          check($signed(result.lane_data[lane]) == expected,
                "FC signed DOT result mismatch");
        end
      end
      accept_result();
    end
    expect_response(5);
    check((read_handshakes - read_start) == 2,
          "FC SPAD K-group read count mismatch");
    check((weight_handshakes - weight_start) == 1,
          "FC 128-bit line-cache request count mismatch");
    weight_rsp_delay_cfg = 0;

    // Exact 1x1 CONV2D is accepted as the same dense DOT schedule as PW.
    set_weight_byte(512, 4);    set_weight_byte(513, 5);
    set_weight_byte(514, -2);   set_weight_byte(515, 1);
    set_weight_byte(516, 127);  set_weight_byte(517, -128);
    data = '0;
    data[0] = 24'sd2; data[1] = -24'sd3;
    write_spad_group(BUF_ACT_SRC, 4'b0011, 13'd520, data);
    command = make_cmd(OP_CONV2D, BUF_ACT_SRC, BUF_ACT_DST, BUF_ACT_SRC,
                       520, 700, 2, 3, 1, 1, 1, 1'b0);
    command.desc.weight_base = 13'd512;
    weight_start = weight_handshakes;
    send_command(command);
    wait_result();
    check((result.lane_valid == 4'b0111) && result.last_elem &&
          ($signed(result.lane_data[0]) == -40'sd7) &&
          ($signed(result.lane_data[1]) == -40'sd7) &&
          ($signed(result.lane_data[2]) == 40'sd638),
          "CONV2D 1x1 DOT fallback mismatch");
    accept_result();
    expect_response(3);
    check((weight_handshakes - weight_start) == 1,
          "CONV2D 1x1 line-cache request count mismatch");

    // Spatial DW is now delegated to nfu_spatial_engine.  A misaligned DW
    // weight image is still rejected atomically before any memory traffic.
    command = make_cmd(OP_DWCONV, BUF_ACT_SRC, BUF_ACT_DST, BUF_ACT_SRC,
                       0, 0, 4, 4, 3, 3, 1, 1'b0);
    command.desc.kernel_h = 3'd3;
    command.desc.pad_mode = PAD_SAME_ZERO;
    command.desc.weight_base = 13'd1;
    weight_start = weight_handshakes;
    send_command(command);
    check((read_handshakes - reads_at_start) == 0,
          "misaligned DW issued SPAD read");
    expect_error(NPU_ERR_NFU, 8'h30);
    check(weight_handshakes == weight_start,
          "misaligned DW issued weight read");

    // General KxK CONV is supported by the spatial sub-engine.  A mismatched
    // architectural output count remains a pre-execution command error.
    command = make_cmd(OP_CONV2D, BUF_ACT_SRC, BUF_ACT_DST, BUF_ACT_SRC,
                       0, 0, 4, 4, 3, 3, 1, 1'b0);
    command.desc.kernel_h = 3'd3;
    command.desc.kernel_w = 3'd3;
    command.desc.pad_mode = PAD_SAME_ZERO;
    command.expected_output_count = command.expected_output_count + 1'b1;
    weight_start = weight_handshakes;
    send_command(command);
    check((read_handshakes - reads_at_start) == 0,
          "bad-count KxK CONV issued SPAD read");
    expect_error(NPU_ERR_NFU, 8'h30);
    check(weight_handshakes == weight_start,
          "bad-count KxK CONV issued weight read");

    // AGU catches the second COPY group at bank-local address 8192. First
    // result is real, then the operation terminates with SPAD_BOUNDS and no rsp.
    data = '0;
    data[0] = 24'sd9; data[1] = 24'sd8;
    data[2] = 24'sd7; data[3] = 24'sd6;
    write_spad_group(BUF_ACT_SRC, 4'hf, 13'd8191, data);
    command = make_cmd(OP_COPY, BUF_ACT_SRC, BUF_ACT_DST, BUF_ACT_SRC,
                       8191, 0, 4, 4, 1, 1, 2, 1'b0);
    send_command(command);
    wait_result();
    check(!result.last_elem && ($signed(result.lane_data[0]) == 40'sd9),
          "bounds test first legal group mismatch");
    accept_result();
    expect_error(NPU_ERR_SPAD_BOUNDS, 8'h02);

    // Recovery after error/drain.
    command = make_cmd(OP_COPY, BUF_ACT_SRC, BUF_ACT_DST, BUF_ACT_SRC,
                       0, 0, 4, 4, 1, 1, 1, 1'b0);
    send_command(command);
    wait_result();
    check(result.last_elem, "post-error recovery result mismatch");
    accept_result();
    expect_response(4);

    // Role is decoded only inside activation_spad. Write physical B through
    // logical ACT_DST while role=0, then read it as logical ACT_SRC at role=1.
    data = '0;
    data[0] = 24'sd42; data[1] = -24'sd43;
    data[2] = 24'sd44; data[3] = -24'sd45;
    write_spad_group(BUF_ACT_DST, 4'hf, 13'd5, data);
    command = make_cmd(OP_COPY, BUF_ACT_SRC, BUF_ACT_DST, BUF_ACT_SRC,
                       5, 10, 4, 4, 1, 1, 1, 1'b0);
    command.src_role_is_b = 1'b1;
    send_command(command);
    wait_result();
    check(($signed(result.lane_data[0]) == 40'sd42) &&
          ($signed(result.lane_data[1]) == -40'sd43),
          "A/B role was decoded more than once");
    accept_result();
    expect_response(4);

    repeat (5) @(posedge clk);
    if (failures == 0) begin
      $display("PASS: NFU core baseline and spatial command routing");
      $finish;
    end
    $fatal(1, "FAIL: %0d checks failed", failures);
  end

endmodule
