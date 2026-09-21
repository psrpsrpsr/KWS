`timescale 1ns/1ps

// ACC capture/commit regression. Requests and golden packets are generated
// independently before launch. White-box access is restricted to depositing
// otherwise unreachable ACC boundary values and checking the two register
// edges. No force/release of an unpacked array element is required by XSim.
module abi2_nfu_acc_commit_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;
  localparam integer MAX_TRACE = 512;
  logic clk_i = 0, rst_ni = 0, flush_i = 0;
  always #5 clk_i = ~clk_i;
  logic cmd_valid, cmd_ready, packet_valid, packet_ready, completion_valid, completion_ready, busy;
  abi2_op_command_t cmd, active;
  abi2_acc32_packet_t packet;
  abi2_engine_completion_t completion;
  act8_t [3:0] branch0, branch1, branch2;
  logic wreq, wready, wrsp, wrsp_ready;
  logic [8:0] wrow;
  logic [127:0] wdata;
  logic sreq, sready, srsp, srsp_ready, sbounds;
  abi2_buffer_e sbuf;
  logic [3:0] smask, rmask;
  logic [3:0][12:0] saddr;
  logic [3:0][7:0] sdata;
  integer cycle = 0, failures = 0, jobs = 0, good_jobs = 0, error_jobs = 0, abort_jobs = 0;
  integer nreq, npacket, req_seen, rsp_seen, packet_seen, values_seen, wreq_seen, wrsp_seen;
  integer pending_trace, wd, sd, response_delay = 2;
  integer seed_ordinal = 0, spad_fault_kind = 0, abort_mode = 0, abort_ordinal = 2;
  integer expected_detail = 0, capture_cycle, captures = 0, commits = 0, atomic_errors = 0;
  integer error_prefix_packets = 0, prefix_errors = 0;
  integer poison_changes = 0, packet_stalls = 0, completion_stalls = 0;
  integer seed_value [0:3], reference_acc [0:3], captured_old [0:3];
  logic [3:0][7:0] seed_data;
  logic signed [32:0] captured_candidate [0:3];
  logic [3:0] captured_mask;
  logic captured_error, captured_overflow, captured_flush;
  logic wp, sp, poison_pending, commit_pending, aborting, hold_packet, flush_release;
  logic weights_are_one = 0;
  logic [8:0] pending_row;
  logic p_stalled, c_stalled, s_stalled, w_stalled;
  abi2_acc32_packet_t held_packet;
  abi2_engine_completion_t held_completion;
  logic [3:0][12:0] held_addr;
  logic [3:0] held_mask;
  abi2_buffer_e held_buffer;
  logic [8:0] held_row;

  typedef struct packed {
    logic [12:0] address;
    logic [3:0] lanes;
    logic [3:0][7:0] data;
    logic [3:0][7:0] weight;
    integer owner;
  } request_ref_t;
  request_ref_t requests [0:MAX_TRACE-1];
  abi2_acc32_packet_t packets [0:MAX_TRACE-1];

  abi2_nfu_engine dut (
    .clk_i(clk_i), .rst_ni(rst_ni), .flush_i(flush_i),
    .hard_flush_i(1'b0),
    .cmd_valid_i(cmd_valid), .cmd_ready_o(cmd_ready), .cmd_i(cmd),
    .packet_valid_o(packet_valid), .packet_ready_i(packet_ready), .packet_o(packet),
    .resadd_branch0_o(branch0), .resadd_branch1_o(branch1), .resadd_branch2_o(branch2),
    .completion_valid_o(completion_valid), .completion_ready_i(completion_ready),
    .completion_o(completion), .busy_o(busy),
    .weight_req_valid_o(wreq), .weight_req_ready_i(wready), .weight_req_row_o(wrow),
    .weight_rsp_valid_i(wrsp), .weight_rsp_ready_o(wrsp_ready),
    .weight_rsp_data_i(wdata), .weight_rsp_error_i(1'b0),
    .spad_rd_req_valid_o(sreq), .spad_rd_req_ready_i(sready),
    .spad_rd_buffer_o(sbuf), .spad_rd_lane_valid_o(smask), .spad_rd_addr_o(saddr),
    .spad_rd_rsp_valid_i(srsp), .spad_rd_rsp_ready_o(srsp_ready),
    .spad_rd_rsp_lane_valid_i(rmask), .spad_rd_rsp_data_i(sdata),
    .spad_rd_rsp_bounds_error_i(sbounds)
  );
  assign wready = !wp && !wrsp && cycle%3 != 1;
  assign sready = !sp && !srsp && cycle%5 != 2;
  assign packet_ready = !hold_packet && cycle%4 == 1;

  task automatic check(input logic ok, input string message);
    if (ok !== 1'b1) begin
      failures = failures+1;
      $display("FAIL COMMIT job=%0d req=%0d rsp=%0d packet=%0d %s @%0t",
               jobs,req_seen,rsp_seen,packet_seen,message,$time);
      if (failures >= 20) $fatal(1,"ACC COMMIT failure limit");
    end
  endtask
  function automatic integer signed_byte(input integer index);
    case (index%8)
      0: signed_byte = -128;
      1: signed_byte = 127;
      2: signed_byte = -1;
      3: signed_byte = 1;
      4: signed_byte = 0;
      5: signed_byte = 64;
      6: signed_byte = -64;
      default: signed_byte = 17;
    endcase
  endfunction
  function automatic integer weight_byte(input integer address);
    weight_byte = weights_are_one ? 1 : signed_byte(address);
  endfunction
  function automatic longint signed delta(input integer index, input integer lane);
    longint signed value;
    begin
      value = $signed(requests[index].data[lane]);
      if (active.descriptor.opcode == ABI2_OPCODE_DWCONV)
        value = requests[index].lanes[lane] ? value*$signed(requests[index].weight[lane]) : 0;
      delta = value;
    end
  endfunction
  task automatic build_reference;
    integer positions, groups, source_groups, pos, g, h, w, tap, taps, lane, channel, address;
    longint signed sum [0:3];
    begin
      nreq = 0; npacket = 0;
      positions = int'(active.descriptor.width)*int'(active.descriptor.hout);
      if (active.descriptor.opcode == ABI2_OPCODE_AVGPOOL_H) positions = int'(active.descriptor.width);
      if (active.descriptor.opcode == ABI2_OPCODE_GAP_W) positions = 1;
      groups = (int'(active.descriptor.cout)+3)/4;
      source_groups = (int'(active.descriptor.cin)+3)/4;
      taps = active.descriptor.opcode == ABI2_OPCODE_DWCONV ? int'(active.descriptor.kernel_h) :
             active.descriptor.opcode == ABI2_OPCODE_AVGPOOL_H ? int'(active.descriptor.hin) :
             int'(active.descriptor.width);
      for (pos = 0; pos < positions; pos = pos+1)
        for (g = 0; g < groups; g = g+1) begin
          if (npacket == MAX_TRACE) $fatal(1,"packet reference capacity");
          h = active.descriptor.opcode == ABI2_OPCODE_DWCONV ? pos%int'(active.descriptor.hout) : 0;
          w = active.descriptor.opcode == ABI2_OPCODE_DWCONV ? pos/int'(active.descriptor.hout) : pos;
          packets[npacket] = '0;
          for (lane = 0; lane < 4; lane = lane+1) sum[lane] = 0;
          for (tap = 0; tap < taps; tap = tap+1) begin
            if (nreq == MAX_TRACE) $fatal(1,"request reference capacity");
            address = int'(active.descriptor.src_base)+(h+tap)*source_groups+g;
            if (active.descriptor.opcode != ABI2_OPCODE_GAP_W)
              address = address+w*int'(active.descriptor.hin)*source_groups;
            requests[nreq] = '0;
            requests[nreq].address = address;
            requests[nreq].owner = npacket;
            for (lane = 0; lane < 4; lane = lane+1) begin
              requests[nreq].lanes[lane] = g*4+lane < int'(active.descriptor.cout);
              requests[nreq].data[lane] = signed_byte(nreq*3+lane);
              requests[nreq].weight[lane] = weight_byte(int'(active.descriptor.weight_base)+
                                                        tap*int'(active.descriptor.cin)+g*4+lane);
              if (nreq+1 == seed_ordinal) begin
                requests[nreq].data[lane] = seed_data[lane];
                sum[lane] = seed_value[lane];
              end
              if (requests[nreq].lanes[lane]) sum[lane] = sum[lane]+delta(nreq,lane);
            end
            nreq = nreq+1;
          end
          packets[npacket].job_id = active.job_id;
          packets[npacket].op_tag = active.op_tag;
          packets[npacket].descriptor_index = active.descriptor_index;
          packets[npacket].h = h;
          packets[npacket].last_elem = pos == positions-1 && g == groups-1;
          for (lane = 0; lane < 4; lane = lane+1) begin
            channel = g*4+lane;
            if (channel < int'(active.descriptor.cout)) begin
              packets[npacket].lane_valid[lane] = 1;
              packets[npacket].lane_data[lane] = sum[lane];
              packets[npacket].oc[lane] = channel;
              packets[npacket].dst_addr[lane] = int'(active.descriptor.dst_base)+pos*groups+g;
              packets[npacket].param_index[lane] = int'(active.descriptor.param_base)+1+
                  (active.descriptor.opcode == ABI2_OPCODE_DWCONV ? channel : 0);
            end
          end
          npacket = npacket+1;
        end
    end
  endtask

  // Public handshakes are sampled before NBA at posedges. Memory responses,
  // poison and fault seeds are driven at negedges, never racing the DUT edge.
  always @(posedge clk_i) begin : monitor
    integer lane;
    if (!rst_ni) begin
      cycle <= 0; wp <= 0; sp <= 0; wrsp <= 0; srsp <= 0;
      poison_pending = 0; commit_pending = 0;
      p_stalled = 0; c_stalled = 0; s_stalled = 0; w_stalled = 0;
    end else begin
      cycle <= cycle+1;
      if (wrsp && wrsp_ready) begin wrsp <= 0; wrsp_seen = wrsp_seen+1; end
      if (wreq && wready) begin
        check(active.descriptor.opcode == ABI2_OPCODE_DWCONV, "unexpected weight transaction");
        check(int'(wrow) == int'(active.descriptor.weight_base)/16+wreq_seen, "weight address order");
        wreq_seen = wreq_seen+1; wp <= 1; pending_row <= wrow; wd = 1;
      end
      if (sreq && sready) begin
        check(!aborting && req_seen < nreq, "SPAD after abort/end");
        if (req_seen < nreq) begin
          check(sbuf == active.descriptor.src_sel && smask === requests[req_seen].lanes,
                "SPAD buffer/mask mismatch");
          check(packet_seen == requests[req_seen].owner, "SPAD packet owner mismatch");
          for (lane = 0; lane < 4; lane = lane+1)
            if (smask[lane]) check(saddr[lane] === requests[req_seen].address, "SPAD address mismatch");
        end
        pending_trace <= req_seen; req_seen = req_seen+1; sp <= 1; sd = response_delay;
      end
      if (srsp && srsp_ready) begin
        srsp <= 0; rsp_seen = rsp_seen+1; poison_pending = 1;
        if (!flush_i) begin
          check(!commit_pending, "candidate overwritten before previous commit");
          commit_pending = 1; capture_cycle = cycle+1; captured_mask = requests[pending_trace].lanes;
          captured_error = sbounds || ((rmask & captured_mask) != captured_mask);
          captured_overflow = 0; captured_flush = 0;
          for (lane = 0; lane < 4; lane = lane+1) begin
            captured_old[lane] = reference_acc[lane];
            captured_candidate[lane] = captured_mask[lane] ?
                $signed(reference_acc[lane])+delta(pending_trace,lane) : 0;
            if (captured_mask[lane] && captured_candidate[lane][32] != captured_candidate[lane][31])
              captured_overflow = 1;
          end
          captures = captures+1;
        end
      end
      if (flush_i) begin
        p_stalled = 0; c_stalled = 0; s_stalled = 0; w_stalled = 0;
        check(!packet_valid && !completion_valid && !sreq && !wreq && !cmd_ready, "flush output mask");
      end else begin
        if (p_stalled) check(packet_valid && packet === held_packet, "stalled packet changed");
        if (c_stalled) check(completion_valid && completion === held_completion, "stalled completion changed");
        if (s_stalled) check(sreq && saddr === held_addr && smask === held_mask && sbuf === held_buffer,
                             "stalled SPAD request changed");
        if (w_stalled) check(wreq && wrow === held_row, "stalled weight request changed");
        p_stalled = packet_valid && !packet_ready; c_stalled = completion_valid && !completion_ready;
        s_stalled = sreq && !sready; w_stalled = wreq && !wready;
        if (p_stalled) packet_stalls = packet_stalls+1;
        if (c_stalled) completion_stalls = completion_stalls+1;
        held_packet = packet; held_completion = completion;
        held_addr = saddr; held_mask = smask; held_buffer = sbuf; held_row = wrow;
        if (aborting) check(!packet_valid && !completion_valid, "aborted output leaked");
        if (expected_detail != 0 && packet_seen >= error_prefix_packets)
          check(!packet_valid, "failing packet exposed beyond allowed retired prefix");
        if (packet_valid && packet_ready) begin
          check(packet_seen < npacket, "extra packet");
          if (packet_seen < npacket) check(packet === packets[packet_seen], "packet numeric/metadata mismatch");
          check(branch0 === '0 && branch1 === '0 && branch2 === '0, "non-RESADD branch output");
          for (lane = 0; lane < 4; lane = lane+1) begin
            if (packet.lane_valid[lane]) values_seen = values_seen+1;
            reference_acc[lane] = 0;
          end
          packet_seen = packet_seen+1;
        end
      end
    end
  end

  always @(negedge clk_i) begin : response_and_commit_checks
    integer lane, byte_index;
    if (rst_ni) begin
      if (commit_pending) begin
        if (cycle == capture_cycle) begin
          check(dut.acc_candidate_mask_q === captured_mask &&
                dut.acc_candidate_spad_error_q === captured_error, "capture metadata mismatch");
          for (lane = 0; lane < 4; lane = lane+1) begin
            check(dut.acc_candidate_q[lane] === captured_candidate[lane], "capture arithmetic mismatch");
            check(dut.accumulator_q[lane] === captured_old[lane], "ACC changed on capture edge");
          end
          if (abort_mode == 2 && rsp_seen == abort_ordinal) begin
            flush_i <= 1; flush_release = 1; aborting = 1; captured_flush = 1;
          end
        end else if (cycle == capture_cycle+1) begin
          for (lane = 0; lane < 4; lane = lane+1) begin
            if (!captured_flush && !captured_error && !captured_overflow && captured_mask[lane])
              reference_acc[lane] = captured_candidate[lane][31:0];
            check(dut.accumulator_q[lane] === reference_acc[lane], "commit not atomic/incorrect active-lane write");
          end
          if (captured_error || captured_overflow) atomic_errors = atomic_errors+1;
          if (!captured_flush && !captured_error && !captured_overflow) commits = commits+1;
          commit_pending = 0;
        end else check(0,"commit check scheduling escaped two-edge window");
      end
      // Clear a flush only after its asserted edge. A COMMIT flush was just
      // requested above when cycle == capture_cycle, so hold it one more edge.
      if (flush_release && (!commit_pending || cycle != capture_cycle)) begin
        flush_i <= 0; flush_release = 0;
      end
      if (poison_pending) begin
        sdata <= 32'h55aa33cc; rmask <= 0; sbounds <= 1;
        poison_pending = 0; poison_changes = poison_changes+1;
      end
      if (wp && !wrsp) begin
        if (wd > 0) wd = wd-1;
        else begin
          wp <= 0; wrsp <= 1;
          for (byte_index = 0; byte_index < 16; byte_index = byte_index+1)
            wdata[byte_index*8 +: 8] <= weight_byte(int'(pending_row)*16+byte_index);
        end
      end
      if (sp && !srsp) begin
        if (sd > 0) sd = sd-1;
        else begin
          sp <= 0; srsp <= 1; sdata <= requests[pending_trace].data;
          rmask <= requests[pending_trace].lanes; sbounds <= 0;
          if (pending_trace+1 == seed_ordinal) begin
            // Constant lane selects are deliberate: XSim rejects force on
            // unpacked elements, but supports these ordinary TB deposits.
            dut.accumulator_q[0] = seed_value[0];
            dut.accumulator_q[1] = seed_value[1];
            dut.accumulator_q[2] = seed_value[2];
            dut.accumulator_q[3] = seed_value[3];
            for (lane = 0; lane < 4; lane = lane+1) reference_acc[lane] = seed_value[lane];
            if (spad_fault_kind == 1) sbounds <= 1;
            if (spad_fault_kind == 2) rmask <= requests[pending_trace].lanes & 4'b1110;
          end
          if (abort_mode == 1 && pending_trace+1 == abort_ordinal) begin
            flush_i <= 1; flush_release = 1; aborting = 1;
          end
        end
      end
    end
  end

  task automatic clean_controls;
    begin
      seed_ordinal = 0; spad_fault_kind = 0; abort_mode = 0; expected_detail = 0;
      error_prefix_packets = 0;
      weights_are_one = 0; hold_packet = 0; aborting = 0; response_delay = 2;
    end
  endtask
  task automatic wait_idle;
    integer guard;
    begin
      guard = 0;
      while ((!cmd_ready || commit_pending) && guard < 10000) begin @(negedge clk_i); #1; guard = guard+1; end
      if (guard == 10000) $fatal(1,"COMMIT idle watchdog");
      check(!wp && !sp && !wrsp && !srsp, "idle before memory drained");
    end
  endtask
  task automatic launch(input abi2_op_command_t command);
    begin
      wait_idle(); @(negedge clk_i); #1;
      jobs = jobs+1; active = command;
      active.job_id = 16'h7400+jobs; active.op_tag = jobs%69; active.descriptor_index = jobs%69;
      req_seen = 0; rsp_seen = 0; packet_seen = 0; values_seen = 0; wreq_seen = 0; wrsp_seen = 0;
      for (integer lane = 0; lane < 4; lane = lane+1) reference_acc[lane] = 0;
      build_reference(); completion_ready = 0; cmd = active; cmd_valid = 1;
      @(posedge clk_i); check(cmd_ready,"command acceptance");
      @(negedge clk_i); #1; cmd_valid = 0;
    end
  endtask
  task automatic finish_job;
    integer guard, rows, prefix_values, p, lane;
    abi2_engine_completion_t expected;
    begin
      guard = 0;
      while (!completion_valid && guard < 20000) begin @(negedge clk_i); #1; guard = guard+1; end
      if (guard == 20000) $fatal(1,"COMMIT completion watchdog job=%0d",jobs);
      expected = '0; expected.job_id = active.job_id; expected.op_tag = active.op_tag;
      expected.descriptor_index = active.descriptor_index;
      if (expected_detail == 0) begin
        expected.produced_count = active.descriptor.expected_output_count;
        check(req_seen == nreq && rsp_seen == nreq && packet_seen == npacket &&
              values_seen == int'(expected.produced_count), "success conservation");
        good_jobs = good_jobs+1;
      end else begin
        expected.error_class = ABI2_RUNTIME_ERROR_NFU; expected.error_detail = expected_detail;
        prefix_values = 0;
        for (p = 0; p < error_prefix_packets; p = p+1)
          for (lane = 0; lane < 4; lane = lane+1)
            if (packets[p].lane_valid[lane]) prefix_values = prefix_values+1;
        expected.produced_count = prefix_values;
        check(req_seen == seed_ordinal && rsp_seen == seed_ordinal &&
              packet_seen == error_prefix_packets && values_seen == prefix_values,
              "error conservation/retired prefix mismatch");
        if (error_prefix_packets != 0) begin
          prefix_errors = prefix_errors+1;
          $display("ACC_PREFIX_ERROR opcode=%0d detail=%02h packets=%0d produced_count=%0d requests=%0d responses=%0d",
                   int'(active.descriptor.opcode),expected_detail,packet_seen,prefix_values,req_seen,rsp_seen);
        end
        error_jobs = error_jobs+1;
      end
      check(completion === expected,"completion detail/count/identity mismatch");
      rows = active.descriptor.opcode == ABI2_OPCODE_DWCONV ?
             (int'(active.descriptor.weight_end)+15)/16-int'(active.descriptor.weight_base)/16 : 0;
      check(wreq_seen == rows && wrsp_seen == rows,"weight conservation");
      repeat (7) begin
        @(negedge clk_i); #1;
        check(completion_valid && completion === expected && !sreq && !wreq && !packet_valid,
              "completion hold leaked output/request");
      end
      completion_ready = 1; @(negedge clk_i); #1; wait_idle();
    end
  endtask
  task automatic run_good(input abi2_op_command_t command);
    begin launch(command); finish_job(); end
  endtask
  task automatic make_command(input integer op, input integer channels,
                              input integer reduction, input integer width,
                              input integer hout, output abi2_op_command_t command);
    begin
      command = '0; command.descriptor.engine = ABI2_ENGINE_NFU;
      command.descriptor.opcode = op == 0 ? ABI2_OPCODE_DWCONV :
                                  op == 1 ? ABI2_OPCODE_AVGPOOL_H : ABI2_OPCODE_GAP_W;
      command.descriptor.cin = channels; command.descriptor.cout = channels;
      command.descriptor.kernel_h = op == 0 ? reduction : 1;
      command.descriptor.kernel_w = 1;
      command.descriptor.kernel_h_code = op == 0 && reduction == 3 ? ABI2_KERNEL_CODE_K3 : ABI2_KERNEL_CODE_K1;
      command.descriptor.kernel_w_code = ABI2_KERNEL_CODE_K1;
      command.descriptor.pad_mode = ABI2_PAD_MODE_VALID;
      command.descriptor.width = width; command.descriptor.hout = hout;
      command.descriptor.hin = op == 0 ? reduction+hout-1 : reduction;
      command.descriptor.src_base = 29; command.descriptor.dst_base = 97;
      command.descriptor.src_sel = ABI2_BUFFER_ACT_SRC; command.descriptor.dst_sel = ABI2_BUFFER_ACT_DST;
      command.descriptor.param_base = 11; command.descriptor.weight_base = 271;
      command.descriptor.weight_end = 271+(op == 0 ? reduction : 1)*channels;
      command.descriptor.expected_output_count = (op == 0 ? width*hout : op == 1 ? width : 1)*channels;
    end
  endtask

  initial begin : tests
    abi2_op_command_t command;
    integer op, kind, mode, guard;
    cmd_valid = 0; cmd = '0; active = '0; completion_ready = 0; wdata = 0; sdata = 0; rmask = 0; sbounds = 0;
    hold_packet = 0; aborting = 0; flush_release = 0;
    nreq = 0; npacket = 0; req_seen = 0; rsp_seen = 0; packet_seen = 0; values_seen = 0; wreq_seen = 0; wrsp_seen = 0;
    for (integer lane = 0; lane < 4; lane = lane+1) begin seed_value[lane] = 0; reference_acc[lane] = 0; end
    seed_data = 0;
    repeat (4) @(negedge clk_i); #1; rst_ni = 1;
    repeat (2) @(negedge clk_i); #1;
    clean_controls(); make_command(0,5,1,2,2,command); run_good(command);
    make_command(0,4,3,2,2,command); run_good(command);
    make_command(1,7,5,2,1,command); run_good(command);
    make_command(2,5,1,7,1,command); run_good(command);
    // Exact signed boundaries, then a new element that must start from zero.
    for (op = 0; op < 3; op = op+1) begin
      clean_controls(); weights_are_one = 1; seed_ordinal = 1;
      seed_value[0] = 32'sh7ffffffe; seed_value[1] = 32'sh80000001;
      seed_value[2] = 32'sh7fffffff; seed_value[3] = 32'sh80000000;
      seed_data[0] = 1; seed_data[1] = -1; seed_data[2] = 0; seed_data[3] = 0;
      make_command(op,4,1,op == 2 ? 1 : 2,1,command); run_good(command);
    end
    // An inactive REDUCE lane's raw sum overflows, but its candidate must be
    // zero and must not fail the job. DW's inactive product is explicitly zero.
    for (op = 0; op < 2; op = op+1) begin
      clean_controls(); weights_are_one = 1; seed_ordinal = 1;
      seed_value[0] = 0; seed_value[1] = 0; seed_value[2] = 0; seed_value[3] = 32'sh7fffffff;
      seed_data[0] = 1; seed_data[1] = -1; seed_data[2] = 0; seed_data[3] = 127;
      make_command(op,3,1,2,1,command); run_good(command);
    end
    // On the last response, one overflowing active lane must prevent all
    // four writes. Bounds/missing-lane errors take priority over that overflow.
    for (op = 0; op < 3; op = op+1)
      for (kind = 0; kind < 4; kind = kind+1) begin
        clean_controls(); weights_are_one = 1; seed_ordinal = 3;
        seed_value[0] = 100; seed_value[1] = -200; seed_value[3] = 300;
        seed_value[2] = kind == 1 ? 32'sh80000000 : 32'sh7fffffff;
        seed_data = kind == 1 ? 32'hffffffff : 32'h01010101;
        spad_fault_kind = kind >= 2 ? kind-1 : 0;
        expected_detail = kind >= 2 ? 'h23 : 'h24;
        make_command(op,5,3,op == 2 ? 3 : 2,1,command);
        launch(command); finish_job();
        clean_controls(); run_good(command);
      end
    // A fully retired first packet remains counted when the final response
    // of packet two fails. Its numeric/metadata prefix is checked by the
    // normal packet monitor; no valid for packet two is permitted at all.
    for (op = 0; op < 2; op = op+1) begin
      clean_controls(); weights_are_one = 1; seed_ordinal = 6;
      error_prefix_packets = 1;
      seed_value[0] = 100; seed_value[1] = -200;
      seed_value[2] = 32'sh7fffffff; seed_value[3] = 300;
      seed_data = 32'h01010101;
      spad_fault_kind = op == 1 ? 1 : 0;
      expected_detail = op == 1 ? 'h23 : 'h24;
      make_command(op,4,3,2,1,command);
      launch(command); finish_job();
      clean_controls(); run_good(command);
    end
    // Cancellation on the response-capture edge and on the following COMMIT
    // edge. Every canceled job is immediately replayed without resetting DUT.
    for (op = 0; op < 3; op = op+1)
      for (mode = 1; mode <= 2; mode = mode+1) begin
        clean_controls(); abort_mode = mode; hold_packet = 1; response_delay = 4;
        make_command(op,5,3,op == 2 ? 3 : 2,1,command); launch(command); guard = 0;
        while (!aborting && guard < 10000) begin @(negedge clk_i); #1; guard = guard+1; end
        if (guard == 10000) $fatal(1,"COMMIT flush anchor watchdog");
        wait_idle();
        check(req_seen == abort_ordinal && rsp_seen == abort_ordinal && packet_seen == 0 &&
              values_seen == 0 && !completion_valid, "flush leaked/double-drained transaction");
        abort_jobs = abort_jobs+1;
        clean_controls(); run_good(command);
      end
    check(good_jobs == 29 && error_jobs == 14 && abort_jobs == 6 && prefix_errors == 2,
          "ACC COMMIT coverage count");
    check(captures > 0 && commits > 0 && atomic_errors == 14 && poison_changes >= captures,
          "capture/commit/error/poison coverage");
    check(packet_stalls > 0 && completion_stalls > 0,"backpressure coverage");
    if (failures != 0) $fatal(1,"abi2_nfu_acc_commit_tb FAIL count=%0d",failures);
    $display("abi2_nfu_acc_commit_tb PASS good=%0d errors=%0d aborted=%0d prefix_errors=%0d captures=%0d commits=%0d atomic_errors=%0d poison_changes=%0d",
             good_jobs,error_jobs,abort_jobs,prefix_errors,captures,commits,atomic_errors,poison_changes);
    $finish;
  end
  initial begin #20000000; $fatal(1,"ACC COMMIT global watchdog"); end
endmodule
