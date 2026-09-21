`timescale 1ns/1ps

// Public-interface regression for the NFU SSN index pipeline. Reference
// tensors/packets are constructed before launch; no DUT helper/private state
// is used. Direct-engine cases are compatibility checks, not legal-ABI claims.
module abi2_nfu_ssn_index_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;
  localparam integer MAX_TRACE = 8192;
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
  logic sreq, sready, srsp, srsp_ready;
  abi2_buffer_e sbuf;
  logic [3:0] smask, rmask;
  logic [3:0][12:0] saddr;
  logic [3:0][7:0] sdata;
  integer cycle = 0, failures = 0, jobs = 0, good_jobs = 0, abort_jobs = 0;
  integer seed, nreq, npacket, req_seen, packet_seen, values_seen;
  integer wreq_seen, wrsp_seen, srsp_seen, req_total = 0, packet_total = 0;
  integer group_hits [0:4];
  integer index_wraps = 0, inactive_lanes = 0, request_stalls = 0, packet_stalls = 0;
  integer completion_stalls = 0, padding_packets = 0, cmd_edge, first_req_edge;
  integer first_packet_edge, last_packet_edge, completion_edge;
  integer wdelay, sdelay, wd, sd;
  logic wp, sp, aborting, hold_packet, no_backpressure;
  logic [8:0] pending_row;
  abi2_buffer_e pending_buffer;
  logic [3:0] pending_mask;
  logic [3:0][12:0] pending_addr;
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
    .spad_rd_rsp_bounds_error_i(1'b0)
  );
  assign wready = !wp && !wrsp && (no_backpressure || cycle % 4 == 0);
  assign sready = !sp && !srsp && (no_backpressure || cycle % 5 == 1);
  assign packet_ready = !hold_packet && (no_backpressure || cycle % 4 == 2);

  task automatic check(input logic ok, input string message);
    if (ok !== 1'b1) begin
      failures = failures+1;
      $display("FAIL SSN job=%0d req=%0d packet=%0d %s @%0t",
               jobs, req_seen, packet_seen, message, $time);
      if (failures >= 20) $fatal(1, "SSN failure limit");
    end
  endtask
  function automatic integer a8(input abi2_buffer_e buffer_sel,
                                  input integer lane, input integer address);
    a8 = (seed+int'(buffer_sel)*7+lane*13+address*11+address/7)%64-32;
  endfunction
  function automatic integer w8(input integer address);
    w8 = (seed+address*7+address/11)%17-8;
  endfunction
  function automatic integer channel_case(input integer index);
    case (index%8)
      0: channel_case = 1;
      1: channel_case = 3;
      2: channel_case = 4;
      3: channel_case = 5;
      4: channel_case = 31;
      5: channel_case = 32;
      6: channel_case = 33;
      default: channel_case = 63;
    endcase
  endfunction
  task automatic append_request(input abi2_buffer_e buffer_sel,
                                input logic [3:0] lanes, inout integer address);
    begin
      if (nreq == MAX_TRACE) $fatal(1, "SSN reference request capacity");
      address = address & 8191;
      requests[nreq].buffer_sel = buffer_sel;
      requests[nreq].lanes = lanes;
      requests[nreq].address = address;
      requests[nreq].owner = npacket;
      nreq = nreq+1;
    end
  endtask

  task automatic build_reference;
    integer positions, groups, source_groups, pos, g, lane, channel, h, w;
    integer address, r, b, count, ssn_group, parameter_index;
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
      source_groups = (int'(active.descriptor.cin)+3)/4;
      for (pos = 0; pos < positions; pos = pos+1)
        for (g = 0; g < groups; g = g+1) begin
          if (npacket == MAX_TRACE) $fatal(1, "SSN reference packet capacity");
          h = 0; w = 0;
          if (active.descriptor.opcode == ABI2_OPCODE_DWCONV ||
              active.descriptor.opcode == ABI2_OPCODE_RESADD) begin
            h = pos%int'(active.descriptor.hout);
            w = pos/int'(active.descriptor.hout);
          end else if (active.descriptor.opcode == ABI2_OPCODE_AVGPOOL_H) w = pos;
          mask = 0;
          for (lane = 0; lane < 4; lane = lane+1) begin
            sums[lane] = 0;
            if (g*4+lane < int'(active.descriptor.cout)) mask[lane] = 1;
          end
          packets[npacket] = '0;
          branches0[npacket] = '0; branches1[npacket] = '0; branches2[npacket] = '0;
          case (active.descriptor.opcode)
            ABI2_OPCODE_DWCONV: begin
              check(active.descriptor.kernel_h == 1 && active.descriptor.kernel_w == 1,
                    "SSN DW oracle requires K1");
              if (h < int'(active.descriptor.hin)) begin
                address = int'(active.descriptor.src_base)+
                          (w*int'(active.descriptor.hin)+h)*source_groups+g;
                append_request(active.descriptor.src_sel,mask,address);
                for (lane = 0; lane < 4; lane = lane+1)
                  if (mask[lane]) sums[lane] = a8(active.descriptor.src_sel,lane,address)*
                      w8(int'(active.descriptor.weight_base)+g*4+lane);
              end else padding_packets = padding_packets+1;
            end
            ABI2_OPCODE_AVGPOOL_H, ABI2_OPCODE_GAP_W: begin
              count = active.descriptor.opcode == ABI2_OPCODE_AVGPOOL_H ?
                      int'(active.descriptor.hin) : int'(active.descriptor.width);
              if (count == 0) count = 128;
              for (r = 0; r < count; r = r+1) begin
                address = int'(active.descriptor.src_base)+r*source_groups+g;
                if (active.descriptor.opcode == ABI2_OPCODE_AVGPOOL_H)
                  address = address+w*int'(active.descriptor.hin)*source_groups;
                append_request(active.descriptor.src_sel,mask,address);
                for (lane = 0; lane < 4; lane = lane+1)
                  if (mask[lane]) sums[lane] = sums[lane]+a8(active.descriptor.src_sel,lane,address);
              end
            end
            ABI2_OPCODE_RESADD:
              for (b = 0; b < (active.descriptor.has_shortcut ? 3 : 2); b = b+1) begin
                buffer_sel = b == 0 ? active.descriptor.aux_sel :
                             b == 1 ? active.descriptor.src_sel : ABI2_BUFFER_ACT_SRC;
                address = int'(active.descriptor.src_base)+(b == 0 ? w : pos)*groups+g;
                append_request(buffer_sel,mask,address);
                for (lane = 0; lane < 4; lane = lane+1)
                  if (mask[lane]) case (b)
                    0: branches0[npacket][lane] = a8(buffer_sel,lane,address);
                    1: branches1[npacket][lane] = a8(buffer_sel,lane,address);
                    2: branches2[npacket][lane] = a8(buffer_sel,lane,address);
                  endcase
              end
          endcase
          // Intentionally use mathematical integer division, not the DUT's
          // constant-threshold implementation or package helper function.
          ssn_group = 0;
          if (int'(active.descriptor.hout) != 0 && h < int'(active.descriptor.hout))
            ssn_group = (5*h)/int'(active.descriptor.hout);
          packets[npacket].job_id = active.job_id;
          packets[npacket].op_tag = active.op_tag;
          packets[npacket].descriptor_index = active.descriptor_index;
          packets[npacket].lane_valid = mask;
          packets[npacket].h = h;
          packets[npacket].last_elem = pos == positions-1 && g == groups-1;
          for (lane = 0; lane < 4; lane = lane+1) begin
            if (mask[lane]) begin
              channel = g*4+lane;
              packets[npacket].lane_data[lane] = sums[lane];
              packets[npacket].oc[lane] = channel;
              packets[npacket].dst_addr[lane] = int'(active.descriptor.dst_base)+pos*groups+g;
              parameter_index = int'(active.descriptor.param_base)+1;
              if (active.descriptor.fuse_ssn) begin
                parameter_index = parameter_index+ssn_group*int'(active.descriptor.cout)+channel;
                group_hits[ssn_group] = group_hits[ssn_group]+1;
              end else if (active.descriptor.opcode == ABI2_OPCODE_DWCONV)
                parameter_index = parameter_index+channel;
              if (parameter_index >= 2048) index_wraps = index_wraps+1;
              packets[npacket].param_index[lane] = parameter_index & 2047;
            end else inactive_lanes = inactive_lanes+1;
          end
          npacket = npacket+1;
        end
    end
  endtask

  // Commands/control are driven at negedges. Response flops are driven via
  // NBA at posedges; monitors sample pre-NBA public acceptance events.
  always @(posedge clk_i) begin : memory_and_monitor
    integer lane, byte_index;
    if (!rst_ni) begin
      cycle <= 0; wp <= 0; sp <= 0; wrsp <= 0; srsp <= 0;
      wd <= 0; sd <= 0; wdata <= 0; sdata <= 0; rmask <= 0;
      s_stalled = 0; p_stalled = 0; c_stalled = 0; w_stalled = 0;
    end else begin
      cycle <= cycle+1;
      if (completion_valid && completion_edge < 0) completion_edge = cycle;
      if (packet_valid && first_packet_edge < 0) first_packet_edge = cycle;
      if (wrsp && wrsp_ready) begin wrsp <= 0; wrsp_seen = wrsp_seen+1; end
      if (srsp && srsp_ready) begin srsp <= 0; srsp_seen = srsp_seen+1; end
      if (wreq && wready) begin
        check(active.descriptor.opcode == ABI2_OPCODE_DWCONV, "non-DW weight request");
        check(int'(wrow) == int'(active.descriptor.weight_base)/16+wreq_seen, "weight row order");
        wreq_seen = wreq_seen+1; wp <= 1; pending_row <= wrow; wd <= wdelay;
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
        check(!aborting && req_seen < nreq, "SPAD request after abort/end");
        if (req_seen < nreq) begin
          check(sbuf === requests[req_seen].buffer_sel && smask === requests[req_seen].lanes,
                "SPAD buffer/lane mismatch");
          check(packet_seen == requests[req_seen].owner, "SPAD crossed packet boundary");
          for (lane = 0; lane < 4; lane = lane+1)
            if (smask[lane]) check(saddr[lane] === requests[req_seen].address, "SPAD address mismatch");
        end
        if (first_req_edge < 0) first_req_edge = cycle;
        req_seen = req_seen+1; req_total = req_total+1;
        sp <= 1; pending_buffer <= sbuf; pending_mask <= smask; pending_addr <= saddr; sd <= sdelay;
      end
      if (sp && !srsp) begin
        if (sd > 0) sd <= sd-1;
        else begin
          sp <= 0; srsp <= 1; rmask <= pending_mask; sdata <= 32'h80808080;
          for (lane = 0; lane < 4; lane = lane+1)
            if (pending_mask[lane]) sdata[lane] <= a8(pending_buffer,lane,int'(pending_addr[lane]));
        end
      end
      if (flush_i) begin
        s_stalled = 0; p_stalled = 0; c_stalled = 0; w_stalled = 0;
      end else begin
        if (s_stalled) check(sreq && sbuf === held_buffer && smask === held_mask && saddr === held_addr,
                             "stalled SPAD valid/payload changed");
        if (w_stalled) check(wreq && wrow === held_row, "stalled weight request changed");
        if (p_stalled) check(packet_valid && packet === held_packet && branch0 === held_branch0 &&
                             branch1 === held_branch1 && branch2 === held_branch2,
                             "stalled packet/index/branch changed");
        if (c_stalled) check(completion_valid && completion === held_completion, "stalled completion changed");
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
          check(packet_seen < npacket, "extra packet");
          if (packet_seen < npacket) begin
            check(packet === packets[packet_seen],
                  $sformatf("packet numeric/identity/index mismatch h=%0d index0=%0d expected0=%0d",
                            packet.h,packet.param_index[0],packets[packet_seen].param_index[0]));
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
      if (!cmd_ready) $fatal(1, "SSN idle watchdog");
      check(!wp && !sp && !wrsp && !srsp, "cmd_ready before drain");
    end
  endtask
  task automatic launch(input abi2_op_command_t command);
    begin
      wait_idle(); @(negedge clk_i);
      jobs = jobs+1; active = command; seed = 13+jobs*11;
      active.job_id = 16'h7100+jobs; active.op_tag = jobs%69; active.descriptor_index = (jobs*3)%69;
      req_seen = 0; packet_seen = 0; values_seen = 0; wreq_seen = 0; wrsp_seen = 0; srsp_seen = 0;
      first_req_edge = -1; first_packet_edge = -1; last_packet_edge = -1; completion_edge = -1;
      aborting = 0; completion_ready = 0;
      build_reference(); cmd = active; cmd_valid = 1;
      @(posedge clk_i); check(cmd_ready, "command did not handshake"); cmd_edge = cycle;
      @(negedge clk_i); cmd_valid = 0;
    end
  endtask
  task automatic run_good(input abi2_op_command_t command);
    integer guard, rows;
    begin
      hold_packet = 0; launch(command); guard = 0;
      while (!completion_valid && guard < 200000) begin @(negedge clk_i); guard = guard+1; end
      if (!completion_valid) $fatal(1, "SSN completion watchdog job=%0d",jobs);
      check(completion.error_class == ABI2_RUNTIME_ERROR_NONE && completion.error_detail == 0,
            "completion error");
      check(completion.job_id === active.job_id && completion.op_tag === active.op_tag &&
            completion.descriptor_index === active.descriptor_index, "completion identity");
      check(req_seen == nreq && packet_seen == npacket, "request/packet conservation");
      check(values_seen == int'(active.descriptor.expected_output_count) &&
            completion.produced_count == values_seen, "produced count conservation");
      rows = active.descriptor.opcode == ABI2_OPCODE_DWCONV ?
             (int'(active.descriptor.weight_end)+15)/16-int'(active.descriptor.weight_base)/16 : 0;
      check(wreq_seen == rows && wrsp_seen == rows && srsp_seen == req_seen, "memory conservation");
      repeat (4) @(negedge clk_i);
      completion_ready = 1; @(negedge clk_i); wait_idle(); good_jobs = good_jobs+1;
    end
  endtask
  task automatic run_metric(input string label, input abi2_op_command_t command);
    begin
      no_backpressure = 1; wdelay = 0; sdelay = 0;
      run_good(command);
      $display("SSN_METRIC %s first_spad=%0d first_packet_valid=%0d last_packet=%0d completion_valid=%0d requests=%0d packets=%0d",
               label,first_req_edge < 0 ? -1 : first_req_edge-cmd_edge,
               first_packet_edge-cmd_edge,last_packet_edge-cmd_edge,completion_edge-cmd_edge,nreq,npacket);
      no_backpressure = 0; wdelay = 1; sdelay = 2;
    end
  endtask
  task automatic make_dw(input integer height, input integer channels,
                         input integer base, input logic fused,
                         output abi2_op_command_t command);
    begin
      command = '0;
      command.descriptor.engine = ABI2_ENGINE_NFU;
      command.descriptor.opcode = ABI2_OPCODE_DWCONV;
      command.descriptor.kernel_h = 1; command.descriptor.kernel_w = 1;
      command.descriptor.kernel_h_code = ABI2_KERNEL_CODE_K1;
      command.descriptor.kernel_w_code = ABI2_KERNEL_CODE_K1;
      command.descriptor.pad_mode = ABI2_PAD_MODE_VALID;
      command.descriptor.cin = channels; command.descriptor.cout = channels;
      command.descriptor.width = 1; command.descriptor.hin = height; command.descriptor.hout = height;
      command.descriptor.src_base = 37; command.descriptor.dst_base = 8179;
      command.descriptor.src_sel = ABI2_BUFFER_ACT_DST; command.descriptor.dst_sel = ABI2_BUFFER_ACT_SRC;
      command.descriptor.aux_sel = ABI2_BUFFER_F1_P1;
      command.descriptor.param_base = base; command.descriptor.fuse_ssn = fused;
      command.descriptor.weight_base = 271; command.descriptor.weight_end = 271+channels;
      command.descriptor.expected_output_count = height*channels;
    end
  endtask
  // Flush anchors: command, first SPAD response, final weight response. The
  // preload anchor covers metadata preparation even when memory stalls move
  // it beyond the command-relative sweep.
  // The next job changes base, Hout and Cout together, with no intervening reset.
  task automatic run_abort(input abi2_op_command_t command,
                           input integer anchor, input integer offset);
    abi2_op_command_t replay;
    integer guard, rows;
    begin
      hold_packet = 1; sdelay = 7; launch(command); guard = 0;
      rows = (int'(command.descriptor.weight_end)+15)/16-int'(command.descriptor.weight_base)/16;
      if (anchor != 0) begin
        while (((anchor == 1 && srsp_seen == 0) || (anchor == 2 && wrsp_seen != rows)) &&
               guard < 200000) begin @(negedge clk_i); guard = guard+1; end
        if (guard == 200000) $fatal(1, "SSN abort anchor watchdog");
      end
      repeat (offset) @(negedge clk_i);
      flush_i = 1;
      @(posedge clk_i);
      check(!sreq && !wreq && !packet_valid && !completion_valid && !cmd_ready, "flush output mask");
      @(negedge clk_i); flush_i = 0; aborting = 1;
      wait_idle();
      check(packet_seen == 0 && values_seen == 0 && !completion_valid, "aborted command retired output");
      make_dw(offset%2 == 0 ? 13 : 3,offset%2 == 0 ? 31 : 1,
              offset%2 == 0 ? 2046 : 0,1'b1,replay);
      abort_jobs = abort_jobs+1; aborting = 0; hold_packet = 0; sdelay = 2;
      run_good(replay);
    end
  endtask

  initial begin : tests
    abi2_op_command_t command;
    integer height, base_case, channels, base, i, fused, anchor;
    cmd_valid = 0; cmd = '0; active = '0; completion_ready = 0; hold_packet = 0;
    aborting = 0; no_backpressure = 0; wdelay = 1; sdelay = 2; seed = 0;
    nreq = 0; npacket = 0; req_seen = 0; packet_seen = 0; values_seen = 0;
    wreq_seen = 0; wrsp_seen = 0; srsp_seen = 0;
    first_req_edge = -1; first_packet_edge = -1; last_packet_edge = -1; completion_edge = -1;
    for (i = 0; i < 5; i = i+1) group_hits[i] = 0;
    repeat (4) @(negedge clk_i); rst_ni = 1; repeat (2) @(negedge clk_i);
    // Every representable positive 6-bit Hout and every h in [0,Hout).
    // Rotate all 8 Cout shapes across four bases to bound simulation work.
    for (height = 1; height <= 63; height = height+1)
      for (base_case = 0; base_case < 4; base_case = base_case+1) begin
        channels = channel_case(height+base_case*3);
        case (base_case)
          0: base = 0;
          1: base = 2047-5*channels;
          2: base = 2046;
          default: base = 2047;
        endcase
        make_dw(height,channels,base,1'b1,command);
        wdelay = base_case%2; sdelay = height%3;
        run_good(command);
      end
    $display("SSN sweep: 252 commands, Hout=1..63, Cout=1/3/4/5/31/32/33/63, four base classes");
    for (i = 0; i < 8; i = i+1) begin
      make_dw(7,channel_case(i),2047,1'b0,command); run_good(command);
    end
    // fuse_ssn has priority over the scalar parameter path for non-DW ops.
    // Hout=0 on local AVG/GAP commands must select group zero, not stale state.
    for (fused = 0; fused < 2; fused = fused+1) begin
      for (i = 0; i < 4; i = i+1) begin
        make_dw(3,5,2046,fused != 0,command);
        command.descriptor.opcode = i < 2 ? ABI2_OPCODE_AVGPOOL_H : ABI2_OPCODE_GAP_W;
        command.descriptor.width = 3; command.descriptor.hout = i%2;
        command.descriptor.expected_output_count = i < 2 ? 15 : 5;
        run_good(command);
      end
      make_dw(7,33,2047,fused != 0,command);
      command.descriptor.opcode = ABI2_OPCODE_RESADD;
      command.descriptor.width = 2; command.descriptor.expected_output_count = 2*7*33;
      command.descriptor.has_shortcut = 1; run_good(command);
    end
    make_dw(1,1,2047,1'b1,command); run_metric("DW_MIN",command);
    make_dw(7,5,2046,1'b1,command); run_metric("DW_H7_C5",command);
    make_dw(5,5,2047,1'b1,command);
    command.descriptor.hin = 0; run_metric("DW_K1_ALL_PADDING",command);
    make_dw(7,5,2046,1'b1,command);
    command.descriptor.opcode = ABI2_OPCODE_RESADD;
    command.descriptor.has_shortcut = 1; run_metric("RESADD_H7_C5",command);
    make_dw(7,5,2046,1'b1,command);
    command.descriptor.opcode = ABI2_OPCODE_AVGPOOL_H;
    command.descriptor.hout = 0; command.descriptor.expected_output_count = 5;
    run_metric("AVG_H7_HOUT0",command);
    command.descriptor.opcode = ABI2_OPCODE_GAP_W; command.descriptor.width = 13;
    run_metric("GAP_W13_HOUT0",command);
    make_dw(7,5,2047,1'b1,command);
    for (anchor = 0; anchor < 3; anchor = anchor+1)
      for (i = 0; i <= 12; i = i+1) run_abort(command,anchor,i);
    command.descriptor.hin = 0;
    for (i = 0; i <= 12; i = i+1) begin
      run_abort(command,0,i); run_abort(command,2,i);
    end
    for (i = 0; i < 5; i = i+1) check(group_hits[i] > 0, "missing SSN group coverage");
    check(index_wraps > 0 && inactive_lanes > 0 && padding_packets > 0,
          "missing index wrap/inactive/padding coverage");
    check(request_stalls > 0 && packet_stalls > 0 && completion_stalls > 0,
          "missing public interface stall coverage");
    check(good_jobs == 341 && abort_jobs == 65, "SSN job coverage count");
    if (failures != 0) $fatal(1,"abi2_nfu_ssn_index_tb FAIL count=%0d",failures);
    $display("abi2_nfu_ssn_index_tb PASS good=%0d aborted=%0d requests=%0d packets=%0d index_wraps=%0d inactive=%0d padding_packets=%0d groups=%0d/%0d/%0d/%0d/%0d",
             good_jobs,abort_jobs,req_total,packet_total,index_wraps,inactive_lanes,padding_packets,
             group_hits[0],group_hits[1],group_hits[2],group_hits[3],group_hits[4]);
    $finish;
  end
  initial begin #1000000000; $fatal(1,"SSN global watchdog"); end
endmodule
