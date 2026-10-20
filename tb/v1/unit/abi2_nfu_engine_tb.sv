`timescale 1ns/1ps

module abi2_nfu_engine_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  logic clk_i = 1'b0;
  logic rst_ni = 1'b0;
  logic flush_i = 1'b0;
  logic hard_flush_i = 1'b0;
  always #5 clk_i = ~clk_i;

  logic cmd_valid;
  logic cmd_ready;
  abi2_op_command_t cmd;
  logic packet_valid;
  logic packet_ready;
  abi2_acc32_packet_t packet;
  act8_t [3:0] branch0;
  act8_t [3:0] branch1;
  act8_t [3:0] branch2;
  logic completion_valid;
  logic completion_ready;
  logic hold_completion = 1'b0;
  abi2_engine_completion_t completion;
  logic busy;
  logic weight_req_valid;
  logic weight_req_ready;
  logic [8:0] weight_req_row;
  logic weight_rsp_valid;
  logic weight_rsp_ready;
  logic [127:0] weight_rsp_data;
  logic weight_rsp_error;
  logic spad_req_valid;
  logic spad_req_ready;
  abi2_buffer_e spad_req_buffer;
  logic [3:0] spad_req_lanes;
  logic [3:0][12:0] spad_req_addr;
  logic spad_rsp_valid;
  logic spad_rsp_ready;
  logic [3:0] spad_rsp_lanes;
  logic [3:0][7:0] spad_rsp_data;
  logic spad_rsp_error;

  logic [7:0] weight_mem [0:WEIGHT_BYTES-1];
  logic [7:0] spad_mem [0:3][0:3][0:ACTIVATION_ENTRIES_PER_BANK-1];
  logic [31:0] cycle_q;
  integer failures;
  integer accepted_values;
  integer accepted_packets;
  integer accepted_last;
  integer active_case;
  integer packet_stall_cycles;
  integer weight_req_stall_cycles;
  integer spad_req_stall_cycles;
  integer completion_stall_cycles;
  abi2_op_command_t active_cmd;

  logic weight_pending_q;
  logic [8:0] weight_pending_row_q;
  integer weight_delay_q;
  integer weight_response_delay_cfg;
  logic spad_pending_q;
  abi2_buffer_e spad_pending_buffer_q;
  logic [3:0] spad_pending_lanes_q;
  logic [3:0][12:0] spad_pending_addr_q;
  integer spad_delay_q;
  integer spad_response_delay_cfg;

  logic packet_stall_q;
  abi2_acc32_packet_t packet_hold_q;
  act8_t [3:0] branch0_hold_q;
  act8_t [3:0] branch1_hold_q;
  act8_t [3:0] branch2_hold_q;
  logic weight_req_stall_q;
  logic [8:0] weight_req_row_hold_q;
  logic spad_req_stall_q;
  abi2_buffer_e spad_req_buffer_hold_q;
  logic [3:0] spad_req_lanes_hold_q;
  logic [3:0][12:0] spad_req_addr_hold_q;
  logic completion_stall_q;
  abi2_engine_completion_t completion_hold_q;

  abi2_nfu_engine dut (
    .clk_i(clk_i), .rst_ni(rst_ni), .flush_i(flush_i),
    .hard_flush_i(hard_flush_i),
    .cmd_valid_i(cmd_valid), .cmd_ready_o(cmd_ready), .cmd_i(cmd),
    .packet_valid_o(packet_valid), .packet_ready_i(packet_ready),
    .packet_o(packet), .resadd_branch0_o(branch0),
    .resadd_branch1_o(branch1), .resadd_branch2_o(branch2),
    .completion_valid_o(completion_valid),
    .completion_ready_i(completion_ready), .completion_o(completion),
    .busy_o(busy),
    .weight_req_valid_o(weight_req_valid),
    .weight_req_ready_i(weight_req_ready), .weight_req_row_o(weight_req_row),
    .weight_rsp_valid_i(weight_rsp_valid),
    .weight_rsp_ready_o(weight_rsp_ready), .weight_rsp_data_i(weight_rsp_data),
    .weight_rsp_error_i(weight_rsp_error),
    .spad_rd_req_valid_o(spad_req_valid),
    .spad_rd_req_ready_i(spad_req_ready),
    .spad_rd_buffer_o(spad_req_buffer),
    .spad_rd_lane_valid_o(spad_req_lanes),
    .spad_rd_addr_o(spad_req_addr),
    .spad_rd_rsp_valid_i(spad_rsp_valid),
    .spad_rd_rsp_ready_o(spad_rsp_ready),
    .spad_rd_rsp_lane_valid_i(spad_rsp_lanes),
    .spad_rd_rsp_data_i(spad_rsp_data),
    .spad_rd_rsp_bounds_error_i(spad_rsp_error)
  );

  assign completion_ready = !hold_completion && (cycle_q[2:0] != 3'b010);
  assign weight_rsp_error = 1'b0;
  assign spad_rsp_error = 1'b0;
  assign weight_req_ready = !weight_rsp_valid && !weight_pending_q &&
                            (cycle_q[1:0] != 2'b01);
  assign spad_req_ready = !spad_rsp_valid && !spad_pending_q &&
                          (cycle_q[2:0] != 3'b101);
  assign packet_ready = cycle_q[1:0] != 2'b11;

  task automatic check(input logic condition, input string message);
    begin
      if (!condition) begin
        failures = failures + 1;
        $display("FAIL: %s @%0t", message, $time);
      end
    end
  endtask

  function automatic integer signed read_spad(
    input abi2_buffer_e buffer,
    input integer channel,
    input integer h,
    input integer w,
    input integer height,
    input integer channels,
    input integer base
  );
    integer groups;
    integer address;
    integer bank;
    begin
      groups = (channels + 3) / 4;
      bank = channel & 3;
      address = base + (w*height+h)*groups + channel/4;
      read_spad = $signed(spad_mem[int'(buffer)][bank][address]);
    end
  endfunction

  function automatic integer signed expected_lane_value(
    input integer channel, input integer position
  );
    integer h;
    integer w;
    integer th;
    integer tw;
    integer ih;
    integer iw;
    integer dilation;
    integer pad_h;
    integer pad_w;
    integer weight_address;
    integer signed sum;
    begin
      sum = 0;
      case (active_cmd.descriptor.opcode)
        ABI2_OPCODE_DWCONV: begin
          h = position % int'(active_cmd.descriptor.hout);
          w = position / int'(active_cmd.descriptor.hout);
          dilation = 1 << active_cmd.descriptor.dilation_log2;
          pad_h = 0;
          pad_w = 0;
          if (active_cmd.descriptor.pad_mode == ABI2_PAD_MODE_SAME_ZERO) begin
            pad_h = dilation*(int'(active_cmd.descriptor.kernel_h)-1)/2;
            pad_w = dilation*(int'(active_cmd.descriptor.kernel_w)-1)/2;
          end else if (active_cmd.descriptor.pad_mode ==
                       ABI2_PAD_MODE_VALID_H_SAME_W) begin
            pad_w = dilation*(int'(active_cmd.descriptor.kernel_w)-1)/2;
          end
          for (th = 0; th < int'(active_cmd.descriptor.kernel_h); th = th + 1)
            for (tw = 0; tw < int'(active_cmd.descriptor.kernel_w); tw = tw + 1) begin
              ih = h*(active_cmd.descriptor.stride_h_2 ? 2 : 1) +
                   th*dilation-pad_h;
              iw = active_cmd.descriptor.causal_w ?
                   w - (int'(active_cmd.descriptor.kernel_w)-1-tw)*dilation :
                   w*(active_cmd.descriptor.stride_w_2 ? 2 : 1) +
                   tw*dilation-pad_w;
              if ((ih >= 0) && (ih < int'(active_cmd.descriptor.hin)) &&
                  (iw >= 0) && (iw < int'(active_cmd.descriptor.width))) begin
                weight_address = int'(active_cmd.descriptor.weight_base) +
                    (th*int'(active_cmd.descriptor.kernel_w)+tw)*
                    int'(active_cmd.descriptor.cin) + channel;
                sum = sum + read_spad(active_cmd.descriptor.src_sel,
                    channel, ih, iw, int'(active_cmd.descriptor.hin),
                    int'(active_cmd.descriptor.cin),
                    int'(active_cmd.descriptor.src_base)) *
                    $signed(weight_mem[weight_address]);
              end
            end
        end
        ABI2_OPCODE_AVGPOOL_H: begin
          w = position;
          for (h = 0; h < int'(active_cmd.descriptor.hin); h = h + 1)
            sum = sum + read_spad(active_cmd.descriptor.src_sel, channel,
                h, w, int'(active_cmd.descriptor.hin),
                int'(active_cmd.descriptor.cin),
                int'(active_cmd.descriptor.src_base));
        end
        ABI2_OPCODE_GAP_W: begin
          for (w = 0; w < int'(active_cmd.descriptor.width); w = w + 1)
            sum = sum + read_spad(active_cmd.descriptor.src_sel, channel,
                0, w, 1, int'(active_cmd.descriptor.cin),
                int'(active_cmd.descriptor.src_base));
        end
        default: sum = 0;
      endcase
      expected_lane_value = sum;
    end
  endfunction

  function automatic integer signed expected_resadd_branch(
    input integer which_branch,
    input integer channel,
    input integer position
  );
    integer h;
    integer w;
    begin
      h = position % int'(active_cmd.descriptor.hout);
      w = position / int'(active_cmd.descriptor.hout);
      case (which_branch)
        0: expected_resadd_branch = read_spad(
            active_cmd.descriptor.aux_sel, channel, 0, w, 1,
            int'(active_cmd.descriptor.cout),
            int'(active_cmd.descriptor.src_base));
        1: expected_resadd_branch = read_spad(
            active_cmd.descriptor.src_sel, channel, h, w,
            int'(active_cmd.descriptor.hout),
            int'(active_cmd.descriptor.cout),
            int'(active_cmd.descriptor.src_base));
        default: expected_resadd_branch = read_spad(
            ABI2_BUFFER_ACT_SRC, channel, h, w,
            int'(active_cmd.descriptor.hout),
            int'(active_cmd.descriptor.cout),
            int'(active_cmd.descriptor.src_base));
      endcase
    end
  endfunction

  always_ff @(posedge clk_i or negedge rst_ni) begin : p_memory
    integer byte_index;
    integer lane;
    if (!rst_ni || hard_flush_i) begin
      cycle_q <= '0;
      weight_rsp_valid <= 1'b0;
      weight_rsp_data <= '0;
      weight_pending_q <= 1'b0;
      weight_pending_row_q <= '0;
      weight_delay_q <= 0;
      spad_rsp_valid <= 1'b0;
      spad_rsp_lanes <= '0;
      spad_rsp_data <= '0;
      spad_pending_q <= 1'b0;
      spad_pending_buffer_q <= ABI2_BUFFER_ACT_SRC;
      spad_pending_lanes_q <= '0;
      spad_pending_addr_q <= '0;
      spad_delay_q <= 0;
    end else begin
      cycle_q <= cycle_q + 1'b1;
      if (weight_rsp_valid && weight_rsp_ready) weight_rsp_valid <= 1'b0;
      if (weight_req_valid && weight_req_ready) begin
        weight_pending_q <= 1'b1;
        weight_pending_row_q <= weight_req_row;
        weight_delay_q <= weight_response_delay_cfg;
      end
      if (weight_pending_q && !weight_rsp_valid) begin
        if (weight_delay_q == 0) begin
          weight_pending_q <= 1'b0;
          weight_rsp_valid <= 1'b1;
          for (byte_index = 0; byte_index < 16; byte_index = byte_index + 1)
            weight_rsp_data[byte_index*8 +: 8] <=
                weight_mem[int'(weight_pending_row_q)*16+byte_index];
        end else begin
          weight_delay_q <= weight_delay_q - 1;
        end
      end
      if (spad_rsp_valid && spad_rsp_ready) spad_rsp_valid <= 1'b0;
      if (spad_req_valid && spad_req_ready) begin
        spad_pending_q <= 1'b1;
        spad_pending_buffer_q <= spad_req_buffer;
        spad_pending_lanes_q <= spad_req_lanes;
        spad_pending_addr_q <= spad_req_addr;
        spad_delay_q <= spad_response_delay_cfg;
      end
      if (spad_pending_q && !spad_rsp_valid) begin
        if (spad_delay_q == 0) begin
          spad_pending_q <= 1'b0;
          spad_rsp_valid <= 1'b1;
          spad_rsp_lanes <= spad_pending_lanes_q;
          spad_rsp_data <= '0;
          for (lane = 0; lane < 4; lane = lane + 1)
            if (spad_pending_lanes_q[lane])
              spad_rsp_data[lane] <=
                  spad_mem[int'(spad_pending_buffer_q)][lane]
                          [spad_pending_addr_q[lane]];
        end else begin
          spad_delay_q <= spad_delay_q - 1;
        end
      end
    end
  end

  // Exercise, and continuously check, the ready/valid hold contract on every
  // producer channel owned by the NFU.  The randomized ready patterns above
  // force repeated stalls during every non-trivial command.
  always @(posedge clk_i) begin : p_protocol_monitor
    integer lane;
    if (!rst_ni || flush_i || hard_flush_i) begin
      packet_stall_q = 1'b0;
      weight_req_stall_q = 1'b0;
      spad_req_stall_q = 1'b0;
      completion_stall_q = 1'b0;
    end else begin
      if (packet_stall_q) begin
        check(packet_valid, "packet valid dropped under backpressure");
        check(packet === packet_hold_q,
              "packet payload changed under backpressure");
        for (lane = 0; lane < 4; lane = lane + 1) begin
          check(branch0[lane] === branch0_hold_q[lane],
                "RESADD branch0 changed under packet backpressure");
          check(branch1[lane] === branch1_hold_q[lane],
                "RESADD branch1 changed under packet backpressure");
          check(branch2[lane] === branch2_hold_q[lane],
                "RESADD branch2 changed under packet backpressure");
        end
      end
      packet_stall_q = packet_valid && !packet_ready;
      if (packet_valid && !packet_ready) begin
        packet_stall_cycles = packet_stall_cycles + 1;
        packet_hold_q = packet;
        branch0_hold_q = branch0;
        branch1_hold_q = branch1;
        branch2_hold_q = branch2;
      end

      if (weight_req_stall_q) begin
        check(weight_req_valid,
              "weight request valid dropped under backpressure");
        check(weight_req_row === weight_req_row_hold_q,
              "weight request row changed under backpressure");
      end
      weight_req_stall_q = weight_req_valid && !weight_req_ready;
      if (weight_req_valid && !weight_req_ready) begin
        weight_req_stall_cycles = weight_req_stall_cycles + 1;
        weight_req_row_hold_q = weight_req_row;
      end

      if (spad_req_stall_q) begin
        check(spad_req_valid,
              "SPAD request valid dropped under backpressure");
        check(spad_req_buffer === spad_req_buffer_hold_q,
              "SPAD request buffer changed under backpressure");
        check(spad_req_lanes === spad_req_lanes_hold_q,
              "SPAD request lane mask changed under backpressure");
        check(spad_req_addr === spad_req_addr_hold_q,
              "SPAD request address changed under backpressure");
      end
      spad_req_stall_q = spad_req_valid && !spad_req_ready;
      if (spad_req_valid && !spad_req_ready) begin
        spad_req_stall_cycles = spad_req_stall_cycles + 1;
        spad_req_buffer_hold_q = spad_req_buffer;
        spad_req_lanes_hold_q = spad_req_lanes;
        spad_req_addr_hold_q = spad_req_addr;
      end

      if (completion_stall_q) begin
        check(completion_valid,
              "completion valid dropped under backpressure");
        check(completion === completion_hold_q,
              "completion changed under backpressure");
      end
      completion_stall_q = completion_valid && !completion_ready;
      if (completion_valid && !completion_ready) begin
        completion_stall_cycles = completion_stall_cycles + 1;
        completion_hold_q = completion;
      end
    end
  end

  always @(posedge clk_i) begin : p_scoreboard
    integer lane;
    integer channel;
    integer group;
    integer groups;
    integer position;
    integer total_positions;
    integer total_packets;
    integer expected_address;
    integer output_h;
    integer expected_param;
    integer expected;
    logic [3:0] expected_mask;
    if (rst_ni && packet_valid && packet_ready) begin
      groups = (int'(active_cmd.descriptor.cout)+3)/4;
      group = accepted_packets % groups;
      position = accepted_packets / groups;
      case (active_cmd.descriptor.opcode)
        ABI2_OPCODE_DWCONV,
        ABI2_OPCODE_RESADD:
          total_positions = int'(active_cmd.descriptor.width) *
                            int'(active_cmd.descriptor.hout);
        ABI2_OPCODE_AVGPOOL_H:
          total_positions = int'(active_cmd.descriptor.width);
        default: total_positions = 1;
      endcase
      total_packets = total_positions * groups;
      expected_mask = '0;
      for (lane = 0; lane < 4; lane = lane + 1)
        if ((group*4+lane) < int'(active_cmd.descriptor.cout))
          expected_mask[lane] = 1'b1;
      check(packet.lane_valid === expected_mask,
            "Cout-tail lane mask or packet order");
      check(packet.last_elem == (accepted_packets + 1 == total_packets),
            "last_elem packet position");
      if (packet.last_elem) accepted_last = accepted_last + 1;
      for (lane = 0; lane < 4; lane = lane + 1) begin
        if (packet.lane_valid[lane]) begin
          channel = group*4+lane;
          expected_address = int'(active_cmd.descriptor.dst_base) +
                             position*groups + group;
          check(int'(packet.oc[lane]) == channel,
                "packet output channel order");
          check(int'(packet.dst_addr[lane]) == expected_address,
                "packet WHC/C4 destination address");
          if (active_cmd.descriptor.opcode == ABI2_OPCODE_RESADD) begin
            check($signed(branch0[lane]) ==
                  expected_resadd_branch(0, channel, position),
                  "RESADD branch0");
            check($signed(branch1[lane]) ==
                  expected_resadd_branch(1, channel, position),
                  "RESADD branch1");
            if (active_cmd.descriptor.has_shortcut)
              check($signed(branch2[lane]) ==
                    expected_resadd_branch(2, channel, position),
                    "RESADD branch2");
            else
              check(branch2[lane] == '0,
                    "no-shortcut RESADD branch2 must remain zero");
          end else begin
            expected = expected_lane_value(channel, position);
            check($signed(packet.lane_data[lane]) == expected,
                  $sformatf("case%0d c%0d pos%0d accumulator",
                            active_case, channel, position));
          end
          output_h = (active_cmd.descriptor.opcode == ABI2_OPCODE_DWCONV ||
                      active_cmd.descriptor.opcode == ABI2_OPCODE_RESADD) ?
                     (position % int'(active_cmd.descriptor.hout)) : 0;
          check(int'(packet.h) == output_h,
                "packet output-height coordinate");
          if (active_cmd.descriptor.fuse_ssn)
            expected_param = int'(active_cmd.descriptor.param_base) + 1 +
                ((output_h * SSN_GROUP_COUNT) /
                 int'(active_cmd.descriptor.hout)) *
                int'(active_cmd.descriptor.cout) + channel;
          else if ((active_cmd.descriptor.opcode == ABI2_OPCODE_AVGPOOL_H) ||
                   (active_cmd.descriptor.opcode == ABI2_OPCODE_GAP_W) ||
                   (active_cmd.descriptor.opcode == ABI2_OPCODE_RESADD))
            expected_param = int'(active_cmd.descriptor.param_base) + 1;
          else
            expected_param = int'(active_cmd.descriptor.param_base) + 1 +
                             channel;
          check(int'(packet.param_index[lane]) == expected_param,
                "NFU parameter record mapping");
          accepted_values = accepted_values + 1;
        end else begin
          check(packet.lane_data[lane] == '0,
                "inactive tail lane data must be zero");
          check(packet.dst_addr[lane] == '0,
                "inactive tail lane destination must be zero");
          check(packet.param_index[lane] == '0,
                "inactive tail lane parameter index must be zero");
          check(packet.oc[lane] == '0,
                "inactive tail lane channel must be zero");
          check(branch0[lane] == '0 && branch1[lane] == '0 &&
                branch2[lane] == '0,
                "inactive tail RESADD sideband must be zero");
        end
      end
      accepted_packets = accepted_packets + 1;
    end
  end

  task automatic launch(input abi2_op_command_t command);
    begin
      active_cmd = command;
      accepted_values = 0;
      accepted_packets = 0;
      accepted_last = 0;
      cmd = command;
      @(negedge clk_i);
      cmd_valid = 1'b1;
      do @(posedge clk_i); while (!cmd_ready);
      @(negedge clk_i);
      cmd_valid = 1'b0;
    end
  endtask

  task automatic wait_for_idle(input string label);
    integer guard;
    begin
      guard = 0;
      while (!cmd_ready && guard < 200000) begin
        @(posedge clk_i);
        guard = guard + 1;
      end
      check(guard < 200000, $sformatf("%s idle watchdog", label));
    end
  endtask

  task automatic launch_and_wait(
    input abi2_op_command_t command,
    input integer expected_values
  );
    integer guard;
    integer expected_packet_count;
    integer positions;
    begin
      // Guarantee the completion hold contract is exercised independently
      // of the DUT latency's phase relative to the periodic ready pattern.
      @(negedge clk_i);
      hold_completion = 1'b1;
      launch(command);
      guard = 0;
      while (!completion_valid && guard < 200000) begin
        @(posedge clk_i);
        guard = guard + 1;
      end
      check(guard < 200000, "NFU completion watchdog");
      check(completion.error_class == ABI2_RUNTIME_ERROR_NONE,
            "NFU completion status");
      check(int'(completion.produced_count) == expected_values,
            "NFU completion count");
      check(accepted_values == expected_values, "NFU accepted values");
      case (command.descriptor.opcode)
        ABI2_OPCODE_DWCONV,
        ABI2_OPCODE_RESADD:
          positions = int'(command.descriptor.width) *
                      int'(command.descriptor.hout);
        ABI2_OPCODE_AVGPOOL_H:
          positions = int'(command.descriptor.width);
        default: positions = 1;
      endcase
      expected_packet_count = positions *
          ((int'(command.descriptor.cout)+3)/4);
      check(accepted_packets == expected_packet_count,
            "NFU accepted packet count");
      check(accepted_last == 1, "exactly one last packet");
      repeat (3) @(negedge clk_i);
      hold_completion = 1'b0;
      wait_for_idle("completed command");
    end
  endtask


  task automatic hard_cancel_boundary(input abi2_op_command_t command,
                                       input integer boundary);
    integer guard;
    begin
      weight_response_delay_cfg = 50;
      spad_response_delay_cfg = 50;
      launch(command);
      guard = 0;
      while (!(boundary[0] ? spad_pending_q : weight_pending_q) &&
             guard < 10000) begin
        @(negedge clk_i); guard = guard + 1;
      end
      check(guard < 10000, "hard cancel outstanding request observed");
      if (boundary >= 2) begin
        // Common hard cancel must also terminate an existing soft drain.
        flush_i = 1;
        repeat (2) @(negedge clk_i);
        flush_i = 0;
        check(busy && !cmd_ready, "soft drain retains outstanding owner");
      end
      hard_flush_i = 1;
      #1;
      check(!weight_rsp_ready && !spad_rsp_ready &&
            !packet_valid && !completion_valid, "hard cancel handshake gate");
      repeat (3) @(negedge clk_i);
      hard_flush_i = 0;
      repeat (6) begin
        @(negedge clk_i);
        check(cmd_ready && !busy && !completion_valid && !packet_valid &&
              !weight_req_valid && !spad_req_valid, "hard cancel idle silence");
      end
      weight_response_delay_cfg = 0;
      spad_response_delay_cfg = 0;
      launch_and_wait(command, 50);
    end
  endtask

  task automatic fill_tensor(
    input abi2_buffer_e buffer,
    input integer base,
    input integer width,
    input integer height,
    input integer channels,
    input integer seed
  );
    integer w;
    integer h;
    integer c;
    integer groups;
    integer address;
    begin
      groups = (channels+3)/4;
      for (w = 0; w < width; w = w + 1)
        for (h = 0; h < height; h = h + 1)
          for (c = 0; c < channels; c = c + 1) begin
            address = base+(w*height+h)*groups+c/4;
            spad_mem[int'(buffer)][c&3][address] =
                ((seed+w*17+h*7+c*3)%61)-30;
          end
    end
  endtask

  initial begin : p_test
    integer t;
    integer c;
    integer guard;
    failures = 0;
    accepted_values = 0;
    accepted_packets = 0;
    accepted_last = 0;
    active_case = 0;
    packet_stall_cycles = 0;
    weight_req_stall_cycles = 0;
    spad_req_stall_cycles = 0;
    completion_stall_cycles = 0;
    weight_response_delay_cfg = 0;
    spad_response_delay_cfg = 0;
    cmd_valid = 1'b0;
    cmd = '0;
    repeat (4) @(posedge clk_i);
    rst_ni = 1'b1;
    repeat (2) @(posedge clk_i);

    active_case = 1;
    cmd = '0;
    cmd.job_id = 16'h2001;
    cmd.op_tag = 7'd2;
    cmd.descriptor_index = 7'd2;
    cmd.descriptor.opcode = ABI2_OPCODE_DWCONV;
    cmd.descriptor.engine = ABI2_ENGINE_NFU;
    cmd.descriptor.fuse_ssn = 1'b1;
    cmd.descriptor.pad_mode = ABI2_PAD_MODE_SAME_ZERO;
    cmd.descriptor.stride_h_2 = 1'b1;
    cmd.descriptor.kernel_h_code = ABI2_KERNEL_CODE_K3;
    cmd.descriptor.kernel_w_code = ABI2_KERNEL_CODE_K1;
    cmd.descriptor.kernel_h = 3'd3;
    cmd.descriptor.kernel_w = 3'd1;
    cmd.descriptor.cin = 6'd5;
    cmd.descriptor.cout = 6'd5;
    cmd.descriptor.hin = 6'd9;
    cmd.descriptor.hout = 6'd5;
    cmd.descriptor.width = 7'd2;
    cmd.descriptor.src_sel = ABI2_BUFFER_ACT_SRC;
    cmd.descriptor.dst_sel = ABI2_BUFFER_ACT_DST;
    cmd.descriptor.src_base = 13'd0;
    cmd.descriptor.dst_base = 13'd100;
    cmd.descriptor.weight_base = 13'd4;
    cmd.descriptor.weight_end = 14'd19;
    cmd.descriptor.param_base = 11'd3;
    cmd.descriptor.expected_output_count = 17'd50;
    fill_tensor(ABI2_BUFFER_ACT_SRC, 0, 2, 9, 5, 5);
    for (t = 0; t < 3; t = t + 1)
      for (c = 0; c < 5; c = c + 1)
        weight_mem[4+t*5+c] = ((t*7+c*5)%9)-4;
    for (integer boundary = 0; boundary < 4; boundary = boundary + 1)
      hard_cancel_boundary(cmd, boundary);
    $display("ABI2_NFU_HARD_CANCEL_PASS cases=4 recovery=4");
    launch_and_wait(cmd, 50);

    active_case = 2;
    cmd = '0;
    cmd.job_id = 16'h2002;
    cmd.op_tag = 7'd3;
    cmd.descriptor_index = 7'd3;
    cmd.descriptor.opcode = ABI2_OPCODE_AVGPOOL_H;
    cmd.descriptor.engine = ABI2_ENGINE_NFU;
    cmd.descriptor.pad_mode = ABI2_PAD_MODE_VALID;
    cmd.descriptor.kernel_h = 3'd1;
    cmd.descriptor.kernel_w = 3'd1;
    cmd.descriptor.cin = 6'd5;
    cmd.descriptor.cout = 6'd5;
    cmd.descriptor.hin = 6'd3;
    cmd.descriptor.hout = 6'd1;
    cmd.descriptor.width = 7'd2;
    cmd.descriptor.src_sel = ABI2_BUFFER_ACT_DST;
    cmd.descriptor.dst_sel = ABI2_BUFFER_F1_P0;
    cmd.descriptor.src_base = 13'd300;
    cmd.descriptor.dst_base = 13'd400;
    cmd.descriptor.param_base = 11'd19;
    cmd.descriptor.expected_output_count = 17'd10;
    fill_tensor(ABI2_BUFFER_ACT_DST, 300, 2, 3, 5, 9);
    launch_and_wait(cmd, 10);

    active_case = 3;
    cmd = '0;
    cmd.job_id = 16'h2003;
    cmd.op_tag = 7'd67;
    cmd.descriptor_index = 7'd67;
    cmd.descriptor.opcode = ABI2_OPCODE_GAP_W;
    cmd.descriptor.engine = ABI2_ENGINE_NFU;
    cmd.descriptor.pad_mode = ABI2_PAD_MODE_VALID;
    cmd.descriptor.kernel_h = 3'd1;
    cmd.descriptor.kernel_w = 3'd1;
    cmd.descriptor.cin = 6'd5;
    cmd.descriptor.cout = 6'd5;
    cmd.descriptor.hin = 6'd1;
    cmd.descriptor.hout = 6'd1;
    cmd.descriptor.width = 7'd3;
    cmd.descriptor.src_sel = ABI2_BUFFER_ACT_SRC;
    cmd.descriptor.dst_sel = ABI2_BUFFER_F1_P0;
    cmd.descriptor.src_base = 13'd500;
    cmd.descriptor.dst_base = 13'd450;
    cmd.descriptor.param_base = 11'd23;
    cmd.descriptor.expected_output_count = 17'd5;
    fill_tensor(ABI2_BUFFER_ACT_SRC, 500, 3, 1, 5, 13);
    launch_and_wait(cmd, 5);

    active_case = 4;
    cmd = '0;
    cmd.job_id = 16'h2004;
    cmd.op_tag = 7'd11;
    cmd.descriptor_index = 7'd11;
    cmd.descriptor.opcode = ABI2_OPCODE_RESADD;
    cmd.descriptor.engine = ABI2_ENGINE_NFU;
    cmd.descriptor.pad_mode = ABI2_PAD_MODE_VALID;
    cmd.descriptor.kernel_h = 3'd1;
    cmd.descriptor.kernel_w = 3'd1;
    cmd.descriptor.cin = 6'd5;
    cmd.descriptor.cout = 6'd5;
    cmd.descriptor.hin = 6'd2;
    cmd.descriptor.hout = 6'd2;
    cmd.descriptor.width = 7'd2;
    cmd.descriptor.src_sel = ABI2_BUFFER_ACT_DST;
    cmd.descriptor.dst_sel = ABI2_BUFFER_ACT_DST;
    cmd.descriptor.aux_sel = ABI2_BUFFER_F1_P0;
    cmd.descriptor.has_shortcut = 1'b1;
    cmd.descriptor.src_base = 13'd200;
    cmd.descriptor.dst_base = 13'd200;
    cmd.descriptor.param_base = 11'd27;
    cmd.descriptor.expected_output_count = 17'd20;
    fill_tensor(ABI2_BUFFER_ACT_DST, 200, 2, 2, 5, 17);
    fill_tensor(ABI2_BUFFER_ACT_SRC, 200, 2, 2, 5, 21);
    fill_tensor(ABI2_BUFFER_F1_P0, 200, 2, 1, 5, 25);
    launch_and_wait(cmd, 20);

    // Temporal 1x3 depthwise: production-maximum dilation=8 plus SAME
    // padding.  Fused SiLU must
    // still point every lane at its AFFINE_OC record, never at LUT_META.
    active_case = 5;
    cmd = '0;
    cmd.job_id = 16'h2005;
    cmd.op_tag = 7'd4;
    cmd.descriptor_index = 7'd4;
    cmd.descriptor.opcode = ABI2_OPCODE_DWCONV;
    cmd.descriptor.engine = ABI2_ENGINE_NFU;
    cmd.descriptor.fuse_bias = 1'b1;
    cmd.descriptor.fuse_silu = 1'b1;
    cmd.descriptor.pad_mode = ABI2_PAD_MODE_SAME_ZERO;
    cmd.descriptor.dilation_log2 = 2'd3;
    cmd.descriptor.kernel_h_code = ABI2_KERNEL_CODE_K1;
    cmd.descriptor.kernel_w_code = ABI2_KERNEL_CODE_K3;
    cmd.descriptor.kernel_h = 3'd1;
    cmd.descriptor.kernel_w = 3'd3;
    cmd.descriptor.cin = 6'd6;
    cmd.descriptor.cout = 6'd6;
    cmd.descriptor.hin = 6'd1;
    cmd.descriptor.hout = 6'd1;
    cmd.descriptor.width = 7'd9;
    cmd.descriptor.src_sel = ABI2_BUFFER_F1_P0;
    cmd.descriptor.dst_sel = ABI2_BUFFER_F1_P1;
    cmd.descriptor.src_base = 13'd20;
    cmd.descriptor.dst_base = 13'd60;
    cmd.descriptor.weight_base = 13'd24;
    cmd.descriptor.weight_end = 14'd42;
    cmd.descriptor.param_base = 11'd35;
    cmd.descriptor.expected_output_count = 17'd54;
    fill_tensor(ABI2_BUFFER_F1_P0, 20, 9, 1, 6, 29);
    for (t = 0; t < 3; t = t + 1)
      for (c = 0; c < 6; c = c + 1)
        weight_mem[24+t*6+c] = ((t*11+c*7)%13)-6;
    launch_and_wait(cmd, 54);

    // Transition block RESADD has only the broadcast F1 and spatial branches.
    // Distinct buffers/seeds make graph-order swaps observable.
    active_case = 6;
    cmd = '0;
    cmd.job_id = 16'h2006;
    cmd.op_tag = 7'd5;
    cmd.descriptor_index = 7'd5;
    cmd.descriptor.opcode = ABI2_OPCODE_RESADD;
    cmd.descriptor.engine = ABI2_ENGINE_NFU;
    cmd.descriptor.fuse_relu = 1'b1;
    cmd.descriptor.pad_mode = ABI2_PAD_MODE_VALID;
    cmd.descriptor.kernel_h_code = ABI2_KERNEL_CODE_K1;
    cmd.descriptor.kernel_w_code = ABI2_KERNEL_CODE_K1;
    cmd.descriptor.kernel_h = 3'd1;
    cmd.descriptor.kernel_w = 3'd1;
    cmd.descriptor.cin = 6'd7;
    cmd.descriptor.cout = 6'd7;
    cmd.descriptor.hin = 6'd3;
    cmd.descriptor.hout = 6'd3;
    cmd.descriptor.width = 7'd3;
    cmd.descriptor.src_sel = ABI2_BUFFER_ACT_DST;
    cmd.descriptor.dst_sel = ABI2_BUFFER_ACT_DST;
    cmd.descriptor.aux_sel = ABI2_BUFFER_F1_P1;
    cmd.descriptor.has_shortcut = 1'b0;
    cmd.descriptor.src_base = 13'd100;
    cmd.descriptor.dst_base = 13'd100;
    cmd.descriptor.param_base = 11'd43;
    cmd.descriptor.expected_output_count = 17'd63;
    fill_tensor(ABI2_BUFFER_ACT_DST, 100, 3, 3, 7, 31);
    fill_tensor(ABI2_BUFFER_F1_P1, 100, 3, 1, 7, 43);
    launch_and_wait(cmd, 63);

    // Classifier 5x5 uses VALID in H and SAME in W.  A non-line-aligned end
    // and unique tap/channel values cover all tap-major cached addresses.
    active_case = 7;
    cmd = '0;
    cmd.job_id = 16'h2007;
    cmd.op_tag = 7'd65;
    cmd.descriptor_index = 7'd65;
    cmd.descriptor.opcode = ABI2_OPCODE_DWCONV;
    cmd.descriptor.engine = ABI2_ENGINE_NFU;
    cmd.descriptor.fuse_bias = 1'b1;
    cmd.descriptor.pad_mode = ABI2_PAD_MODE_VALID_H_SAME_W;
    cmd.descriptor.kernel_h_code = ABI2_KERNEL_CODE_K5;
    cmd.descriptor.kernel_w_code = ABI2_KERNEL_CODE_K5;
    cmd.descriptor.kernel_h = 3'd5;
    cmd.descriptor.kernel_w = 3'd5;
    cmd.descriptor.cin = 6'd5;
    cmd.descriptor.cout = 6'd5;
    cmd.descriptor.hin = 6'd5;
    cmd.descriptor.hout = 6'd1;
    cmd.descriptor.width = 7'd7;
    cmd.descriptor.src_sel = ABI2_BUFFER_ACT_SRC;
    cmd.descriptor.dst_sel = ABI2_BUFFER_ACT_DST;
    cmd.descriptor.src_base = 13'd1200;
    cmd.descriptor.dst_base = 13'd1800;
    cmd.descriptor.weight_base = 13'd64;
    cmd.descriptor.weight_end = 14'd189;
    cmd.descriptor.param_base = 11'd51;
    cmd.descriptor.expected_output_count = 17'd35;
    fill_tensor(ABI2_BUFFER_ACT_SRC, 1200, 7, 5, 5, 47);
    for (t = 0; t < 25; t = t + 1)
      for (c = 0; c < 5; c = c + 1)
        weight_mem[64+t*5+c] = ((t*13+c*9)%17)-8;
    launch_and_wait(cmd, 35);
    cmd.descriptor.causal_w = 1'b1;
    active_case = 70;
    launch_and_wait(cmd, 35);
    cmd.descriptor.causal_w = 1'b0;
    $display("ABI2_CAUSAL_NFU_CLASSIFIER_PASS outputs=35 valid_h=1");

    // Flush after an accepted weight request but before its delayed response.
    // cmd_ready must remain low until the stale response has been consumed.
    active_case = 8;
    weight_response_delay_cfg = 6;
    launch(cmd);
    guard = 0;
    while (!weight_pending_q && guard < 1000) begin
      @(posedge clk_i);
      guard = guard + 1;
    end
    check(guard < 1000 && !weight_rsp_valid,
          "weight flush reached an outstanding delayed request");
    @(negedge clk_i);
    flush_i = 1'b1;
    @(posedge clk_i);
    #1;
    check(busy && !cmd_ready,
          "weight flush must enter response-drain state");
    check(!packet_valid && !completion_valid,
          "aborted weight command exposed architectural output");
    @(negedge clk_i);
    flush_i = 1'b0;
    wait_for_idle("weight stale-response drain");
    check(accepted_values == 0 && accepted_packets == 0,
          "aborted weight command emitted a packet");
    weight_response_delay_cfg = 0;
    active_case = 9;
    launch_and_wait(cmd, 35);

    // The same rule applies to an activation response.  Use AVGPOOL so no
    // unrelated weight transaction can hide the SPAD-drain behavior.
    active_case = 10;
    cmd = '0;
    cmd.job_id = 16'h2010;
    cmd.op_tag = 7'd8;
    cmd.descriptor_index = 7'd8;
    cmd.descriptor.opcode = ABI2_OPCODE_AVGPOOL_H;
    cmd.descriptor.engine = ABI2_ENGINE_NFU;
    cmd.descriptor.pad_mode = ABI2_PAD_MODE_VALID;
    cmd.descriptor.kernel_h_code = ABI2_KERNEL_CODE_K1;
    cmd.descriptor.kernel_w_code = ABI2_KERNEL_CODE_K1;
    cmd.descriptor.kernel_h = 3'd1;
    cmd.descriptor.kernel_w = 3'd1;
    cmd.descriptor.cin = 6'd5;
    cmd.descriptor.cout = 6'd5;
    cmd.descriptor.hin = 6'd3;
    cmd.descriptor.hout = 6'd1;
    cmd.descriptor.width = 7'd2;
    cmd.descriptor.src_sel = ABI2_BUFFER_ACT_DST;
    cmd.descriptor.dst_sel = ABI2_BUFFER_F1_P0;
    cmd.descriptor.src_base = 13'd300;
    cmd.descriptor.dst_base = 13'd400;
    cmd.descriptor.param_base = 11'd59;
    cmd.descriptor.expected_output_count = 17'd10;
    fill_tensor(ABI2_BUFFER_ACT_DST, 300, 2, 3, 5, 53);
    spad_response_delay_cfg = 6;
    launch(cmd);
    guard = 0;
    while (!spad_pending_q && guard < 1000) begin
      @(posedge clk_i);
      guard = guard + 1;
    end
    check(guard < 1000 && !spad_rsp_valid,
          "SPAD flush reached an outstanding delayed request");
    @(negedge clk_i);
    flush_i = 1'b1;
    @(posedge clk_i);
    #1;
    check(busy && !cmd_ready,
          "SPAD flush must enter response-drain state");
    check(!packet_valid && !completion_valid,
          "aborted SPAD command exposed architectural output");
    @(negedge clk_i);
    flush_i = 1'b0;
    wait_for_idle("SPAD stale-response drain");
    check(accepted_values == 0 && accepted_packets == 0,
          "aborted SPAD command emitted a packet");
    spad_response_delay_cfg = 0;
    active_case = 11;
    launch_and_wait(cmd, 10);

    // Legal production bounds cannot naturally overflow ACC32 for these
    // reductions.  Inject the boundary accumulator immediately before the
    // second A8 add to prove no wrapped packet escapes on a fault.
    active_case = 12;
    cmd = '0;
    cmd.job_id = 16'h2012;
    cmd.op_tag = 7'd12;
    cmd.descriptor_index = 7'd12;
    cmd.descriptor.opcode = ABI2_OPCODE_AVGPOOL_H;
    cmd.descriptor.engine = ABI2_ENGINE_NFU;
    cmd.descriptor.pad_mode = ABI2_PAD_MODE_VALID;
    cmd.descriptor.kernel_h_code = ABI2_KERNEL_CODE_K1;
    cmd.descriptor.kernel_w_code = ABI2_KERNEL_CODE_K1;
    cmd.descriptor.kernel_h = 3'd1;
    cmd.descriptor.kernel_w = 3'd1;
    cmd.descriptor.cin = 6'd1;
    cmd.descriptor.cout = 6'd1;
    cmd.descriptor.hin = 6'd2;
    cmd.descriptor.hout = 6'd1;
    cmd.descriptor.width = 7'd1;
    cmd.descriptor.src_sel = ABI2_BUFFER_ACT_SRC;
    cmd.descriptor.dst_sel = ABI2_BUFFER_F1_P0;
    cmd.descriptor.src_base = 13'd2500;
    cmd.descriptor.dst_base = 13'd250;
    cmd.descriptor.param_base = 11'd63;
    cmd.descriptor.expected_output_count = 17'd1;
    spad_mem[int'(ABI2_BUFFER_ACT_SRC)][0][2500] = 8'd1;
    spad_mem[int'(ABI2_BUFFER_ACT_SRC)][0][2501] = 8'd1;
    launch(cmd);
    guard = 0;
    while (!(spad_rsp_valid && (dut.reduction_index_q == 7'd1)) &&
           guard < 1000) begin
      @(negedge clk_i);
      guard = guard + 1;
    end
    check(guard < 1000, "ACC32 overflow injection point");
    // Test-only deposit at the response-before-capture negedge: the next
    // real A8=+1 addition must exceed INT32_MAX. Unlike forcing a private
    // combinational guard, this also tests a pipelined 33-bit candidate.
    dut.accumulator_q[0] = 32'sh7fff_ffff;
    @(posedge clk_i);
    #1;
    guard = 0;
    while (!completion_valid && guard < 1000) begin
      @(posedge clk_i);
      guard = guard + 1;
    end
    check(guard < 1000, "ACC32 overflow completion watchdog");
    check(completion.error_class == ABI2_RUNTIME_ERROR_NFU &&
          completion.error_detail == 8'h24,
          "ACC32 overflow returns NFU/no-wrap error");
    check(completion.produced_count == '0 &&
          accepted_values == 0 && accepted_packets == 0,
          "ACC32 overflow emitted wrapped output");
    wait_for_idle("ACC32 overflow completion");

    // Independent direct dot-product oracle above indexes taps by age, while
    // the DUT finite AGU uses the registered left padding. All dilations,
    // negative startup history, late valid history and channel tails are used.
    for (integer kw = 3; kw <= 5; kw = kw + 2) begin
      for (integer dlog = 0; dlog <= 3; dlog = dlog + 1) begin
        active_case = 100 + kw*4 + dlog;
        cmd = '0;
        cmd.job_id = 16'h2100 + active_case;
        cmd.op_tag = 7'd5;
        cmd.descriptor_index = 7'd5;
        cmd.descriptor.opcode = ABI2_OPCODE_DWCONV;
        cmd.descriptor.engine = ABI2_ENGINE_NFU;
        cmd.descriptor.pad_mode = ABI2_PAD_MODE_SAME_ZERO;
        cmd.descriptor.causal_w = 1'b1;
        cmd.descriptor.dilation_log2 = dlog;
        cmd.descriptor.kernel_h_code = ABI2_KERNEL_CODE_K1;
        cmd.descriptor.kernel_w_code = (kw == 3) ? ABI2_KERNEL_CODE_K3 : ABI2_KERNEL_CODE_K5;
        cmd.descriptor.kernel_h = 1;
        cmd.descriptor.kernel_w = kw;
        cmd.descriptor.cin = 5;
        cmd.descriptor.cout = 5;
        cmd.descriptor.hin = 1;
        cmd.descriptor.hout = 1;
        cmd.descriptor.width = 35;
        cmd.descriptor.src_sel = ABI2_BUFFER_F1_P0;
        cmd.descriptor.dst_sel = ABI2_BUFFER_F1_P1;
        cmd.descriptor.src_base = 0;
        cmd.descriptor.dst_base = 100;
        cmd.descriptor.weight_base = 256;
        cmd.descriptor.weight_end = 256 + kw*5;
        cmd.descriptor.param_base = 3;
        cmd.descriptor.expected_output_count = 175;
        fill_tensor(ABI2_BUFFER_F1_P0, 0, 35, 1, 5, 71 + dlog);
        for (t = 0; t < kw; t = t + 1)
          for (c = 0; c < 5; c = c + 1)
            weight_mem[256+t*5+c] = ((t*11+c*7)%13)-6;
        launch_and_wait(cmd, 175);
      end
    end
    $display("ABI2_CAUSAL_NFU_TEMPORAL_PASS cases=8 outputs=1400");

    check(packet_stall_cycles > 0,
          "packet ready/valid backpressure was exercised");
    check(weight_req_stall_cycles > 0,
          "weight-request backpressure was exercised");
    check(spad_req_stall_cycles > 0,
          "SPAD-request backpressure was exercised");
    check(completion_stall_cycles > 0,
          "completion backpressure was exercised");

    if (failures == 0) begin
      $display("abi2_nfu_engine_tb PASS");
      $finish;
    end
    $fatal(1, "abi2_nfu_engine_tb FAIL: %0d", failures);
  end

  initial begin
    #5000000;
    $fatal(1, "abi2_nfu_engine_tb timeout");
  end
endmodule
