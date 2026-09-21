`timescale 1ns/1ps

// Stage-2 AGU regression.  Expected requests are generated BEFORE launch by
// logical tensor/tap loops, never from DUT addresses or private state.
module abi2_nfu_agu_pipeline_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;
  localparam integer MAX_TRACE = 65536;
  logic clk_i = 0, rst_ni = 0, flush_i = 0;
  always #5 clk_i = ~clk_i;
  logic cmd_valid, cmd_ready, packet_valid, packet_ready;
  logic completion_valid, completion_ready, busy;
  abi2_op_command_t cmd, active;
  abi2_acc32_packet_t packet;
  abi2_engine_completion_t completion;
  act8_t [3:0] branch0, branch1, branch2;
  logic wreq, wready, wrsp, wrsp_ready;
  logic [8:0] wrow;
  logic [127:0] wdata;
  logic sreq, sready, srsp, srsp_ready, sbounds_error;
  abi2_buffer_e sbuf;
  logic [3:0] smask, rmask;
  logic [3:0][12:0] saddr;
  logic [3:0][7:0] sdata;
  integer cycle = 0, failures = 0, jobs = 0, good_jobs = 0, abort_jobs = 0;
  integer fault_jobs = 0, fault_mode = 0, fault_rsp_seen;
  integer seed, nreq, npacket, req_seen, packet_seen, values_seen;
  integer wreq_seen, wrsp_seen, srsp_seen, req_total = 0, packet_total = 0;
  integer request_stalls = 0, packet_stalls = 0, completion_stalls = 0;
  integer padding_taps = 0, crossed_windows = 0, cmd_edge, first_req_edge;
  integer completed_cycles = 0, first_req_latency_total = 0;
  integer source_wraps = 0, destination_wraps = 0;
  integer completion_edge, last_packet_edge, last_good_cycles, last_packet_cycles;
  integer wdelay, sdelay, wd, sd;
  logic wp, sp, aborting, hold_packet, no_backpressure;
  logic [8:0] pending_row;
  abi2_buffer_e pending_buffer;
  logic [3:0] pending_mask;
  logic [3:0][12:0] pending_addr;
  logic [1:0] pending_fault;
  logic s_stalled, p_stalled, c_stalled, w_stalled;
  abi2_buffer_e held_buffer;
  logic [3:0] held_mask;
  logic [3:0][12:0] held_addr;
  logic [8:0] held_row;
  abi2_acc32_packet_t held_packet;
  abi2_engine_completion_t held_completion;
  act8_t [3:0] held_branch0, held_branch1, held_branch2;

  typedef struct packed {
    abi2_buffer_e buffer_sel;
    logic [3:0] lanes;
    logic [12:0] address;
    integer owner;
  } request_ref_t;
  request_ref_t requests [0:MAX_TRACE-1];
  abi2_acc32_packet_t packets [0:MAX_TRACE-1];
  logic [3:0][7:0] branches0 [0:MAX_TRACE-1];
  logic [3:0][7:0] branches1 [0:MAX_TRACE-1];
  logic [3:0][7:0] branches2 [0:MAX_TRACE-1];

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
    .spad_rd_rsp_bounds_error_i(sbounds_error)
  );
  assign wready = !wp && !wrsp && (no_backpressure || cycle % 4 == 0);
  assign sready = !sp && !srsp && (no_backpressure || cycle % 5 == 1);
  assign packet_ready = !hold_packet && (no_backpressure || cycle % 4 == 2);

  task automatic check(input logic ok, input string message);
    if (ok !== 1'b1) begin
      failures = failures + 1;
      $display("FAIL job=%0d request=%0d packet=%0d %s @%0t",
               jobs, req_seen, packet_seen, message, $time);
      if (failures >= 20) $fatal(1, "AGU regression failure limit");
    end
  endtask

  function automatic integer a8(input abi2_buffer_e buffer_sel,
                                  input integer lane, input integer address);
    // Every bank/address/buffer/job affects the value.  This is a memory
    // image function, not an expected-address function.
    a8 = (seed + int'(buffer_sel)*43 + lane*61 + address*29 + address/7) % 256 - 128;
  endfunction
  function automatic integer w8(input integer address);
    w8 = (seed*3 + address*73 + address/11) % 256 - 128;
  endfunction

  task automatic append_request(input abi2_buffer_e buffer_sel,
                                input logic [3:0] lanes, inout integer address);
    begin
      if (nreq == MAX_TRACE) $fatal(1, "reference request capacity");
      check(address >= 0, "reference nonpadding address is negative");
      if (address >= ACTIVATION_ENTRIES_PER_BANK) source_wraps = source_wraps+1;
      // Direct-engine commands retain the existing final address truncation.
      // Feed the physical address back to the reference arithmetic as well:
      // using an unwrapped address for the memory-image function is incorrect.
      address = address & (ACTIVATION_ENTRIES_PER_BANK-1);
      requests[nreq].buffer_sel = buffer_sel;
      requests[nreq].lanes = lanes;
      requests[nreq].address = address;
      requests[nreq].owner = npacket;
      nreq = nreq + 1;
    end
  endtask

  task automatic build_reference;
    integer positions, groups, src_groups, pos, g, lane, channel, h, w;
    integer th, tw, ih, iw, d, ph, pw, address, wa, r, b, count;
    integer sums [0:3];
    logic [3:0] mask;
    abi2_buffer_e buffer_sel;
    begin
      nreq = 0; npacket = 0;
      positions = int'(active.descriptor.width)*int'(active.descriptor.hout);
      if (active.descriptor.opcode == ABI2_OPCODE_AVGPOOL_H)
        positions = int'(active.descriptor.width);
      if (active.descriptor.opcode == ABI2_OPCODE_GAP_W) positions = 1;
      groups = (int'(active.descriptor.cout)+3)/4;
      src_groups = (int'(active.descriptor.cin)+3)/4;
      d = 1 << active.descriptor.dilation_log2;
      ph = active.descriptor.pad_mode == ABI2_PAD_MODE_SAME_ZERO ?
           d*(int'(active.descriptor.kernel_h)-1)/2 : 0;
      pw = active.descriptor.pad_mode != ABI2_PAD_MODE_VALID ?
           d*(int'(active.descriptor.kernel_w)-1)/2 : 0;
      for (pos = 0; pos < positions; pos = pos + 1)
        for (g = 0; g < groups; g = g + 1) begin
          if (npacket == MAX_TRACE) $fatal(1, "reference packet capacity");
          h = pos % int'(active.descriptor.hout);
          w = pos / int'(active.descriptor.hout);
          if (active.descriptor.opcode == ABI2_OPCODE_AVGPOOL_H) begin
            h = 0; w = pos;
          end
          if (active.descriptor.opcode == ABI2_OPCODE_GAP_W) begin h = 0; w = 0; end
          mask = 0;
          for (lane = 0; lane < 4; lane = lane + 1) begin
            sums[lane] = 0;
            if (g*4+lane < int'(active.descriptor.cout)) mask[lane] = 1;
          end
          packets[npacket] = '0;
          branches0[npacket] = '0; branches1[npacket] = '0; branches2[npacket] = '0;
          case (active.descriptor.opcode)
            ABI2_OPCODE_DWCONV:
              for (th = 0; th < int'(active.descriptor.kernel_h); th = th + 1)
                for (tw = 0; tw < int'(active.descriptor.kernel_w); tw = tw + 1) begin
                  ih = h*(active.descriptor.stride_h_2 ? 2 : 1)+th*d-ph;
                  iw = w*(active.descriptor.stride_w_2 ? 2 : 1)+tw*d-pw;
                  if (ih >= 0 && ih < int'(active.descriptor.hin) &&
                      iw >= 0 && iw < int'(active.descriptor.width)) begin
                    address = int'(active.descriptor.src_base)+
                              (iw*int'(active.descriptor.hin)+ih)*src_groups+g;
                    append_request(active.descriptor.src_sel, mask, address);
                    wa = int'(active.descriptor.weight_base)+
                         (th*int'(active.descriptor.kernel_w)+tw)*
                         int'(active.descriptor.cin)+g*4;
                    count = 0;
                    for (lane = 0; lane < 4; lane = lane + 1)
                      if (mask[lane]) begin
                        sums[lane] = sums[lane]+a8(active.descriptor.src_sel,lane,address)*w8(wa+lane);
                        count = count+1;
                      end
                    if (wa/16 != (wa+count-1)/16) crossed_windows = crossed_windows+1;
                  end else padding_taps = padding_taps+1;
                end
            ABI2_OPCODE_AVGPOOL_H, ABI2_OPCODE_GAP_W: begin
              count = active.descriptor.opcode == ABI2_OPCODE_AVGPOOL_H ?
                      int'(active.descriptor.hin) : int'(active.descriptor.width);
              // Legacy direct-engine behavior: zero reduction dimension is
              // accepted and retires after the 7-bit iteration count wraps.
              // Keep this compatibility oracle explicit, not DUT-state based.
              if (count == 0) count = 128;
              for (r = 0; r < count; r = r + 1) begin
                address = int'(active.descriptor.src_base)+r*src_groups+g;
                if (active.descriptor.opcode == ABI2_OPCODE_AVGPOOL_H)
                  address = address+w*int'(active.descriptor.hin)*src_groups;
                append_request(active.descriptor.src_sel, mask, address);
                for (lane = 0; lane < 4; lane = lane + 1)
                  if (mask[lane]) sums[lane] = sums[lane]+a8(active.descriptor.src_sel,lane,address);
              end
            end
            ABI2_OPCODE_RESADD:
              for (b = 0; b < (active.descriptor.has_shortcut ? 3 : 2); b = b + 1) begin
                buffer_sel = b == 0 ? active.descriptor.aux_sel :
                             b == 1 ? active.descriptor.src_sel : ABI2_BUFFER_ACT_SRC;
                address = int'(active.descriptor.src_base)+(b == 0 ? w : pos)*groups+g;
                append_request(buffer_sel, mask, address);
                for (lane = 0; lane < 4; lane = lane + 1)
                  if (mask[lane]) case (b)
                    0: branches0[npacket][lane] = a8(buffer_sel,lane,address);
                    1: branches1[npacket][lane] = a8(buffer_sel,lane,address);
                    2: branches2[npacket][lane] = a8(buffer_sel,lane,address);
                  endcase
              end
          endcase
          packets[npacket].job_id = active.job_id;
          packets[npacket].op_tag = active.op_tag;
          packets[npacket].descriptor_index = active.descriptor_index;
          packets[npacket].lane_valid = mask;
          packets[npacket].h = h;
          packets[npacket].last_elem = pos == positions-1 && g == groups-1;
          if (int'(active.descriptor.dst_base)+pos*groups+g >= ACTIVATION_ENTRIES_PER_BANK)
            destination_wraps = destination_wraps+1;
          for (lane = 0; lane < 4; lane = lane + 1)
            if (mask[lane]) begin
              channel = g*4+lane;
              packets[npacket].lane_data[lane] = sums[lane];
              packets[npacket].oc[lane] = channel;
              packets[npacket].dst_addr[lane] = int'(active.descriptor.dst_base)+pos*groups+g;
              if (active.descriptor.fuse_ssn)
                packets[npacket].param_index[lane] = int'(active.descriptor.param_base)+1+
                    ((h*SSN_GROUP_COUNT)/int'(active.descriptor.hout))*int'(active.descriptor.cout)+channel;
              else packets[npacket].param_index[lane] = int'(active.descriptor.param_base)+1+
                    (active.descriptor.opcode == ABI2_OPCODE_DWCONV ? channel : 0);
            end
          npacket = npacket+1;
        end
    end
  endtask

  // Memory transactions are captured at acceptance and survive a flush.
  // Drivers change only on negedges; monitors sample pre-NBA at posedges.
  always @(posedge clk_i) begin : memory_and_monitor
    integer lane, byte_index;
    if (!rst_ni) begin
      cycle <= 0; wp <= 0; sp <= 0; wrsp <= 0; srsp <= 0;
      wd <= 0; sd <= 0; wdata <= 0; sdata <= 0; rmask <= 0;
      sbounds_error <= 0; pending_fault <= 0;
      s_stalled = 0; p_stalled = 0; c_stalled = 0; w_stalled = 0;
    end else begin
      cycle <= cycle+1;
      if (completion_valid && completion_edge < 0) completion_edge = cycle;
      if (wrsp && wrsp_ready) begin wrsp <= 0; wrsp_seen = wrsp_seen+1; end
      if (srsp && srsp_ready) begin
        srsp <= 0; sbounds_error <= 0; srsp_seen = srsp_seen+1;
        if (pending_fault != 0) fault_rsp_seen = fault_rsp_seen+1;
      end
      if (fault_mode != 0) begin
        check(!packet_valid, "faulting first packet was exposed");
        if (srsp_seen >= 2) check(!sreq && !wreq, "request exposed after fault response");
      end
      if (wreq && wready) begin
        check(active.descriptor.opcode == ABI2_OPCODE_DWCONV, "non-DW weight request");
        check(int'(wrow) == int'(active.descriptor.weight_base)/16+wreq_seen, "weight row order");
        wreq_seen = wreq_seen+1;
        wp <= 1; pending_row <= wrow; wd <= wdelay;
      end
      if (wp && !wrsp) begin
        if (wd > 0) wd <= wd-1;
        else begin
          wp <= 0; wrsp <= 1;
          for (byte_index = 0; byte_index < 16; byte_index = byte_index+1)
            wdata[byte_index*8 +: 8] <= w8(int'(pending_row)*16+byte_index);
        end
      end
      if (sreq && sready) begin
        check(!aborting, "request emitted after abort");
        check(req_seen < nreq, "unexpected extra SPAD request");
        if (req_seen < nreq) begin
          check(sbuf === requests[req_seen].buffer_sel && smask === requests[req_seen].lanes,
                "SPAD buffer/lane order");
          check(packet_seen == requests[req_seen].owner, "SPAD request crossed packet boundary");
          for (lane = 0; lane < 4; lane = lane+1)
            if (smask[lane]) check(saddr[lane] === requests[req_seen].address,
                $sformatf("SPAD lane=%0d actual=%0d expected=%0d", lane, saddr[lane], requests[req_seen].address));
        end
        if (first_req_edge < 0) first_req_edge = cycle;
        req_seen = req_seen+1; req_total = req_total+1;
        sp <= 1; pending_buffer <= sbuf; pending_mask <= smask; pending_addr <= saddr; sd <= sdelay;
        // Inject only on the second accepted public SPAD transaction. Capture
        // the mode with that transaction so delay/stall timing cannot move it.
        pending_fault <= req_seen == 2 ? fault_mode : 0;
      end
      if (sp && !srsp) begin
        if (sd > 0) sd <= sd-1;
        else begin
          sp <= 0; srsp <= 1; rmask <= pending_mask; sdata <= 32'h80808080;
          sbounds_error <= pending_fault == 1;
          if (pending_fault == 2)
            rmask <= pending_mask & (pending_mask-4'b0001);
          for (lane = 0; lane < 4; lane = lane+1)
            if (pending_mask[lane]) sdata[lane] <= a8(pending_buffer,lane,int'(pending_addr[lane]));
        end
      end
      if (flush_i) begin
        s_stalled = 0; p_stalled = 0; c_stalled = 0; w_stalled = 0;
      end else begin
        if (s_stalled) check(sreq && sbuf === held_buffer && smask === held_mask && saddr === held_addr,
                             "SPAD valid/payload changed while stalled");
        if (w_stalled) check(wreq && wrow === held_row, "weight request changed while stalled");
        if (p_stalled) check(packet_valid && packet === held_packet && branch0 === held_branch0 &&
                             branch1 === held_branch1 && branch2 === held_branch2,
                             "packet/branch metadata changed while stalled");
        if (c_stalled) check(completion_valid && completion === held_completion,
                             "completion changed while stalled");
        s_stalled = sreq && !sready; w_stalled = wreq && !wready;
        p_stalled = packet_valid && !packet_ready; c_stalled = completion_valid && !completion_ready;
        if (s_stalled) request_stalls = request_stalls+1;
        if (p_stalled) packet_stalls = packet_stalls+1;
        if (c_stalled) completion_stalls = completion_stalls+1;
        held_buffer = sbuf; held_mask = smask; held_addr = saddr; held_row = wrow;
        held_packet = packet; held_branch0 = branch0; held_branch1 = branch1; held_branch2 = branch2;
        held_completion = completion;
        if (aborting) check(!packet_valid && !completion_valid, "aborted job exposed output");
        if (packet_valid && packet_ready) begin
          last_packet_edge = cycle;
          check(packet_seen < npacket, "unexpected extra packet");
          if (packet_seen < npacket) begin
            check(packet === packets[packet_seen], "packet numeric/address/identity/last mismatch");
            check(branch0 === branches0[packet_seen] && branch1 === branches1[packet_seen] &&
                  branch2 === branches2[packet_seen], "RESADD branch mismatch");
          end
          for (lane = 0; lane < 4; lane = lane+1)
            if (packet.lane_valid[lane]) values_seen = values_seen+1;
          packet_seen = packet_seen+1; packet_total = packet_total+1;
        end
      end
    end
  end

  task automatic wait_idle;
    integer guard;
    begin
      guard = 0;
      while (!cmd_ready && guard < 200000) begin @(negedge clk_i); guard = guard+1; end
      if (!cmd_ready) $fatal(1, "AGU idle watchdog");
      check(!wp && !sp && !wrsp && !srsp, "cmd_ready before drain completed");
    end
  endtask
  task automatic launch(input abi2_op_command_t command);
    begin
      wait_idle(); @(negedge clk_i);
      jobs = jobs+1; active = command; seed = 17+jobs*19;
      active.job_id = 16'h6000+jobs; active.op_tag = jobs%69; active.descriptor_index = jobs%69;
      req_seen = 0; packet_seen = 0; values_seen = 0; wreq_seen = 0; wrsp_seen = 0; srsp_seen = 0;
      fault_rsp_seen = 0;
      first_req_edge = -1; completion_edge = -1; last_packet_edge = -1;
      aborting = 0; completion_ready = 0;
      build_reference(); cmd = active; cmd_valid = 1;
      @(posedge clk_i); check(cmd_ready, "launch did not handshake"); cmd_edge = cycle;
      @(negedge clk_i); cmd_valid = 0;
    end
  endtask
  task automatic run_good(input abi2_op_command_t command);
    integer guard, rows;
    begin
      hold_packet = 0; launch(command); guard = 0;
      while (!completion_valid && guard < 2000000) begin @(negedge clk_i); guard = guard+1; end
      if (!completion_valid) $fatal(1, "AGU completion watchdog job=%0d", jobs);
      check(completion.error_class == ABI2_RUNTIME_ERROR_NONE && completion.error_detail == 0,
            "unexpected completion error");
      check(completion.job_id === active.job_id && completion.op_tag === active.op_tag &&
            completion.descriptor_index === active.descriptor_index, "completion identity");
      check(req_seen == nreq && packet_seen == npacket, "request/packet conservation");
      check(values_seen == int'(active.descriptor.expected_output_count) &&
            completion.produced_count == values_seen, "produced count conservation");
      rows = active.descriptor.opcode == ABI2_OPCODE_DWCONV ?
             (int'(active.descriptor.weight_end)+15)/16-int'(active.descriptor.weight_base)/16 : 0;
      check(wreq_seen == rows && wrsp_seen == rows && srsp_seen == req_seen, "memory transaction conservation");
      completed_cycles = completed_cycles+cycle-cmd_edge;
      if (first_req_edge >= 0) first_req_latency_total = first_req_latency_total+first_req_edge-cmd_edge;
      repeat (3) @(negedge clk_i);
      // Both endpoints are pre-NBA posedge samples of public interface events.
      last_good_cycles = completion_edge-cmd_edge;
      last_packet_cycles = last_packet_edge-cmd_edge;
      completion_ready = 1; @(negedge clk_i); wait_idle(); good_jobs = good_jobs+1;
    end
  endtask

  // Fail the second response after the first response has already advanced
  // the recurrence. All scenarios would need a third request to finish their
  // first packet, so neither partial retirement nor speculative issue is legal.
  // Mode 1 is the public bounds-error pin; mode 2 removes one active RSP lane.
  task automatic run_spad_fault(input abi2_op_command_t command, input integer mode);
    integer guard, rows;
    abi2_engine_completion_t expected_error;
    begin
      hold_packet = 0; fault_mode = mode; wdelay = 1; sdelay = 4;
      launch(command); guard = 0;
      check(nreq >= 3 && requests[0].owner == 0 && requests[1].owner == 0 &&
            requests[2].owner == 0, "fault scenario does not exercise a pending successor");
      while (!completion_valid && guard < 200000) begin @(negedge clk_i); guard = guard+1; end
      if (!completion_valid) $fatal(1, "AGU SPAD fault watchdog job=%0d", jobs);
      expected_error = '0;
      expected_error.job_id = active.job_id;
      expected_error.op_tag = active.op_tag;
      expected_error.descriptor_index = active.descriptor_index;
      expected_error.error_class = ABI2_RUNTIME_ERROR_NFU;
      expected_error.error_detail = 8'h23;
      check(completion === expected_error, "SPAD error completion/detail/identity/count mismatch");
      check(req_seen == 2 && srsp_seen == 2 && fault_rsp_seen == 1,
            "SPAD error transaction conservation");
      check(packet_seen == 0 && values_seen == 0, "SPAD error retired partial output");
      rows = active.descriptor.opcode == ABI2_OPCODE_DWCONV ?
             (int'(active.descriptor.weight_end)+15)/16-int'(active.descriptor.weight_base)/16 : 0;
      check(wreq_seen == rows && wrsp_seen == rows && !wp && !sp && !wrsp && !srsp,
            "SPAD error left an outstanding memory transaction");
      repeat (8) begin
        @(negedge clk_i);
        check(completion_valid && completion === expected_error && !cmd_ready &&
              !packet_valid && !sreq && !wreq && req_seen == 2 && srsp_seen == 2,
              "error completion hold leaked a request/output");
      end
      completion_ready = 1; @(negedge clk_i); wait_idle();
      repeat (5) begin
        @(negedge clk_i);
        check(cmd_ready && !completion_valid && !packet_valid && !sreq && !wreq &&
              req_seen == 2 && srsp_seen == 2 && !wp && !sp && !wrsp && !srsp,
              "error retirement left stale request/output state");
      end
      fault_jobs = fault_jobs+1;
      $display("AGU_SPAD_FAULT opcode=%0d mode=%0d second_response_error=23 requests=%0d responses=%0d packets=%0d",
               int'(command.descriptor.opcode), mode, req_seen, srsp_seen, packet_seen);
      fault_mode = 0; sdelay = 2;
      run_good(command);
    end
  endtask

  // Protocol remains the same in both implementations: memory responds two
  // sampled edges after request acceptance when its configured delay is zero.
  // Completion READY is held low until after its first VALID sample; this
  // reporting interval excludes the later acknowledgement delay.
  task automatic run_metric(input string label, input abi2_op_command_t command);
    begin
      no_backpressure = 1; wdelay = 0; sdelay = 0;
      run_good(command);
      $display("AGU_METRIC %s cmd_to_first_spad=%0d cmd_to_last_packet=%0d cmd_to_completion_valid=%0d requests=%0d packets=%0d",
               label, first_req_edge < 0 ? -1 : first_req_edge-cmd_edge,
               last_packet_cycles, last_good_cycles, nreq, npacket);
      no_backpressure = 0; wdelay = 1; sdelay = 2;
    end
  endtask

  // Public-handshake-relative cancellation, not a private FSM-state sweep.
  // anchor 0 = command acceptance, 1 = final preload response, 2 = first
  // SPAD response.  Delays cover setup, coordinates, products, sums, both
  // cache rows, and delayed/outstanding SPAD responses without encoding them.
  task automatic run_abort(input abi2_op_command_t command,
                           input integer anchor, input integer offset);
    integer rows, guard;
    begin
      hold_packet = 1; sdelay = 12; launch(command); guard = 0;
      rows = (int'(command.descriptor.weight_end)+15)/16-int'(command.descriptor.weight_base)/16;
      if (anchor != 0) begin
        while (((anchor == 1 && wrsp_seen != rows) || (anchor == 2 && srsp_seen == 0)) &&
               guard < 200000) begin @(negedge clk_i); guard = guard+1; end
        if (guard == 200000) $fatal(1, "AGU abort anchor watchdog");
      end
      repeat (offset) @(negedge clk_i);
      flush_i = 1;
      @(posedge clk_i);
      check(!sreq && !wreq && !packet_valid && !completion_valid && !cmd_ready,
            "flush did not mask architectural outputs");
      @(negedge clk_i); flush_i = 0; aborting = 1;
      wait_idle();
      check(packet_seen == 0 && values_seen == 0 && !completion_valid,
            "canceled command retired data/completion");
      repeat (3) @(negedge clk_i);
      aborting = 0; hold_packet = 0; sdelay = 2; abort_jobs = abort_jobs+1;
      run_good(command);
    end
  endtask

  task automatic make_dw(input integer kh, input integer kw, input integer log_d,
                         input abi2_pad_e pad, input integer sh, input integer sw,
                         input integer channels, output abi2_op_command_t command);
    integer d, height;
    begin
      command = '0; d = 1 << log_d;
      height = pad == ABI2_PAD_MODE_SAME_ZERO ? 3 : (kh-1)*d+3;
      command.descriptor.engine = ABI2_ENGINE_NFU;
      command.descriptor.opcode = ABI2_OPCODE_DWCONV;
      command.descriptor.kernel_h = kh; command.descriptor.kernel_w = kw;
      command.descriptor.kernel_h_code = abi2_kernel_code_e'((kh-1)/2);
      command.descriptor.kernel_w_code = abi2_kernel_code_e'((kw-1)/2);
      command.descriptor.dilation_log2 = log_d; command.descriptor.pad_mode = pad;
      command.descriptor.stride_h_2 = sh != 0; command.descriptor.stride_w_2 = sw != 0;
      command.descriptor.cin = channels; command.descriptor.cout = channels;
      command.descriptor.width = (kw-1)*d+3; command.descriptor.hin = height;
      command.descriptor.hout = sh == 0 ? 3 : 2;
      command.descriptor.src_base = 37; command.descriptor.dst_base = 901;
      command.descriptor.src_sel = ABI2_BUFFER_ACT_SRC; command.descriptor.dst_sel = ABI2_BUFFER_ACT_DST;
      command.descriptor.param_base = 9; command.descriptor.weight_base = 271;
      command.descriptor.weight_end = 271+kh*kw*channels;
      command.descriptor.expected_output_count = int'(command.descriptor.width)*
          int'(command.descriptor.hout)*channels;
    end
  endtask

  initial begin : tests
    abi2_op_command_t command;
    integer k, ld, pm, sh, sw, channels, i, anchor, shortcut, mode;
    cmd_valid = 0; cmd = '0; active = '0; completion_ready = 0; hold_packet = 0;
    aborting = 0; no_backpressure = 0; wdelay = 1; sdelay = 2; seed = 0;
    completion_edge = -1; last_packet_edge = -1;
    fault_mode = 0; fault_rsp_seen = 0;
    nreq = 0; npacket = 0; req_seen = 0; packet_seen = 0; values_seen = 0;
    wreq_seen = 0; wrsp_seen = 0; srsp_seen = 0; first_req_edge = -1;
    repeat (4) @(negedge clk_i); rst_ni = 1; repeat (2) @(negedge clk_i);
    for (k = 1; k <= 5; k = k+2)
      for (ld = 0; ld <= 3; ld = ld+1)
        for (pm = 0; pm < 3; pm = pm+1)
          for (sh = 0; sh < 2; sh = sh+1)
            for (sw = 0; sw < 2; sw = sw+1) begin
              channels = 5+((ld+pm+sh+sw)%3);
              make_dw(k,k,ld,abi2_pad_e'(pm),sh,sw,channels,command);
              command.descriptor.fuse_ssn = (pm == 1);
              command.descriptor.src_sel = sw == 0 ? ABI2_BUFFER_ACT_SRC : ABI2_BUFFER_ACT_DST;
              wdelay = pm; sdelay = ld;
              run_good(command);
            end
    $display("AGU Cartesian sweep: 144 kernel/dilation/pad/stride commands checked");
    // Rectangular taps distinguish tap_h*kernel_w from a square-kernel shortcut.
    make_dw(1,5,3,ABI2_PAD_MODE_SAME_ZERO,0,0,31,command); run_good(command);
    make_dw(5,1,3,ABI2_PAD_MODE_VALID_H_SAME_W,1,0,32,command); run_good(command);
    make_dw(3,5,1,ABI2_PAD_MODE_SAME_ZERO,1,0,1,command); run_good(command);
    // Maximum weight image, nonzero high source bits, and exact final SPAD entry.
    make_dw(5,5,0,ABI2_PAD_MODE_VALID_H_SAME_W,0,0,32,command);
    command.descriptor.src_base = ACTIVATION_ENTRIES_PER_BANK-
        int'(command.descriptor.width)*int'(command.descriptor.hin)*8;
    command.descriptor.weight_base = WEIGHT_BYTES-800;
    command.descriptor.weight_end = WEIGHT_BYTES;
    run_good(command);
    // Reductions at their largest supported dimension and both RESADD shapes.
    make_dw(1,1,0,ABI2_PAD_MODE_VALID,0,0,31,command);
    command.descriptor.opcode = ABI2_OPCODE_AVGPOOL_H;
    command.descriptor.hin = DESC_HIN_MAX; command.descriptor.hout = 1;
    command.descriptor.expected_output_count = int'(command.descriptor.width)*31;
    command.descriptor.src_base = ACTIVATION_ENTRIES_PER_BANK-3*DESC_HIN_MAX*8;
    run_good(command);
    command.descriptor.opcode = ABI2_OPCODE_GAP_W;
    command.descriptor.hin = 1; command.descriptor.width = DESC_WIDTH_MAX;
    command.descriptor.expected_output_count = 31;
    command.descriptor.src_base = ACTIVATION_ENTRIES_PER_BANK-DESC_WIDTH_MAX*8;
    run_good(command);
    for (shortcut = 0; shortcut < 2; shortcut = shortcut+1) begin
      make_dw(1,1,0,ABI2_PAD_MODE_VALID,0,0,7,command);
      command.descriptor.opcode = ABI2_OPCODE_RESADD;
      command.descriptor.src_sel = ABI2_BUFFER_ACT_DST;
      command.descriptor.aux_sel = shortcut == 0 ? ABI2_BUFFER_F1_P0 : ABI2_BUFFER_F1_P1;
      command.descriptor.has_shortcut = shortcut != 0;
      run_good(command);
    end
    // Locally accepted direct-NFU commands intentionally bypass descriptor
    // validation. Preserve Cin-based source strides, Cout-based destination
    // strides and final 13-bit wrapping rather than assuming Cin == Cout or
    // a validated footprint. These are compatibility cases, not ABI examples.
    make_dw(3,5,2,ABI2_PAD_MODE_SAME_ZERO,1,1,7,command);
    command.descriptor.cout = 5;
    command.descriptor.expected_output_count = int'(command.descriptor.width)*
        int'(command.descriptor.hout)*5;
    command.descriptor.src_base = ACTIVATION_ENTRIES_PER_BANK-3;
    command.descriptor.dst_base = ACTIVATION_ENTRIES_PER_BANK-2;
    run_good(command);
    make_dw(3,1,0,ABI2_PAD_MODE_VALID,0,0,5,command);
    command.descriptor.cout = 3;
    command.descriptor.expected_output_count = int'(command.descriptor.width)*
        int'(command.descriptor.hout)*3;
    command.descriptor.src_base = ACTIVATION_ENTRIES_PER_BANK-1;
    command.descriptor.dst_base = ACTIVATION_ENTRIES_PER_BANK-1;
    run_good(command);
    make_dw(1,1,0,ABI2_PAD_MODE_VALID,0,0,1,command);
    command.descriptor.opcode = ABI2_OPCODE_AVGPOOL_H;
    command.descriptor.cout = 7; command.descriptor.hin = 5; command.descriptor.hout = 1;
    command.descriptor.expected_output_count = int'(command.descriptor.width)*7;
    command.descriptor.src_base = ACTIVATION_ENTRIES_PER_BANK-2;
    command.descriptor.dst_base = ACTIVATION_ENTRIES_PER_BANK-1;
    run_good(command);
    command.descriptor.opcode = ABI2_OPCODE_GAP_W;
    command.descriptor.width = 17; command.descriptor.expected_output_count = 7;
    run_good(command);
    // Zero dimensions are rejected by the descriptor path, but the local
    // NFU boundary historically executes 128 iterations before retirement.
    command.descriptor.width = 0;
    run_good(command);
    command.descriptor.opcode = ABI2_OPCODE_AVGPOOL_H;
    command.descriptor.width = 3; command.descriptor.hin = 0;
    command.descriptor.expected_output_count = 3*7;
    run_good(command);
    // A zero source group stride is locally accepted for a non-DW command;
    // every reduction then reuses exactly one physical entry per channel group.
    command.descriptor.opcode = ABI2_OPCODE_GAP_W;
    command.descriptor.width = 17; command.descriptor.hin = 1;
    command.descriptor.expected_output_count = 7;
    command.descriptor.cin = 0;
    run_good(command);
    command.descriptor.opcode = ABI2_OPCODE_RESADD;
    command.descriptor.cin = 31; command.descriptor.cout = 5;
    command.descriptor.width = 3; command.descriptor.hin = 2; command.descriptor.hout = 2;
    command.descriptor.expected_output_count = 3*2*5;
    command.descriptor.src_sel = ABI2_BUFFER_ACT_DST;
    command.descriptor.aux_sel = ABI2_BUFFER_F1_P0;
    for (shortcut = 0; shortcut < 2; shortcut = shortcut+1) begin
      command.descriptor.has_shortcut = shortcut != 0;
      run_good(command);
    end
    $display("AGU direct-engine compatibility: source_wraps=%0d destination_wraps=%0d",
             source_wraps, destination_wraps);

    // Fixed-memory-latency, unstalled acceptance/packet measurements allow
    // stage 2A/2B cycle comparisons without phase-dependent periodic stalls.
    make_dw(1,1,0,ABI2_PAD_MODE_VALID,0,0,5,command);
    run_metric("DW_K1_CONTROL",command);
    make_dw(3,3,0,ABI2_PAD_MODE_VALID,0,0,5,command);
    run_metric("DW_K3_VALID",command);
    make_dw(5,5,2,ABI2_PAD_MODE_SAME_ZERO,0,0,5,command);
    run_metric("DW_K5_D4_PAD",command);
    make_dw(1,1,0,ABI2_PAD_MODE_VALID,0,0,5,command);
    command.descriptor.opcode = ABI2_OPCODE_AVGPOOL_H;
    command.descriptor.hin = 7; command.descriptor.hout = 1;
    command.descriptor.expected_output_count = int'(command.descriptor.width)*5;
    run_metric("AVG_H7",command);
    command.descriptor.opcode = ABI2_OPCODE_GAP_W;
    command.descriptor.width = 17; command.descriptor.expected_output_count = 5;
    run_metric("GAP_W17",command);
    command.descriptor.opcode = ABI2_OPCODE_RESADD;
    command.descriptor.width = 3; command.descriptor.hout = 2;
    command.descriptor.expected_output_count = 3*2*5;
    command.descriptor.aux_sel = ABI2_BUFFER_F1_P1;
    command.descriptor.has_shortcut = 0;
    run_metric("RESADD_B2",command);
    command.descriptor.has_shortcut = 1;
    run_metric("RESADD_B3",command);
    // First four weights cross a physical row; K3 gives a next tap after the
    // first response. Each canceled job is replayed without resetting DUT.
    make_dw(3,1,0,ABI2_PAD_MODE_VALID,0,0,5,command);
    for (anchor = 0; anchor < 3; anchor = anchor+1)
      for (i = 0; i <= 12; i = i+1) run_abort(command,anchor,i);
    // Non-DW command-level preparation and inter-request stages also cancel.
    command.descriptor.opcode = ABI2_OPCODE_AVGPOOL_H;
    command.descriptor.hout = 1;
    command.descriptor.expected_output_count = int'(command.descriptor.width)*5;
    for (i = 0; i <= 8; i = i+1) begin
      run_abort(command,0,i); run_abort(command,2,i);
    end
    command.descriptor.opcode = ABI2_OPCODE_RESADD;
    command.descriptor.aux_sel = ABI2_BUFFER_F1_P1;
    command.descriptor.has_shortcut = 1;
    for (i = 0; i <= 8; i = i+1) begin
      run_abort(command,0,i); run_abort(command,2,i);
    end
    // Reject speculative successors following bounds or missing-lane errors;
    // replay every faulting command successfully without a DUT reset.
    for (i = 0; i < 4; i = i+1) begin
      make_dw(3,1,0,ABI2_PAD_MODE_VALID,0,0,5,command);
      if (i == 1) begin
        command.descriptor.opcode = ABI2_OPCODE_AVGPOOL_H;
        command.descriptor.hout = 1;
        command.descriptor.expected_output_count = int'(command.descriptor.width)*5;
      end else if (i == 2) begin
        command.descriptor.opcode = ABI2_OPCODE_GAP_W;
        command.descriptor.width = 5; command.descriptor.hout = 1;
        command.descriptor.expected_output_count = 5;
      end else if (i == 3) begin
        command.descriptor.opcode = ABI2_OPCODE_RESADD;
        command.descriptor.aux_sel = ABI2_BUFFER_F1_P1;
        command.descriptor.has_shortcut = 1;
      end
      for (mode = 1; mode <= 2; mode = mode+1) run_spad_fault(command,mode);
    end
    check(request_stalls > 0 && packet_stalls > 0 && completion_stalls > 0,
          "producer backpressure coverage");
    check(padding_taps > 0 && crossed_windows > 0, "padding and cross-row coverage");
    check(source_wraps > 0 && destination_wraps > 0, "final 13-bit address wrap coverage");
    check(fault_jobs == 8, "second-response SPAD error/replay coverage");
    if (failures != 0) $fatal(1, "abi2_nfu_agu_pipeline_tb FAIL count=%0d", failures);
    $display("abi2_nfu_agu_pipeline_tb PASS good=%0d aborted=%0d faults=%0d requests=%0d packets=%0d padding=%0d crossings=%0d cycles=%0d first_req_latency_sum=%0d",
             good_jobs, abort_jobs, fault_jobs, req_total, packet_total, padding_taps, crossed_windows,
             completed_cycles, first_req_latency_total);
    $finish;
  end
  initial begin #1000000000; $fatal(1, "AGU regression global watchdog"); end
endmodule
