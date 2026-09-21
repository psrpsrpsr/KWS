`timescale 1ns/1ps

// Public-interface regression for the NFU's physical-row weight cache.
// No cache names, state encodings, hierarchy probes, or UVM dependencies.
// Compile with the same packages/NFU source as abi2_nfu_engine_tb and select
// abi2_nfu_weight_cache_tb as the simulation top.
module abi2_nfu_weight_cache_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  logic clk_i = 1'b0;
  logic rst_ni = 1'b0;
  logic flush_i = 1'b0;
  always #5 clk_i = ~clk_i;

  logic cmd_valid, cmd_ready;
  abi2_op_command_t cmd, active_cmd;
  logic packet_valid, packet_ready, completion_valid, completion_ready, busy;
  abi2_acc32_packet_t packet;
  abi2_engine_completion_t completion;
  act8_t [3:0] branch0, branch1, branch2;
  logic weight_req_valid, weight_req_ready, weight_rsp_valid, weight_rsp_ready;
  logic [8:0] weight_req_row;
  logic [127:0] weight_rsp_data;
  logic weight_rsp_error;
  logic spad_req_valid, spad_req_ready, spad_rsp_valid, spad_rsp_ready;
  abi2_buffer_e spad_req_buffer;
  logic [3:0] spad_req_lanes, spad_rsp_lanes;
  logic [3:0][12:0] spad_req_addr;
  logic [3:0][7:0] spad_rsp_data;
  logic spad_rsp_error;

  logic [7:0] weight_mem [0:WEIGHT_BYTES-1];
  logic [7:0] spad_mem [0:3][0:3][0:ACTIVATION_ENTRIES_PER_BANK-1];
  integer cycle_q;
  integer failures = 0;
  integer case_id = 0;
  integer completed_cases = 0;
  integer accepted_packets, accepted_values, accepted_last, weight_requests;
  integer weight_responses;
  integer weight_stalls = 0, spad_stalls = 0, packet_stalls = 0;
  integer completion_stalls = 0, cross_row_windows = 0;
  integer max_rows_seen = 0;
  logic forbid_output;
  logic block_weight, block_spad, block_packet, block_completion;
  integer weight_delay_cfg, spad_delay_cfg;
  logic weight_error_cfg, spad_error_cfg, spad_missing_lane_cfg;
  logic weight_pending_q, spad_pending_q;
  logic [8:0] weight_pending_row_q;
  abi2_buffer_e spad_pending_buffer_q;
  logic [3:0] spad_pending_lanes_q;
  logic [3:0][12:0] spad_pending_addr_q;
  integer weight_delay_q, spad_delay_q;

  logic packet_stall_q, weight_stall_q, spad_stall_q, completion_stall_q;
  abi2_acc32_packet_t packet_hold_q;
  abi2_engine_completion_t completion_hold_q;
  act8_t [3:0] branch0_hold_q, branch1_hold_q, branch2_hold_q;
  logic [8:0] weight_row_hold_q;
  abi2_buffer_e spad_buffer_hold_q;
  logic [3:0] spad_lanes_hold_q;
  logic [3:0][12:0] spad_addr_hold_q;

  abi2_nfu_engine dut (
    .clk_i(clk_i), .rst_ni(rst_ni), .flush_i(flush_i),
    .hard_flush_i(1'b0),
    .cmd_valid_i(cmd_valid), .cmd_ready_o(cmd_ready), .cmd_i(cmd),
    .packet_valid_o(packet_valid), .packet_ready_i(packet_ready),
    .packet_o(packet), .resadd_branch0_o(branch0),
    .resadd_branch1_o(branch1), .resadd_branch2_o(branch2),
    .completion_valid_o(completion_valid),
    .completion_ready_i(completion_ready), .completion_o(completion),
    .busy_o(busy), .weight_req_valid_o(weight_req_valid),
    .weight_req_ready_i(weight_req_ready), .weight_req_row_o(weight_req_row),
    .weight_rsp_valid_i(weight_rsp_valid), .weight_rsp_ready_o(weight_rsp_ready),
    .weight_rsp_data_i(weight_rsp_data), .weight_rsp_error_i(weight_rsp_error),
    .spad_rd_req_valid_o(spad_req_valid), .spad_rd_req_ready_i(spad_req_ready),
    .spad_rd_buffer_o(spad_req_buffer), .spad_rd_lane_valid_o(spad_req_lanes),
    .spad_rd_addr_o(spad_req_addr), .spad_rd_rsp_valid_i(spad_rsp_valid),
    .spad_rd_rsp_ready_o(spad_rsp_ready),
    .spad_rd_rsp_lane_valid_i(spad_rsp_lanes),
    .spad_rd_rsp_data_i(spad_rsp_data),
    .spad_rd_rsp_bounds_error_i(spad_rsp_error)
  );

  assign weight_req_ready = !block_weight && !weight_pending_q &&
                            !weight_rsp_valid && (cycle_q % 4 == 0);
  assign spad_req_ready = !block_spad && !spad_pending_q &&
                          !spad_rsp_valid && (cycle_q % 4 == 1);
  assign packet_ready = !block_packet && (cycle_q % 4 == 2);
  assign completion_ready = !block_completion;

  task automatic check(input logic condition, input string message);
    if (condition !== 1'b1) begin
      failures = failures + 1;
      $display("FAIL case=%0d: %s @%0t", case_id, message, $time);
      if (failures >= 40) $fatal(1, "too many failures");
    end
  endtask

  // The external memories continue responding through flush.  Responses are
  // captured transactions, not a combinational view of the live request.
  always @(posedge clk_i or negedge rst_ni) begin : p_memory
    integer b, lane;
    if (!rst_ni) begin
      cycle_q <= 0;
      weight_pending_q <= 0;
      weight_pending_row_q <= 0;
      weight_delay_q <= 0;
      weight_rsp_valid <= 0;
      weight_rsp_data <= 0;
      weight_rsp_error <= 0;
      spad_pending_q <= 0;
      spad_pending_buffer_q <= ABI2_BUFFER_ACT_SRC;
      spad_pending_lanes_q <= 0;
      spad_pending_addr_q <= 0;
      spad_delay_q <= 0;
      spad_rsp_valid <= 0;
      spad_rsp_lanes <= 0;
      spad_rsp_data <= 0;
      spad_rsp_error <= 0;
    end else begin
      cycle_q <= cycle_q + 1;
      if (weight_rsp_valid && weight_rsp_ready) begin
        weight_rsp_valid <= 0;
        weight_responses = weight_responses + 1;
      end
      if (weight_req_valid && weight_req_ready) begin
        check(active_cmd.descriptor.opcode == ABI2_OPCODE_DWCONV,
              "non-DW command issued a weight read");
        check(int'(weight_req_row) ==
              int'(active_cmd.descriptor.weight_base)/16 + weight_requests,
              "weight preload must read consecutive physical rows once");
        check(int'(weight_req_row)*16 < int'(active_cmd.descriptor.weight_end),
              "weight preload read a row after exclusive weight_end");
        weight_requests = weight_requests + 1;
        weight_pending_q <= 1;
        weight_pending_row_q <= weight_req_row;
        weight_delay_q <= weight_delay_cfg;
      end
      if (weight_pending_q && !weight_rsp_valid) begin
        if (weight_delay_q == 0) begin
          weight_pending_q <= 0;
          weight_rsp_valid <= 1;
          weight_rsp_error <= weight_error_cfg;
          for (b = 0; b < 16; b = b + 1)
            weight_rsp_data[b*8 +: 8] <=
                weight_mem[int'(weight_pending_row_q)*16+b];
        end else weight_delay_q <= weight_delay_q - 1;
      end
      if (spad_rsp_valid && spad_rsp_ready) spad_rsp_valid <= 0;
      if (spad_req_valid && spad_req_ready) begin
        spad_pending_q <= 1;
        spad_pending_buffer_q <= spad_req_buffer;
        spad_pending_lanes_q <= spad_req_lanes;
        spad_pending_addr_q <= spad_req_addr;
        spad_delay_q <= spad_delay_cfg;
      end
      if (spad_pending_q && !spad_rsp_valid) begin
        if (spad_delay_q == 0) begin
          spad_pending_q <= 0;
          spad_rsp_valid <= 1;
          spad_rsp_lanes <= spad_missing_lane_cfg ? 4'b0000 :
                            spad_pending_lanes_q;
          spad_rsp_error <= spad_error_cfg;
          // Inactive response bytes are poison, not convenient zeroes.
          spad_rsp_data <= 32'h80808080;
          for (lane = 0; lane < 4; lane = lane + 1)
            if (spad_pending_lanes_q[lane])
              spad_rsp_data[lane] <=
                  spad_mem[int'(spad_pending_buffer_q)][lane]
                          [spad_pending_addr_q[lane]];
        end else spad_delay_q <= spad_delay_q - 1;
      end
    end
  end

  function automatic integer signed sample_a8(
    input abi2_buffer_e buffer, input integer channel,
    input integer h, input integer w, input integer height,
    input integer channels, input integer base
  );
    integer address;
    begin
      address = base + (w*height+h)*((channels+3)/4) + channel/4;
      sample_a8 = $signed(spad_mem[int'(buffer)][channel%4][address]);
    end
  endfunction

  // Reference iterates logical (tap_h,tap_w,channel) and indexes the original
  // byte-addressed weight image.  It does not reproduce the cache row/shift
  // algorithm, nor derive results from DUT requests.
  function automatic integer signed reference_acc(
    input integer channel, input integer position
  );
    integer th, tw, h, w, ih, iw, dilation, ph, pw, address;
    integer signed sum;
    begin
      sum = 0;
      h = position % int'(active_cmd.descriptor.hout);
      w = position / int'(active_cmd.descriptor.hout);
      dilation = 1 << active_cmd.descriptor.dilation_log2;
      ph = 0;
      pw = 0;
      if (active_cmd.descriptor.pad_mode == ABI2_PAD_MODE_SAME_ZERO)
        ph = dilation*(int'(active_cmd.descriptor.kernel_h)-1)/2;
      if (active_cmd.descriptor.pad_mode != ABI2_PAD_MODE_VALID)
        pw = dilation*(int'(active_cmd.descriptor.kernel_w)-1)/2;
      case (active_cmd.descriptor.opcode)
        ABI2_OPCODE_DWCONV: begin
          for (th = 0; th < int'(active_cmd.descriptor.kernel_h); th = th + 1)
            for (tw = 0; tw < int'(active_cmd.descriptor.kernel_w); tw = tw + 1) begin
              ih = h*(active_cmd.descriptor.stride_h_2 ? 2 : 1)+th*dilation-ph;
              iw = w*(active_cmd.descriptor.stride_w_2 ? 2 : 1)+tw*dilation-pw;
              if (ih >= 0 && ih < int'(active_cmd.descriptor.hin) &&
                  iw >= 0 && iw < int'(active_cmd.descriptor.width)) begin
                address = int'(active_cmd.descriptor.weight_base) +
                    (th*int'(active_cmd.descriptor.kernel_w)+tw)*
                    int'(active_cmd.descriptor.cin)+channel;
                sum = sum + sample_a8(active_cmd.descriptor.src_sel,
                    channel, ih, iw, int'(active_cmd.descriptor.hin),
                    int'(active_cmd.descriptor.cin),
                    int'(active_cmd.descriptor.src_base)) *
                    $signed(weight_mem[address]);
              end
            end
        end
        ABI2_OPCODE_AVGPOOL_H: begin
          for (ih = 0; ih < int'(active_cmd.descriptor.hin); ih = ih + 1)
            sum = sum + sample_a8(active_cmd.descriptor.src_sel, channel,
                ih, position, int'(active_cmd.descriptor.hin),
                int'(active_cmd.descriptor.cin),
                int'(active_cmd.descriptor.src_base));
        end
        ABI2_OPCODE_GAP_W: begin
          for (iw = 0; iw < int'(active_cmd.descriptor.width); iw = iw + 1)
            sum = sum + sample_a8(active_cmd.descriptor.src_sel, channel,
                0, iw, 1, int'(active_cmd.descriptor.cin),
                int'(active_cmd.descriptor.src_base));
        end
        default: sum = 0;
      endcase
      reference_acc = sum;
    end
  endfunction

  always @(posedge clk_i) begin : p_monitor
    integer lane, groups, group_index, position, c, positions, expected;
    integer out_h, out_w, parameter_index;
    logic [3:0] mask;
    if (!rst_ni || flush_i) begin
      packet_stall_q = 0;
      weight_stall_q = 0;
      spad_stall_q = 0;
      completion_stall_q = 0;
    end else begin
      if (packet_stall_q) begin
        check(packet_valid && packet === packet_hold_q,
              "packet changed/dropped under backpressure");
        check(branch0 === branch0_hold_q && branch1 === branch1_hold_q &&
              branch2 === branch2_hold_q, "branch sideband changed while stalled");
      end
      if (weight_stall_q)
        check(weight_req_valid && weight_req_row === weight_row_hold_q,
              "weight request changed/dropped under backpressure");
      if (spad_stall_q)
        check(spad_req_valid && spad_req_buffer === spad_buffer_hold_q &&
              spad_req_lanes === spad_lanes_hold_q &&
              spad_req_addr === spad_addr_hold_q,
              "SPAD request changed/dropped under backpressure");
      if (completion_stall_q)
        check(completion_valid && completion === completion_hold_q,
              "completion changed/dropped under backpressure");
      packet_stall_q = packet_valid && !packet_ready;
      weight_stall_q = weight_req_valid && !weight_req_ready;
      spad_stall_q = spad_req_valid && !spad_req_ready;
      completion_stall_q = completion_valid && !completion_ready;
      if (packet_stall_q) packet_stalls = packet_stalls + 1;
      if (weight_stall_q) weight_stalls = weight_stalls + 1;
      if (spad_stall_q) spad_stalls = spad_stalls + 1;
      if (completion_stall_q) completion_stalls = completion_stalls + 1;
      packet_hold_q = packet;
      branch0_hold_q = branch0;
      branch1_hold_q = branch1;
      branch2_hold_q = branch2;
      weight_row_hold_q = weight_req_row;
      spad_buffer_hold_q = spad_req_buffer;
      spad_lanes_hold_q = spad_req_lanes;
      spad_addr_hold_q = spad_req_addr;
      completion_hold_q = completion;

      if (forbid_output) check(!packet_valid, "faulted/aborted job exposed packet");
      if (packet_valid && packet_ready) begin
        groups = (int'(active_cmd.descriptor.cout)+3)/4;
        group_index = accepted_packets % groups;
        position = accepted_packets / groups;
        positions = int'(active_cmd.descriptor.width)*int'(active_cmd.descriptor.hout);
        if (active_cmd.descriptor.opcode == ABI2_OPCODE_AVGPOOL_H)
          positions = int'(active_cmd.descriptor.width);
        if (active_cmd.descriptor.opcode == ABI2_OPCODE_GAP_W) positions = 1;
        out_h = position % int'(active_cmd.descriptor.hout);
        out_w = position / int'(active_cmd.descriptor.hout);
        mask = 0;
        for (lane = 0; lane < 4; lane = lane + 1)
          if (group_index*4+lane < int'(active_cmd.descriptor.cout)) mask[lane] = 1;
        check(packet.job_id === active_cmd.job_id &&
              packet.op_tag === active_cmd.op_tag &&
              packet.descriptor_index === active_cmd.descriptor_index,
              "packet command identity");
        check(packet.lane_valid === mask, "packet lane mask/order");
        check(packet.last_elem === (accepted_packets+1 == positions*groups),
              "last_elem must mark exactly the final packet");
        check(int'(packet.h) == out_h, "packet height coordinate");
        if (packet.last_elem) accepted_last = accepted_last + 1;
        for (lane = 0; lane < 4; lane = lane + 1) begin
          c = group_index*4+lane;
          if (mask[lane]) begin
            expected = reference_acc(c, position);
            check($signed(packet.lane_data[lane]) == expected,
                  $sformatf("ACC32 c=%0d pos=%0d got=%0d expected=%0d",
                            c, position, $signed(packet.lane_data[lane]), expected));
            check(int'(packet.oc[lane]) == c, "packet channel number");
            check(int'(packet.dst_addr[lane]) ==
                  int'(active_cmd.descriptor.dst_base)+position*groups+group_index,
                  "packet WHC/C4 destination");
            if (active_cmd.descriptor.fuse_ssn)
              parameter_index = int'(active_cmd.descriptor.param_base)+1+
                  ((out_h*SSN_GROUP_COUNT)/int'(active_cmd.descriptor.hout))*
                  int'(active_cmd.descriptor.cout)+c;
            else if (active_cmd.descriptor.opcode == ABI2_OPCODE_DWCONV)
              parameter_index = int'(active_cmd.descriptor.param_base)+1+c;
            else parameter_index = int'(active_cmd.descriptor.param_base)+1;
            check(int'(packet.param_index[lane]) == parameter_index,
                  "packet parameter record mapping");
            if (active_cmd.descriptor.opcode == ABI2_OPCODE_RESADD) begin
              check($signed(branch0[lane]) == sample_a8(
                    active_cmd.descriptor.aux_sel, c, 0, out_w, 1,
                    int'(active_cmd.descriptor.cout),
                    int'(active_cmd.descriptor.src_base)), "RESADD branch0");
              check($signed(branch1[lane]) == sample_a8(
                    active_cmd.descriptor.src_sel, c, out_h, out_w,
                    int'(active_cmd.descriptor.hout), int'(active_cmd.descriptor.cout),
                    int'(active_cmd.descriptor.src_base)), "RESADD branch1");
              if (active_cmd.descriptor.has_shortcut)
                check($signed(branch2[lane]) == sample_a8(ABI2_BUFFER_ACT_SRC,
                      c, out_h, out_w, int'(active_cmd.descriptor.hout),
                      int'(active_cmd.descriptor.cout),
                      int'(active_cmd.descriptor.src_base)), "RESADD branch2");
              else check(branch2[lane] == 0, "RESADD absent shortcut");
            end else check(branch0[lane] == 0 && branch1[lane] == 0 &&
                           branch2[lane] == 0, "non-RESADD branch sideband");
            accepted_values = accepted_values + 1;
          end else begin
            check(packet.lane_data[lane] === 32'd0 && packet.oc[lane] == 0 &&
                  packet.dst_addr[lane] == 0 && packet.param_index[lane] == 0,
                  "inactive lane must have zero packet fields");
            check(branch0[lane] == 0 && branch1[lane] == 0 &&
                  branch2[lane] == 0, "inactive lane branch poison escaped");
          end
        end
        accepted_packets = accepted_packets + 1;
      end
    end
  end

  task automatic idle;
    integer guard;
    begin
      guard = 0;
      while (!cmd_ready && guard < 100000) begin
        @(negedge clk_i);
        guard = guard + 1;
      end
      if (guard == 100000) $fatal(1, "case=%0d idle watchdog", case_id);
      check(!weight_pending_q && !weight_rsp_valid &&
            !spad_pending_q && !spad_rsp_valid,
            "cmd_ready advertised before stale response was drained");
    end
  endtask

  task automatic launch(input abi2_op_command_t command);
    integer guard;
    begin
      idle();
      @(negedge clk_i);
      case_id = case_id + 1;
      active_cmd = command;
      active_cmd.job_id = 16'h4000 + case_id;
      active_cmd.op_tag = case_id % 69;
      active_cmd.descriptor_index = case_id % 69;
      cmd = active_cmd;
      accepted_packets = 0;
      accepted_values = 0;
      accepted_last = 0;
      weight_requests = 0;
      weight_responses = 0;
      block_completion = 1;
      cmd_valid = 1;
      guard = 0;
      do begin
        @(posedge clk_i);
        guard = guard + 1;
        if (guard == 10000) $fatal(1, "command handshake watchdog");
      end while (!cmd_ready);
      @(negedge clk_i);
      cmd_valid = 0;
    end
  endtask

  task automatic finish_command(input logic [7:0] expected_detail);
    integer guard, rows;
    begin
      guard = 0;
      while (!completion_valid && guard < 100000) begin
        @(negedge clk_i);
        guard = guard + 1;
      end
      if (guard == 100000) $fatal(1, "case=%0d completion watchdog", case_id);
      check(completion.job_id === active_cmd.job_id &&
            completion.op_tag === active_cmd.op_tag &&
            completion.descriptor_index === active_cmd.descriptor_index,
            "completion command identity");
      check(completion.error_class == (expected_detail == 0 ?
            ABI2_RUNTIME_ERROR_NONE : ABI2_RUNTIME_ERROR_NFU),
            "completion error class");
      check(completion.error_detail === expected_detail, "completion detail");
      if (expected_detail == 0) begin
        check(accepted_values == int'(active_cmd.descriptor.expected_output_count),
              "accepted value count");
        check(completion.produced_count == accepted_values, "completion value count");
        check(accepted_last == 1, "exactly one last packet");
        rows = (int'(active_cmd.descriptor.weight_end)+15)/16 -
               int'(active_cmd.descriptor.weight_base)/16;
        if (active_cmd.descriptor.opcode != ABI2_OPCODE_DWCONV) rows = 0;
        check(weight_requests == rows, "exact physical preload row count");
        if (rows > max_rows_seen) max_rows_seen = rows;
      end else check(accepted_values == 0 && accepted_packets == 0 &&
                     completion.produced_count == 0,
                     "early fault must not produce architectural data");
      // Deterministically test completion stability, not statistical coverage.
      repeat (3) @(negedge clk_i);
      block_completion = 0;
      @(negedge clk_i);
      idle();
      completed_cases = completed_cases + 1;
    end
  endtask

  task automatic fill_tensor(
    input abi2_buffer_e buffer, input integer base, input integer width,
    input integer height, input integer channels, input integer seed
  );
    integer w, h, c, address;
    begin
      for (w = 0; w < width; w = w + 1)
        for (h = 0; h < height; h = h + 1)
          for (c = 0; c < channels; c = c + 1) begin
            address = base+(w*height+h)*((channels+3)/4)+c/4;
            spad_mem[int'(buffer)][c%4][address] =
                ((seed+w*41+h*67+c*29)%256)-128;
          end
    end
  endtask

  task automatic prepare_dw(
    input integer channels, input integer base, input integer kh,
    input integer kw, input integer width, input integer hin,
    input integer hout, input abi2_pad_e pad, input integer seed,
    output abi2_op_command_t command
  );
    integer count, b, t, g, first_byte, last_byte, last_channel;
    begin
      command = '0;
      command.descriptor.opcode = ABI2_OPCODE_DWCONV;
      command.descriptor.engine = ABI2_ENGINE_NFU;
      command.descriptor.pad_mode = pad;
      command.descriptor.kernel_h_code = abi2_kernel_code_e'((kh-1)/2);
      command.descriptor.kernel_w_code = abi2_kernel_code_e'((kw-1)/2);
      command.descriptor.kernel_h = kh;
      command.descriptor.kernel_w = kw;
      command.descriptor.cin = channels;
      command.descriptor.cout = channels;
      command.descriptor.width = width;
      command.descriptor.hin = hin;
      command.descriptor.hout = hout;
      command.descriptor.src_sel = ABI2_BUFFER_ACT_SRC;
      command.descriptor.dst_sel = ABI2_BUFFER_ACT_DST;
      command.descriptor.src_base = 64;
      command.descriptor.dst_base = 512;
      command.descriptor.param_base = 7;
      command.descriptor.weight_base = base;
      count = kh*kw*channels;
      command.descriptor.weight_end = base+count;
      command.descriptor.expected_output_count = width*hout*channels;
      // Fill complete fetched rows with poison, then replace only the legal
      // byte span.  A bad base/last-row/tail selection corrupts the reference.
      for (b = (base/16)*16; b < ((base+count+15)/16)*16; b = b + 1)
        weight_mem[b] = (b%2 == 0) ? 8'h80 : 8'h7f;
      for (b = 0; b < count; b = b + 1)
        weight_mem[base+b] = ((seed+b*73+(b/channels)*11)%256)-128;
      fill_tensor(ABI2_BUFFER_ACT_SRC, 64, width, hin, channels, seed+31);
      for (t = 0; t < kh*kw; t = t + 1)
        for (g = 0; g < (channels+3)/4; g = g + 1) begin
          last_channel = (g*4+3 < channels) ? g*4+3 : channels-1;
          first_byte = base+t*channels+g*4;
          last_byte = base+t*channels+last_channel;
          if (first_byte/16 != last_byte/16)
            cross_row_windows = cross_row_windows + 1;
        end
    end
  endtask

  task automatic run_good(input abi2_op_command_t command);
    begin
      forbid_output = 0;
      launch(command);
      finish_command(0);
    end
  endtask

  // phase 0: request held unaccepted; 1: accepted, delayed response;
  // phase 2: response already valid on the flush edge.
  task automatic run_flush(
    input abi2_op_command_t command, input logic use_weight, input integer phase
  );
    integer guard;
    logic reached;
    begin
      forbid_output = 1;
      weight_delay_cfg = use_weight ? 8 : 0;
      spad_delay_cfg = use_weight ? 0 : 8;
      block_weight = use_weight && phase == 0;
      block_spad = !use_weight && phase == 0;
      launch(command);
      guard = 0;
      reached = 0;
      while (!reached && guard < 100000) begin
        @(negedge clk_i);
        if (use_weight) begin
          case (phase)
            0: reached = weight_req_valid && !weight_req_ready;
            1: reached = weight_pending_q && !weight_rsp_valid;
            default: reached = weight_rsp_valid;
          endcase
        end else begin
          case (phase)
            0: reached = spad_req_valid && !spad_req_ready;
            1: reached = spad_pending_q && !spad_rsp_valid;
            default: reached = spad_rsp_valid;
          endcase
        end
        guard = guard + 1;
      end
      if (!reached) $fatal(1, "flush phase watchdog");
      flush_i = 1;
      @(posedge clk_i);
      #1;
      check(!packet_valid && !completion_valid && !cmd_ready,
            "flush must mask architectural valid/ready outputs");
      if (phase == 1) check(busy, "outstanding response requires drain state");
      @(negedge clk_i);
      flush_i = 0;
      block_weight = 0;
      block_spad = 0;
      guard = 0;
      while (!cmd_ready && guard < 100000) begin
        check(!packet_valid && !completion_valid,
              "aborted command emitted output during response drain");
        @(negedge clk_i);
        guard = guard + 1;
      end
      idle();
      check(!completion_valid && accepted_packets == 0,
            "flush emitted completion/packet");
      weight_delay_cfg = 0;
      spad_delay_cfg = 0;
      completed_cases = completed_cases + 1;
    end
  endtask

  // Locate the last preload response through public handshakes, then cancel
  // on each of the next five boundaries.  For base=15/Cin=5 the first tap's
  // active four-byte window straddles rows: offsets 0..4 exercise element
  // setup, tap setup, both synchronous cache-response boundaries, and the
  // following SPAD-request boundary without referencing any FSM encoding.
  task automatic run_flush_after_preload(
    input abi2_op_command_t command, input integer offset
  );
    integer rows, guard;
    begin
      forbid_output = 1;
      weight_delay_cfg = 0;
      spad_delay_cfg = 8;
      rows = (int'(command.descriptor.weight_end)+15)/16 -
             int'(command.descriptor.weight_base)/16;
      launch(command);
      guard = 0;
      // This negedge is immediately after the final response handshake.
      while (weight_responses != rows && guard < 100000) begin
        @(negedge clk_i);
        guard = guard + 1;
      end
      if (guard == 100000) $fatal(1, "post-preload flush handshake watchdog");
      check(weight_requests == rows && !weight_rsp_valid && !weight_pending_q,
            "last preload response was not completely consumed");
      repeat (offset) @(negedge clk_i);
      flush_i = 1;
      @(posedge clk_i);
      #1;
      check(!packet_valid && !completion_valid && !cmd_ready,
            "post-preload flush must suppress architectural output");
      @(negedge clk_i);
      flush_i = 0;
      guard = 0;
      while (!cmd_ready && guard < 100000) begin
        check(!packet_valid && !completion_valid,
              "post-preload canceled job exposed output during drain");
        @(negedge clk_i);
        guard = guard + 1;
      end
      idle();
      check(!completion_valid && accepted_values == 0 && accepted_packets == 0,
            "post-preload canceled job emitted a completion or packet");
      spad_delay_cfg = 0;
      completed_cases = completed_cases + 1;
    end
  endtask

  initial begin : p_test
    abi2_op_command_t command;
    integer offset, channels, seed, phase, shortcut;
    cmd_valid = 0;
    cmd = '0;
    active_cmd = '0;
    accepted_packets = 0;
    accepted_values = 0;
    accepted_last = 0;
    weight_requests = 0;
    weight_responses = 0;
    forbid_output = 0;
    block_weight = 0;
    block_spad = 0;
    block_packet = 0;
    block_completion = 1;
    weight_delay_cfg = 0;
    spad_delay_cfg = 0;
    weight_error_cfg = 0;
    spad_error_cfg = 0;
    spad_missing_lane_cfg = 0;
    repeat (4) @(negedge clk_i);
    rst_ni = 1;
    repeat (2) @(negedge clk_i);

    // Full Cartesian sweep includes ABI-aligned bases 0/4/8/12, arbitrary
    // accepted low bits, C=5/6, all partial lane masks, and 16-byte crossings.
    // No reset between jobs: stale row data must never substitute new data.
    for (offset = 0; offset < 16; offset = offset + 1)
      for (channels = 1; channels <= 32; channels = channels + 1) begin
        prepare_dw(channels, 256+offset, 3, 1, 1, 3, 1,
                   ABI2_PAD_MODE_VALID, offset*17+channels, command);
        weight_delay_cfg = channels%3;
        spad_delay_cfg = offset%3;
        run_good(command);
      end
    $display("weight-cache sweep: 512 base/Cin cases checked");
    weight_delay_cfg = 0;
    spad_delay_cfg = 0;

    // 800 bytes starting at low=12 need 51 physical rows.  Width=5 means
    // the center output uses every 5x5 tap; edge outputs exercise zero pad.
    prepare_dw(32, 12, 5, 5, 5, 5, 1,
               ABI2_PAD_MODE_VALID_H_SAME_W, 71, command);
    run_good(command);
    check(weight_requests == 51, "800-byte low=12 preload must read 51 rows");
    // Rewrite the same complete cache with new bytes, then a short job with
    // another base: no reset/clearing is permitted to conceal stale-row bugs.
    for (seed = 0; seed < 3; seed = seed + 1) begin
      prepare_dw(32, 12, 5, 5, 5, 5, 1,
                 ABI2_PAD_MODE_VALID_H_SAME_W, 143+seed*37, command);
      run_good(command);
      prepare_dw(5+seed, 1024+15-seed, 3, 1, 1, 3, 1,
                 ABI2_PAD_MODE_VALID, 251-seed*19, command);
      run_good(command);
    end

    prepare_dw(32, WEIGHT_BYTES-800, 5, 5, 5, 5, 1,
               ABI2_PAD_MODE_VALID_H_SAME_W, 119, command);
    run_good(command);
    check(command.descriptor.weight_end == WEIGHT_BYTES,
          "maximum capacity boundary case");
    prepare_dw(6, WEIGHT_BYTES-18, 3, 1, 1, 3, 1,
               ABI2_PAD_MODE_VALID, 83, command);
    run_good(command);

    // SAME padding, stride H=2, and SSN packet metadata must survive the
    // additional cache-read states without advancing tap/position early.
    prepare_dw(5, 12, 3, 1, 2, 5, 3, ABI2_PAD_MODE_SAME_ZERO, 93, command);
    command.descriptor.stride_h_2 = 1;
    command.descriptor.fuse_ssn = 1;
    run_good(command);
    prepare_dw(6, 8, 1, 3, 9, 1, 1, ABI2_PAD_MODE_SAME_ZERO, 59, command);
    command.descriptor.dilation_log2 = 3;
    command.descriptor.fuse_silu = 1;
    run_good(command);

    // Exercise error exits on the public memory interfaces, plus invalid
    // weight span.  No hierarchical arithmetic/state fault injection.
    prepare_dw(5, 15, 3, 1, 1, 3, 1, ABI2_PAD_MODE_VALID, 61, command);
    forbid_output = 1;
    weight_error_cfg = 1;
    launch(command);
    finish_command(8'h22);
    weight_error_cfg = 0;
    spad_error_cfg = 1;
    launch(command);
    finish_command(8'h23);
    spad_error_cfg = 0;
    spad_missing_lane_cfg = 1;
    launch(command);
    finish_command(8'h23);
    spad_missing_lane_cfg = 0;
    command.descriptor.weight_end = command.descriptor.weight_end-1;
    launch(command);
    finish_command(8'h22);
    command.descriptor.weight_end = command.descriptor.weight_end+1;
    run_good(command);

    // New physical-row validation must reject a numerically correct byte
    // count that extends past SRAM, before truncation to a 9-bit row index.
    // Do not fill this intentionally invalid image into the model array.
    command.descriptor.weight_base = WEIGHT_BYTES-2;
    command.descriptor.weight_end = WEIGHT_BYTES-2+15;
    forbid_output = 1;
    launch(command);
    finish_command(8'h22);
    check(weight_requests == 0, "out-of-range image issued a wrapped SRAM request");

    // The descriptor decoder normally rejects Cin!=Cout for DWCONV.  Inject
    // it directly here so the NFU's window guard must reject the extra active
    // lane instead of selecting poison beyond the one-byte weight image.
    prepare_dw(1, 15, 1, 1, 1, 1, 1, ABI2_PAD_MODE_VALID, 101, command);
    command.descriptor.cout = 2;
    command.descriptor.expected_output_count = 2;
    forbid_output = 1;
    launch(command);
    finish_command(8'h22);

    prepare_dw(5, 15, 3, 1, 1, 3, 1, ABI2_PAD_MODE_VALID, 61, command);

    for (phase = 0; phase < 3; phase = phase + 1) begin
      run_flush(command, 1, phase);
      run_good(command);
      run_flush(command, 0, phase);
      run_good(command);
    end

    // No reset or cache clear between each canceled command and its replay.
    // Reprepare below fixes the exact row-crossing input independently of
    // prior fault/flush tests, while keeping the same weight image per pair.
    prepare_dw(5, 15, 3, 1, 1, 3, 1, ABI2_PAD_MODE_VALID, 117, command);
    for (offset = 0; offset <= 4; offset = offset + 1) begin
      run_flush_after_preload(command, offset);
      run_good(command);
    end

    // Cache optimization must leave unrelated NFU reductions/gather intact.
    prepare_dw(5, 4, 1, 1, 3, 3, 1, ABI2_PAD_MODE_VALID, 37, command);
    command.descriptor.opcode = ABI2_OPCODE_AVGPOOL_H;
    command.descriptor.expected_output_count = 15;
    run_good(command);
    command.descriptor.opcode = ABI2_OPCODE_GAP_W;
    command.descriptor.hin = 1;
    command.descriptor.expected_output_count = 5;
    fill_tensor(ABI2_BUFFER_ACT_SRC, 64, 3, 1, 5, 149);
    run_good(command);
    for (shortcut = 0; shortcut < 2; shortcut = shortcut + 1) begin
      prepare_dw(7, 8, 1, 1, 2, 2, 2, ABI2_PAD_MODE_VALID, 29, command);
      command.descriptor.opcode = ABI2_OPCODE_RESADD;
      command.descriptor.src_sel = ABI2_BUFFER_ACT_DST;
      command.descriptor.aux_sel = ABI2_BUFFER_F1_P0;
      command.descriptor.has_shortcut = shortcut != 0;
      fill_tensor(ABI2_BUFFER_ACT_DST, 64, 2, 2, 7, 83);
      fill_tensor(ABI2_BUFFER_F1_P0, 64, 2, 1, 7, 191);
      run_good(command);
    end

    check(weight_stalls > 0 && spad_stalls > 0 && packet_stalls > 0 &&
          completion_stalls > 0, "all NFU producer channels exercised stalls");
    check(max_rows_seen == 51, "51-row coverage");
    check(cross_row_windows > 0, "active four-lane row-crossing coverage");
    if (failures == 0) begin
      $display("abi2_nfu_weight_cache_tb PASS cases=%0d cross_row_windows=%0d max_rows=%0d",
               completed_cases, cross_row_windows, max_rows_seen);
      $finish;
    end
    $fatal(1, "abi2_nfu_weight_cache_tb FAIL: %0d", failures);
  end

  initial begin
    #50000000;
    $fatal(1, "abi2_nfu_weight_cache_tb global watchdog");
  end
endmodule
