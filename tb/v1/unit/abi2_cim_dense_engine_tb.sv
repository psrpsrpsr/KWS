`timescale 1ns/1ps
`ifndef USE_SDCIM_CORE
`include "tb/v1/models/abi2_cim_macro_model.sv"
`endif

module abi2_cim_dense_engine_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;
  import kws_macro_profile_pkg::*;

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
  logic completion_valid;
  logic completion_ready;
  abi2_engine_completion_t completion;
  logic busy;
  logic [31:0] program_count;
  logic [31:0] compute_count;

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

  logic macro_cim_en;
  logic [4:0] macro_row;
  logic [XIN_WIDTH-1:0] macro_xin;
  logic macro_signed;
  logic [7:0] macro_reuse;
  logic macro_compute_ready;
  logic [ACC_OUT_WIDTH-1:0] macro_acc;
  logic macro_acc_valid;
  logic macro_global_en;
  logic macro_global_mode;
  logic [GLOBAL_ADDR_W-1:0] macro_global_addr;
  logic [GLOBAL_DATA_W-1:0] macro_global_data;
  logic [GLOBAL_BWEN_W-1:0] macro_global_bwen;
  logic macro_global_ready;
  logic macro_global_done;
  logic macro_err_valid;
  logic [3:0] macro_err_code;

  logic [7:0] logical_weight [0:WEIGHT_BYTES-1];
  logic [7:0] spad_mem [0:3][0:ACTIVATION_ENTRIES_PER_BANK-1];
  logic [31:0] cycle_q;
  integer failures;
  integer accepted_values;
  integer accepted_packets;
  integer observed_programs;
  integer observed_computes;
  integer observed_spad_requests;
  integer active_case;
  abi2_op_command_t active_cmd;

  logic hold_weight_req_q;
  logic [8:0] hold_weight_row_q;
  logic hold_spad_req_q;
  abi2_buffer_e hold_spad_buffer_q;
  logic [3:0] hold_spad_lanes_q;
  logic [3:0][12:0] hold_spad_addr_q;
  logic hold_packet_q;
  abi2_acc32_packet_t hold_packet_data_q;
  logic hold_completion_q;
  abi2_engine_completion_t hold_completion_data_q;

  abi2_cim_dense_engine dut (
    .clk_i(clk_i), .rst_ni(rst_ni), .flush_i(flush_i),
    .hard_flush_i(hard_flush_i),
    .cmd_valid_i(cmd_valid), .cmd_ready_o(cmd_ready), .cmd_i(cmd),
    .packet_valid_o(packet_valid), .packet_ready_i(packet_ready),
    .packet_o(packet),
    .completion_valid_o(completion_valid),
    .completion_ready_i(completion_ready), .completion_o(completion),
    .busy_o(busy), .macro_program_count_o(program_count),
    .macro_compute_count_o(compute_count),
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
    .spad_rd_rsp_bounds_error_i(spad_rsp_error),
    .macro_cim_en_o(macro_cim_en),
    .macro_cim_row_addr_o(macro_row), .macro_xin_o(macro_xin),
    .macro_wsignd_cfg_o(macro_signed),
    .macro_reuse_count_cfg_o(macro_reuse),
    .macro_compute_ready_i(macro_compute_ready),
    .macro_acc_out_i(macro_acc), .macro_acc_valid_i(macro_acc_valid),
    .macro_global_rw_en_o(macro_global_en),
    .macro_global_rw_mode_o(macro_global_mode),
    .macro_global_row_addr_o(macro_global_addr),
    .macro_global_wdata_o(macro_global_data),
    .macro_global_bwen_o(macro_global_bwen),
    .macro_global_ready_i(macro_global_ready),
    .macro_global_done_i(macro_global_done),
    .macro_err_valid_i(macro_err_valid),
    .macro_err_code_i(macro_err_code)
  );

`ifdef USE_SDCIM_CORE
  abi2_sdcim_core #(
    .ARCH_BASELINE_PAR(1'b0),
    .SPARSE_OPT_EN(1'b1),
    .USE_LATCH_SCM(1'b0)
  ) macro_model (
`else
  abi2_cim_macro_model macro_model (
`endif
    .clk_i(clk_i), .rst_ni(rst_ni && !hard_flush_i),
    .cim_en_i(macro_cim_en), .cim_row_addr_i(macro_row),
    .xin_i(macro_xin), .wsignd_cfg_i(macro_signed),
    .reuse_count_cfg_i(macro_reuse),
    .compute_ready_o(macro_compute_ready),
    .acc_out_o(macro_acc), .acc_valid_o(macro_acc_valid),
    .global_rw_en_i(macro_global_en),
    .global_rw_mode_i(macro_global_mode),
    .global_row_addr_i(macro_global_addr),
    .global_wdata_i(macro_global_data),
    .global_bwen_i(macro_global_bwen),
    .global_ready_o(macro_global_ready),
    .global_done_o(macro_global_done),
    .err_valid_o(macro_err_valid), .err_code_o(macro_err_code)
  );

  assign completion_ready = cycle_q[2:0] != 3'b101;
  assign weight_rsp_error = 1'b0;
  assign spad_rsp_error = 1'b0;
  // Deterministic request and packet stalls exercise held-payload behavior.
  assign weight_req_ready = !weight_rsp_valid && (cycle_q[1:0] != 2'b01);
  assign spad_req_ready = !spad_rsp_valid && (cycle_q[2:0] != 3'b011);
  assign packet_ready = cycle_q[1:0] != 2'b10;

  function automatic integer signed source_value(
    input integer c, input integer h, input integer w
  );
    integer groups;
    integer bank;
    integer address;
    begin
      groups = (int'(active_cmd.descriptor.cin) + 3) / 4;
      bank = c & 3;
      address = int'(active_cmd.descriptor.src_base) +
                (w*int'(active_cmd.descriptor.hin) + h)*groups + c/4;
      source_value = $signed(spad_mem[bank][address]);
    end
  endfunction

  function automatic integer signed expected_dot(
    input integer oc, input integer position
  );
    integer w;
    integer h;
    integer th;
    integer tw;
    integer ic;
    integer ih;
    integer iw;
    integer pad_h;
    integer pad_w;
    integer dilation;
    integer k;
    integer weight_address;
    integer signed sum;
    integer signed x;
    integer signed wt;
    begin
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
      sum = 0;
      k = 0;
      for (th = 0; th < int'(active_cmd.descriptor.kernel_h); th = th + 1)
        for (tw = 0; tw < int'(active_cmd.descriptor.kernel_w); tw = tw + 1)
          for (ic = 0; ic < int'(active_cmd.descriptor.cin); ic = ic + 1) begin
            ih = h*(active_cmd.descriptor.stride_h_2 ? 2 : 1) +
                 th*dilation - pad_h;
            iw = active_cmd.descriptor.causal_w ?
                 w - (int'(active_cmd.descriptor.kernel_w)-1-tw)*dilation :
                 w*(active_cmd.descriptor.stride_w_2 ? 2 : 1) +
                 tw*dilation - pad_w;
            x = 0;
            if ((ih >= 0) && (ih < int'(active_cmd.descriptor.hin)) &&
                (iw >= 0) && (iw < int'(active_cmd.descriptor.width)))
              x = source_value(ic, ih, iw);
            weight_address = int'(active_cmd.descriptor.weight_base) +
                             oc *
                             (int'(active_cmd.descriptor.kernel_h) *
                              int'(active_cmd.descriptor.kernel_w) *
                              int'(active_cmd.descriptor.cin)) + k;
            wt = $signed(logical_weight[weight_address]);
            sum = sum + x*wt;
            k = k + 1;
          end
      expected_dot = sum;
    end
  endfunction

  function automatic integer signed expected_xin(
    input integer position, input integer k_index
  );
    integer k_total;
    integer tap_index;
    integer ic;
    integer th;
    integer tw;
    integer h;
    integer w;
    integer ih;
    integer iw;
    integer pad_h;
    integer pad_w;
    integer dilation;
    begin
      k_total = int'(active_cmd.descriptor.kernel_h) *
                int'(active_cmd.descriptor.kernel_w) *
                int'(active_cmd.descriptor.cin);
      expected_xin = 0;
      if (k_index < k_total) begin
        ic = k_index % int'(active_cmd.descriptor.cin);
        tap_index = k_index / int'(active_cmd.descriptor.cin);
        tw = tap_index % int'(active_cmd.descriptor.kernel_w);
        th = tap_index / int'(active_cmd.descriptor.kernel_w);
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
        ih = h*(active_cmd.descriptor.stride_h_2 ? 2 : 1) +
             th*dilation - pad_h;
        iw = active_cmd.descriptor.causal_w ?
             w - (int'(active_cmd.descriptor.kernel_w)-1-tw)*dilation :
             w*(active_cmd.descriptor.stride_w_2 ? 2 : 1) +
             tw*dilation - pad_w;
        if ((ih >= 0) && (ih < int'(active_cmd.descriptor.hin)) &&
            (iw >= 0) && (iw < int'(active_cmd.descriptor.width))) begin
          expected_xin = source_value(ic, ih, iw);
        end
      end
    end
  endfunction

  function automatic integer expected_spad_reads(
    input abi2_op_command_t command
  );
    integer w;
    integer h;
    integer th;
    integer tw;
    integer ih;
    integer iw;
    integer pad_h;
    integer pad_w;
    integer dilation;
    integer valid_taps;
    begin
      dilation = 1 << command.descriptor.dilation_log2;
      pad_h = 0;
      pad_w = 0;
      if (command.descriptor.pad_mode == ABI2_PAD_MODE_SAME_ZERO) begin
        pad_h = dilation*(int'(command.descriptor.kernel_h)-1)/2;
        pad_w = dilation*(int'(command.descriptor.kernel_w)-1)/2;
      end else if (command.descriptor.pad_mode ==
                   ABI2_PAD_MODE_VALID_H_SAME_W) begin
        pad_w = dilation*(int'(command.descriptor.kernel_w)-1)/2;
      end
      valid_taps = 0;
      for (w = 0; w < int'(command.descriptor.width); w = w + 1)
        for (h = 0; h < int'(command.descriptor.hout); h = h + 1)
          for (th = 0; th < int'(command.descriptor.kernel_h); th = th + 1)
            for (tw = 0; tw < int'(command.descriptor.kernel_w); tw = tw + 1) begin
              ih = h*(command.descriptor.stride_h_2 ? 2 : 1) +
                   th*dilation - pad_h;
              iw = command.descriptor.causal_w ?
                   w - (int'(command.descriptor.kernel_w)-1-tw)*dilation :
                   w*(command.descriptor.stride_w_2 ? 2 : 1) +
                   tw*dilation - pad_w;
              if ((ih >= 0) && (ih < int'(command.descriptor.hin)) &&
                  (iw >= 0) && (iw < int'(command.descriptor.width))) begin
                valid_taps = valid_taps + int'(command.descriptor.cin);
              end
            end
      expected_spad_reads = valid_taps *
          ((int'(command.descriptor.cout) + CIM_M-1) / CIM_M);
    end
  endfunction

  task automatic check(input logic condition, input string message);
    begin
      if (condition !== 1'b1) begin
        $display("FAIL: %s @%0t", message, $time);
        failures = failures + 1;
      end
    end
  endtask

  always_ff @(posedge clk_i or negedge rst_ni) begin : p_memory_models
    integer byte_index;
    integer lane;
    if (!rst_ni || hard_flush_i) begin
      cycle_q <= '0;
      weight_rsp_valid <= 1'b0;
      weight_rsp_data <= '0;
      spad_rsp_valid <= 1'b0;
      spad_rsp_lanes <= '0;
      spad_rsp_data <= '0;
    end else begin
      cycle_q <= cycle_q + 1'b1;
      if (weight_rsp_valid && weight_rsp_ready) weight_rsp_valid <= 1'b0;
      if (weight_req_valid && weight_req_ready) begin
        weight_rsp_valid <= 1'b1;
        for (byte_index = 0; byte_index < 16; byte_index = byte_index + 1)
          weight_rsp_data[byte_index*8 +: 8] <=
              logical_weight[int'(weight_req_row)*16 + byte_index];
      end
      if (spad_rsp_valid && spad_rsp_ready) spad_rsp_valid <= 1'b0;
      if (spad_req_valid && spad_req_ready) begin
        spad_rsp_valid <= 1'b1;
        spad_rsp_lanes <= spad_req_lanes;
        spad_rsp_data <= '0;
        for (lane = 0; lane < 4; lane = lane + 1)
          if (spad_req_lanes[lane])
            spad_rsp_data[lane] <= spad_mem[lane][spad_req_addr[lane]];
      end
    end
  end

  // Testbench counters are also cleared by launch_and_wait between commands,
  // so use a plain clocked process rather than always_ff's single-driver rule.
  always @(posedge clk_i) begin : p_scoreboard
    integer lane;
    integer oc;
    integer position;
    integer expected;
    integer expected_packets;
    integer packet_remainder;
    integer group8;
    integer group_outputs;
    integer packets_per_position;
    integer packets_in_group;
    integer expected_oc_base;
    integer expected_dst;
    integer k_total;
    integer icp;
    integer k0;
    integer k1;
    integer expected_byte;
    logic packet_location_found;

    if (rst_ni && spad_req_valid && spad_req_ready) begin
      check(spad_req_buffer == active_cmd.descriptor.src_sel,
            "SPAD gather uses frozen source buffer");
      check((spad_req_lanes != 0) &&
            ((spad_req_lanes & (spad_req_lanes - 1'b1)) == 0),
            "SPAD gather issues exactly one channel lane");
      observed_spad_requests = observed_spad_requests + 1;
    end

    if (rst_ni && macro_global_en) begin
      k_total = int'(active_cmd.descriptor.kernel_h) *
                int'(active_cmd.descriptor.kernel_w) *
                int'(active_cmd.descriptor.cin);
      group8 = observed_programs / ICP_COUNT;
      icp = observed_programs % ICP_COUNT;
      k0 = 2*icp;
      k1 = k0 + 1;
      check(macro_global_mode, "Macro global operation is a write");
      check(macro_global_bwen == '0,
            "Macro programs/clears every M8 byte");
      check(int'(macro_global_addr) == icp*18,
            "N64/M8/R18 global row mapping");
      for (lane = 0; lane < CIM_M; lane = lane + 1) begin
        oc = group8*CIM_M + lane;
        expected_byte = 0;
        if ((oc < int'(active_cmd.descriptor.cout)) && (k0 < k_total))
          expected_byte = logical_weight[
              int'(active_cmd.descriptor.weight_base) + oc*k_total + k0];
        check(macro_global_data[(2*lane)*8 +: 8] === expected_byte[7:0],
              $sformatf("program lane%0d K%0d", lane, k0));
        expected_byte = 0;
        if ((oc < int'(active_cmd.descriptor.cout)) && (k1 < k_total))
          expected_byte = logical_weight[
              int'(active_cmd.descriptor.weight_base) + oc*k_total + k1];
        check(macro_global_data[(2*lane+1)*8 +: 8] === expected_byte[7:0],
              $sformatf("program lane%0d K%0d", lane, k1));
      end
      observed_programs = observed_programs + 1;
    end

    if (rst_ni && macro_cim_en) begin
      position = observed_computes %
                 (int'(active_cmd.descriptor.width) *
                  int'(active_cmd.descriptor.hout));
      check(macro_compute_ready, "cim_en is qualified by compute_ready");
      check(macro_row == 0, "dense engine uses Macro row zero");
      check(macro_signed && (macro_reuse == 0),
            "signed single-result Macro mode");
      for (k0 = 0; k0 < CIM_N; k0 = k0 + 1) begin
        expected = expected_xin(position, k0);
        check($signed(macro_xin[k0*8 +: 8]) == expected,
              $sformatf("case%0d position%0d xin K%0d",
                        active_case, position, k0));
      end
      observed_computes = observed_computes + 1;
    end

    if (rst_ni && packet_valid && packet_ready) begin
      packet_remainder = accepted_packets;
      packet_location_found = 1'b0;
      position = 0;
      expected_oc_base = 0;
      for (group8 = 0; group8 < (32/CIM_M); group8 = group8 + 1) begin
        group_outputs = int'(active_cmd.descriptor.cout) - group8*CIM_M;
        if (group_outputs > CIM_M) group_outputs = CIM_M;
        if (group_outputs < 0) group_outputs = 0;
        packets_per_position = (group_outputs + 3) / 4;
        packets_in_group = packets_per_position *
                           int'(active_cmd.descriptor.width) *
                           int'(active_cmd.descriptor.hout);
        if (!packet_location_found && (packet_remainder < packets_in_group)) begin
          position = packet_remainder / packets_per_position;
          expected_oc_base = group8*CIM_M +
              (packet_remainder % packets_per_position)*4;
          packet_location_found = 1'b1;
        end else if (!packet_location_found) begin
          packet_remainder = packet_remainder - packets_in_group;
        end
      end
      check(packet_location_found, "packet count stays within command shape");
      accepted_packets = accepted_packets + 1;
      expected_packets = int'(active_cmd.descriptor.width) *
                         int'(active_cmd.descriptor.hout) *
                         ((int'(active_cmd.descriptor.cout) + 3) / 4);
      check(packet.last_elem == (accepted_packets == expected_packets),
            "last_elem marks only the final packet");
      for (lane = 0; lane < 4; lane = lane + 1) begin
        oc = expected_oc_base + lane;
        check(packet.lane_valid[lane] ==
              (oc < int'(active_cmd.descriptor.cout)),
              "Cout tail lane mask");
        if (oc < int'(active_cmd.descriptor.cout)) begin
          check(int'(packet.oc[lane]) == oc,
                "packet OC order and SPAD lane mapping");
          expected_dst = int'(active_cmd.descriptor.dst_base) +
                         position *
                         ((int'(active_cmd.descriptor.cout) + 3) / 4) +
                         oc/4;
          check(int'(packet.dst_addr[lane]) == expected_dst,
                "WHC/C4 destination address");
          expected = expected_dot(oc, position);
          check($signed(packet.lane_data[lane]) == expected,
                $sformatf("case%0d oc%0d pos%0d accumulator", active_case,
                          oc, position));
          check(int'(packet.param_index[lane]) ==
                int'(active_cmd.descriptor.param_base) + 1 + oc,
                "AFFINE parameter index");
          check(int'(packet.h) ==
                position % int'(active_cmd.descriptor.hout),
                "packet height tag");
          accepted_values = accepted_values + 1;
        end
      end
    end
  end

  // Standard ready/valid sources must hold both valid and payload across a
  // consumer stall.  Flush is an explicit cancellation boundary.
  always @(posedge clk_i or negedge rst_ni) begin : p_stability
    if (!rst_ni || hard_flush_i) begin
      hold_weight_req_q = 1'b0;
      hold_spad_req_q = 1'b0;
      hold_packet_q = 1'b0;
      hold_completion_q = 1'b0;
    end else if (flush_i) begin
      hold_weight_req_q = 1'b0;
      hold_spad_req_q = 1'b0;
      hold_packet_q = 1'b0;
      hold_completion_q = 1'b0;
    end else begin
      if (hold_weight_req_q) begin
        check(weight_req_valid, "weight request valid held under stall");
        check(weight_req_row === hold_weight_row_q,
              "weight request row held under stall");
      end
      if (hold_spad_req_q) begin
        check(spad_req_valid, "SPAD request valid held under stall");
        check((spad_req_buffer === hold_spad_buffer_q) &&
              (spad_req_lanes === hold_spad_lanes_q) &&
              (spad_req_addr === hold_spad_addr_q),
              "SPAD request payload held under stall");
      end
      if (hold_packet_q) begin
        check(packet_valid, "packet valid held under stall");
        check(packet === hold_packet_data_q,
              "packet payload held under stall");
      end
      if (hold_completion_q) begin
        check(completion_valid, "completion valid held under stall");
        check(completion === hold_completion_data_q,
              "completion payload held under stall");
      end

      hold_weight_req_q = weight_req_valid && !weight_req_ready;
      hold_weight_row_q = weight_req_row;
      hold_spad_req_q = spad_req_valid && !spad_req_ready;
      hold_spad_buffer_q = spad_req_buffer;
      hold_spad_lanes_q = spad_req_lanes;
      hold_spad_addr_q = spad_req_addr;
      hold_packet_q = packet_valid && !packet_ready;
      hold_packet_data_q = packet;
      hold_completion_q = completion_valid && !completion_ready;
      hold_completion_data_q = completion;
    end
  end

  task automatic drive_command(input abi2_op_command_t command);
    begin
      @(negedge clk_i);
      cmd = command;
      cmd_valid = 1'b1;
      do @(posedge clk_i); while (!cmd_ready);
      @(negedge clk_i);
      cmd_valid = 1'b0;
    end
  endtask

  task automatic launch_and_wait(
    input abi2_op_command_t command,
    input integer expected_values
  );
    integer expected_programs,expected_computes;
    begin
      expected_programs=((int'(command.descriptor.cout)+CIM_M-1)/CIM_M)*ICP_COUNT;
      expected_computes=((int'(command.descriptor.cout)+CIM_M-1)/CIM_M)*int'(command.descriptor.width)*int'(command.descriptor.hout);
      active_cmd = command;
      accepted_values = 0;
      accepted_packets = 0;
      observed_programs = 0;
      observed_computes = 0;
      observed_spad_requests = 0;
      drive_command(command);
      while (!completion_valid) @(negedge clk_i);
      check(completion.error_class == ABI2_RUNTIME_ERROR_NONE,
            "CIM completion status");
      check(int'(completion.produced_count) == expected_values,
            "CIM completion produced count");
      check(accepted_values == expected_values, "accepted output values");
      check(int'(program_count) == expected_programs,
            "Macro program pulse count");
      check(int'(compute_count) == expected_computes,
            "Macro compute pulse count");
      check(observed_programs == expected_programs,
            "observed Macro program count");
      check(observed_computes == expected_computes,
            "observed Macro compute count");
      check(observed_spad_requests == expected_spad_reads(command),
            "padding taps issue no SPAD request");
      check(accepted_packets ==
            int'(command.descriptor.width) *
            int'(command.descriptor.hout) *
            ((int'(command.descriptor.cout) + 3) / 4),
            "accepted packet count");
      while (!(completion_valid && completion_ready)) @(posedge clk_i);
      @(negedge clk_i);
    end
  endtask


  // Cancel after an accepted request, while its responder cancels in the same
  // domain. Check silence, then reuse the original integer-dot-product test.
  task automatic hard_cancel_boundary(input abi2_op_command_t command,
                                       input integer boundary);
    integer guard;
    logic hit;
    begin
      active_cmd = command;
      accepted_values = 0; accepted_packets = 0;
      observed_programs = 0; observed_computes = 0;
      observed_spad_requests = 0;
      drive_command(command);
      guard = 0; hit = 0;
      while (!hit && guard < 10000) begin
        @(posedge clk_i);
        case (boundary)
          0: hit = weight_req_valid && weight_req_ready;
          1: hit = spad_req_valid && spad_req_ready;
          2: hit = macro_global_en && macro_global_ready;
          3: hit = macro_cim_en && macro_compute_ready;
        endcase
        guard = guard + 1;
      end
      check(hit, "hard cancel accepted-request boundary observed");
      #1 hard_flush_i = 1;
      #1;
      check(!weight_rsp_ready && !spad_rsp_ready &&
            !macro_cim_en && !macro_global_en &&
            !packet_valid && !completion_valid,
            "hard cancel gates handshakes immediately");
      repeat (4) @(negedge clk_i);
      hard_flush_i = 0;
      repeat (12) begin
        @(negedge clk_i);
        check(cmd_ready && !busy && !packet_valid && !completion_valid &&
              !weight_req_valid && !spad_req_valid,
              "hard cancel no orphan drain or ghost output");
      end
      launch_and_wait(command, 60);
    end
  endtask

  task automatic abort_on_weight_response(input abi2_op_command_t command);
    begin
      active_cmd = command;
      accepted_values = 0;
      accepted_packets = 0;
      observed_programs = 0;
      observed_computes = 0;
      observed_spad_requests = 0;
      drive_command(command);
      wait (weight_rsp_valid);
      #1 flush_i = 1'b1;
      while (busy) @(posedge clk_i);
      @(negedge clk_i);
      flush_i = 1'b0;
      #1;
      check(!weight_rsp_valid, "flush drains accepted weight response");
      check(cmd_ready, "command ready after weight-response abort");
      check(!completion_valid, "abort does not publish completion");
    end
  endtask

  task automatic abort_on_spad_response(input abi2_op_command_t command);
    begin
      active_cmd = command;
      accepted_values = 0;
      accepted_packets = 0;
      observed_programs = 0;
      observed_computes = 0;
      observed_spad_requests = 0;
      drive_command(command);
      wait (spad_rsp_valid);
      #1 flush_i = 1'b1;
      while (busy) @(posedge clk_i);
      @(negedge clk_i);
      flush_i = 1'b0;
      #1;
      check(!spad_rsp_valid, "flush drains accepted SPAD response");
      check(cmd_ready, "command ready after SPAD-response abort");
      check(!completion_valid, "SPAD abort does not publish completion");
    end
  endtask

  // A captured weight line has no external owner while its bytes are being
  // transposed into the private banks. Cancellation must discard partial bank
  // contents without waiting for another response or publishing a completion.
  task automatic abort_during_weight_scatter(input abi2_op_command_t command);
    begin
      active_cmd = command;
      accepted_values = 0;accepted_packets = 0;observed_programs = 0;
      observed_computes = 0;observed_spad_requests = 0;
      drive_command(command);
      // The first line starts at offset 15 in this case. Wait for line two so
      // the four following cycles transpose real bytes, not just head padding.
      for(integer line_number=0;line_number<2;line_number=line_number+1)
        do @(posedge clk_i);while(!(weight_rsp_valid && weight_rsp_ready));
      repeat(4) @(negedge clk_i);
      check(busy && !weight_req_valid && !weight_rsp_valid &&
            observed_programs == 0 && observed_spad_requests == 0,
            "weight transpose has only private state before abort");
      flush_i = 1'b1;
      repeat(2) @(negedge clk_i);
      flush_i = 1'b0;
      #1;
      check(cmd_ready && !busy && !completion_valid && !packet_valid &&
            !weight_rsp_valid && !spad_rsp_valid,
            "partial weight transpose abort leaves no response owner");
    end
  endtask

  task automatic abort_on_macro_result(input abi2_op_command_t command);
    begin
      active_cmd = command;
      accepted_values = 0;
      accepted_packets = 0;
      observed_programs = 0;
      observed_computes = 0;
      observed_spad_requests = 0;
      drive_command(command);
      do @(posedge clk_i); while (!macro_cim_en);
      #1 flush_i = 1'b1;
      while (busy) @(posedge clk_i);
      @(negedge clk_i);
      flush_i = 1'b0;
      #1;
      check(!macro_acc_valid, "flush drains unbackpressurable Macro result");
      check(cmd_ready, "command ready after Macro-result abort");
      check(!packet_valid && !completion_valid,
            "Macro abort publishes neither packet nor completion");
    end
  endtask

  task automatic launch_expect_k_error(input abi2_op_command_t command);
    begin
      active_cmd = command;
      accepted_values = 0;
      accepted_packets = 0;
      observed_programs = 0;
      observed_computes = 0;
      observed_spad_requests = 0;
      drive_command(command);
      while (!completion_valid) @(negedge clk_i);
      check(completion.error_class == ABI2_RUNTIME_ERROR_CIM,
            "K>64 reports CIM error");
      check(completion.error_detail == 8'h02,
            "K>64 error detail");
      check((completion.produced_count == 0) &&
            (program_count == 0) && (compute_count == 0),
            "K>64 has no engine side effect");
      while (!(completion_valid && completion_ready)) @(posedge clk_i);
      @(negedge clk_i);
    end
  endtask

  initial begin : p_test
    integer bank;
    integer address;
    integer w;
    integer h;
    integer c;
    integer oc;
    integer k;
    integer value;
    failures = 0;
    accepted_values = 0;
    accepted_packets = 0;
    observed_programs = 0;
    observed_computes = 0;
    observed_spad_requests = 0;
    active_case = 0;
    cmd_valid = 1'b0;
    cmd = '0;
    for (bank = 0; bank < 4; bank = bank + 1)
      for (address = 0; address < ACTIVATION_ENTRIES_PER_BANK;
           address = address + 1)
        spad_mem[bank][address] = '0;
    for (address = 0; address < WEIGHT_BYTES; address = address + 1)
      logical_weight[address] = '0;

    repeat (4) @(posedge clk_i);
    rst_ni = 1'b1;
    repeat (2) @(posedge clk_i);

    // PW 1x1: Cout=10 forces two M8 weight groups and both packet halves.
    active_case = 1;
    cmd = '0;
    cmd.job_id = 16'h1001;
    cmd.op_tag = 7'd4;
    cmd.descriptor_index = 7'd4;
    cmd.descriptor.opcode = ABI2_OPCODE_PWCONV;
    cmd.descriptor.engine = ABI2_ENGINE_CIM;
    cmd.descriptor.pad_mode = ABI2_PAD_MODE_VALID;
    cmd.descriptor.kernel_h_code = ABI2_KERNEL_CODE_K1;
    cmd.descriptor.kernel_w_code = ABI2_KERNEL_CODE_K1;
    cmd.descriptor.kernel_h = 3'd1;
    cmd.descriptor.kernel_w = 3'd1;
    cmd.descriptor.cin = 6'd5;
    cmd.descriptor.cout = 6'd10;
    cmd.descriptor.hin = 6'd2;
    cmd.descriptor.hout = 6'd2;
    cmd.descriptor.width = 7'd3;
    cmd.descriptor.src_sel = ABI2_BUFFER_ACT_SRC;
    cmd.descriptor.dst_sel = ABI2_BUFFER_ACT_DST;
    cmd.descriptor.src_base = 13'd0;
    cmd.descriptor.dst_base = 13'd100;
    cmd.descriptor.weight_base = 13'd0;
    cmd.descriptor.weight_end = 14'd50;
    cmd.descriptor.param_base = 11'd0;
    cmd.descriptor.expected_output_count = 17'd60;
    for (w = 0; w < 3; w = w + 1)
      for (h = 0; h < 2; h = h + 1)
        for (c = 0; c < 5; c = c + 1) begin
          bank = c & 3;
          address = (w*2+h)*2 + c/4;
          spad_mem[bank][address] = (w*17 + h*7 + c*3 - 19);
        end
    for (oc = 0; oc < 10; oc = oc + 1)
      for (k = 0; k < 5; k = k + 1) begin
        value = ((oc*5 + k*3) % 13) - 6;
        logical_weight[oc*5+k] = value;
      end
    for (integer boundary = 0; boundary < 4; boundary = boundary + 1)
      hard_cancel_boundary(cmd, boundary);
    $display("ABI2_CIM_HARD_CANCEL_PASS cases=4 recovery=4");
    abort_on_weight_response(cmd);
    launch_and_wait(cmd, 60);

    // Header-like K5x5 SAME/stride-H2 validates padding suppression/gather.
    active_case = 2;
    cmd = '0;
    cmd.job_id = 16'h1002;
    cmd.op_tag = 7'd0;
    cmd.descriptor_index = 7'd0;
    cmd.descriptor.opcode = ABI2_OPCODE_CONV2D;
    cmd.descriptor.engine = ABI2_ENGINE_CIM;
    cmd.descriptor.pad_mode = ABI2_PAD_MODE_SAME_ZERO;
    cmd.descriptor.stride_h_2 = 1'b1;
    cmd.descriptor.kernel_h_code = ABI2_KERNEL_CODE_K5;
    cmd.descriptor.kernel_w_code = ABI2_KERNEL_CODE_K5;
    cmd.descriptor.kernel_h = 3'd5;
    cmd.descriptor.kernel_w = 3'd5;
    cmd.descriptor.cin = 6'd1;
    cmd.descriptor.cout = 6'd3;
    cmd.descriptor.hin = 6'd5;
    cmd.descriptor.hout = 6'd3;
    cmd.descriptor.width = 7'd4;
    cmd.descriptor.src_sel = ABI2_BUFFER_ACT_SRC;
    cmd.descriptor.dst_sel = ABI2_BUFFER_ACT_DST;
    cmd.descriptor.src_base = 13'd500;
    cmd.descriptor.dst_base = 13'd700;
    cmd.descriptor.weight_base = 13'd64;
    cmd.descriptor.weight_end = 14'd139;
    cmd.descriptor.param_base = 11'd64;
    cmd.descriptor.expected_output_count = 17'd36;
    for (w = 0; w < 4; w = w + 1)
      for (h = 0; h < 5; h = h + 1)
        spad_mem[0][500 + w*5+h] = w*9 + h*4 - 17;
    for (oc = 0; oc < 3; oc = oc + 1)
      for (k = 0; k < 25; k = k + 1)
        logical_weight[64+oc*25+k] = ((oc*11+k*5) % 9)-4;
    abort_during_weight_scatter(cmd);
    abort_on_spad_response(cmd);
    abort_on_macro_result(cmd);
    launch_and_wait(cmd, 36);
    active_case = 20;
    cmd.descriptor.causal_w = 1'b1;
    launch_and_wait(cmd, 36);
    $display("ABI2_CAUSAL_CIM_HEAD_PASS outputs=36 same_h_stride2=1");

    // Temporal K3 at every production dilation, with asymmetric tap weights,
    // explicitly exercises left history and the current/rightmost tap.
    cmd.descriptor.kernel_h_code = ABI2_KERNEL_CODE_K1;
    cmd.descriptor.kernel_w_code = ABI2_KERNEL_CODE_K3;
    cmd.descriptor.kernel_h = 1;
    cmd.descriptor.kernel_w = 3;
    cmd.descriptor.stride_h_2 = 1'b0;
    cmd.descriptor.hin = 1;
    cmd.descriptor.hout = 1;
    cmd.descriptor.width = 35;
    cmd.descriptor.expected_output_count = 105;
    cmd.descriptor.weight_end = 73;
    for (w = 0; w < 35; w = w + 1)
      spad_mem[0][500+w] = ((w*11)%71)-35;
    for (oc = 0; oc < 3; oc = oc + 1)
      for (k = 0; k < 3; k = k + 1)
        logical_weight[64+oc*3+k] = ((oc*7+k*3)%9)-4;
    for (integer dlog = 0; dlog <= 3; dlog = dlog + 1) begin
      active_case = 30 + dlog;
      cmd.descriptor.dilation_log2 = dlog;
      launch_and_wait(cmd, 105);
    end
    $display("ABI2_CAUSAL_CIM_TEMPORAL_PASS cases=4 outputs=420");

    // K63 exercises the last even bank row and zeroes the final odd K tail.
    // Base offset 15 crosses a line immediately; Cout9 then reloads a second
    // group with seven invalid OC banks after the first group's 504 bytes.
    active_case = 4;
    cmd = '0;
    cmd.job_id = 16'h1004;cmd.op_tag = 7'd11;cmd.descriptor_index = 7'd11;
    cmd.descriptor.opcode = ABI2_OPCODE_CONV2D;
    cmd.descriptor.engine = ABI2_ENGINE_CIM;
    cmd.descriptor.pad_mode = ABI2_PAD_MODE_SAME_ZERO;
    cmd.descriptor.kernel_h_code = ABI2_KERNEL_CODE_K3;
    cmd.descriptor.kernel_w_code = ABI2_KERNEL_CODE_K3;
    cmd.descriptor.kernel_h = 3;cmd.descriptor.kernel_w = 3;
    cmd.descriptor.cin = 7;cmd.descriptor.cout = 9;
    cmd.descriptor.hin = 3;cmd.descriptor.hout = 3;cmd.descriptor.width = 3;
    cmd.descriptor.src_sel = ABI2_BUFFER_ACT_SRC;cmd.descriptor.dst_sel = ABI2_BUFFER_ACT_DST;
    cmd.descriptor.src_base = 1200;cmd.descriptor.dst_base = 1800;
    cmd.descriptor.weight_base = 4095;cmd.descriptor.weight_end = 4662;
    cmd.descriptor.param_base = 192;cmd.descriptor.expected_output_count = 81;
    for(w=0;w<3;w=w+1)for(h=0;h<3;h=h+1)for(c=0;c<7;c=c+1)
      spad_mem[c%4][1200+(w*3+h)*2+c/4] = (w*23+h*11+c*7)-51;
    for(oc=0;oc<9;oc=oc+1)for(k=0;k<63;k=k+1)
      logical_weight[4095+oc*63+k] = ((oc*17+k*7)%31)-15;
    if(CIM_N==64)begin
    abort_during_weight_scatter(cmd);
    launch_and_wait(cmd, 81);
    end else launch_expect_k_error(cmd);
    $display("ABI2_CIM_BANKED_WEIGHT_PASS K=63 base=4095 outputs=9 abort_recovery=1");

    // The current direct-A8 architecture has one K64 tile.  A valid-looking
    // dense command whose K=5*5*3=75 must fail before any memory/Macro effect.
    active_case = 3;
    cmd = '0;
    cmd.job_id = 16'h1003;
    cmd.op_tag = 7'd7;
    cmd.descriptor_index = 7'd7;
    cmd.descriptor.opcode = ABI2_OPCODE_CONV2D;
    cmd.descriptor.engine = ABI2_ENGINE_CIM;
    cmd.descriptor.pad_mode = ABI2_PAD_MODE_SAME_ZERO;
    cmd.descriptor.stride_h_2 = 1'b1;
    cmd.descriptor.kernel_h_code = ABI2_KERNEL_CODE_K5;
    cmd.descriptor.kernel_w_code = ABI2_KERNEL_CODE_K5;
    cmd.descriptor.kernel_h = 3'd5;
    cmd.descriptor.kernel_w = 3'd5;
    cmd.descriptor.cin = 6'd3;
    cmd.descriptor.cout = 6'd1;
    cmd.descriptor.hin = 6'd5;
    cmd.descriptor.hout = 6'd3;
    cmd.descriptor.width = 7'd1;
    cmd.descriptor.src_sel = ABI2_BUFFER_ACT_SRC;
    cmd.descriptor.dst_sel = ABI2_BUFFER_ACT_DST;
    cmd.descriptor.src_base = 13'd0;
    cmd.descriptor.dst_base = 13'd1000;
    cmd.descriptor.weight_base = 13'd256;
    cmd.descriptor.weight_end = 14'd331;
    cmd.descriptor.param_base = 11'd128;
    cmd.descriptor.expected_output_count = 17'd3;
    launch_expect_k_error(cmd);

    if (failures == 0) begin
      $display("abi2_cim_dense_engine_tb PASS");
      $finish;
    end
    $fatal(1, "abi2_cim_dense_engine_tb FAIL: %0d", failures);
  end

  initial begin
    #3000000;
    $fatal(1, "abi2_cim_dense_engine_tb timeout");
  end
endmodule
