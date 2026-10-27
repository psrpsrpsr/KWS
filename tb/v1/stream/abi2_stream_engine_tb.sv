`timescale 1ns/1ps
`include "tb/v1/models/abi2_cim_macro_model.sv"

// Independent column-level arithmetic oracle. GAP expectations are recomputed
// from all 101 source frames, not from the DUT's add/subtract recurrence.
module abi2_stream_engine_tb #(parameter bit USE_CIM = 1'b0);
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;
  logic clk = 0, rst_n = 0, flush = 0, hard_flush = 0;
  always #5 clk = ~clk;
  abi2_op_command_t cmd, active_cmd;
  abi2_stream_context_t ctx, active_ctx;
  logic cmd_valid = 0, cmd_ready, packet_valid, packet_ready;
  abi2_acc32_packet_t packet, held_packet;
  act8_t [3:0] branch0, branch1, branch2;
  act8_t [3:0] held_b0, held_b1, held_b2;
  logic done_valid, done_ready, busy;
  abi2_engine_completion_t done;
  logic wreq, wready, wrsp = 0, wrsp_ready;
  logic [8:0] wrow;
  logic [127:0] wdata = 0;
  logic sreq, sready, srsp = 0, srsp_ready;
  abi2_buffer_e sbuffer;
  logic [3:0] slanes, rlanes = 0;
  logic [3:0][12:0] saddr;
  logic [3:0][7:0] rdata = 0;
  logic [7:0] weights [0:WEIGHT_BYTES-1];
  logic [7:0] mem [0:3][0:ACTIVATION_ENTRIES_PER_BANK-1];
  integer expected [0:39][0:31];
  integer expected_b0 [0:39][0:31];
  integer expected_b1 [0:39][0:31];
  integer expected_b2 [0:39][0:31];
  bit seen [0:39][0:31];
  integer history [0:219][0:31];
  integer cycle = 0, values = 0, reads = 0, packets = 0, cases = 0;
  integer stalls = 0, failures = 0;
  bit held = 0, hold_packet = 0;
  bit block_response = 0;
  logic spend = 0;
  logic [3:0] pending_lanes;
  logic [3:0][12:0] pending_addr;
  logic macro_en, macro_signed, macro_ready, macro_acc_valid;
  logic [4:0] macro_row;
  logic [kws_macro_profile_pkg::XIN_WIDTH-1:0] macro_x;
  logic [7:0] macro_reuse;
  logic [kws_macro_profile_pkg::ACC_OUT_WIDTH-1:0] macro_acc;
  logic global_en, global_mode, global_ready, global_done, macro_error;
  logic [kws_macro_profile_pkg::GLOBAL_ADDR_W-1:0] global_addr;
  logic [kws_macro_profile_pkg::GLOBAL_DATA_W-1:0] global_data;
  logic [kws_macro_profile_pkg::GLOBAL_BWEN_W-1:0] global_bwen;
  logic [3:0] macro_error_code;
  logic [31:0] program_count, compute_count;

  generate if (USE_CIM) begin : g_cim
    abi2_cim_dense_engine #(.STREAM_SUPPORT(1'b1)) dut (
      .clk_i(clk), .rst_ni(rst_n), .flush_i(flush), .hard_flush_i(hard_flush),
      .cmd_valid_i(cmd_valid), .cmd_ready_o(cmd_ready), .cmd_i(cmd), .stream_context_i(ctx),
      .packet_valid_o(packet_valid), .packet_ready_i(packet_ready), .packet_o(packet),
      .completion_valid_o(done_valid), .completion_ready_i(done_ready), .completion_o(done),
      .busy_o(busy), .macro_program_count_o(program_count), .macro_compute_count_o(compute_count),
      .weight_req_valid_o(wreq), .weight_req_ready_i(wready), .weight_req_row_o(wrow),
      .weight_rsp_valid_i(wrsp), .weight_rsp_ready_o(wrsp_ready), .weight_rsp_data_i(wdata),
      .weight_rsp_error_i(1'b0), .spad_rd_req_valid_o(sreq), .spad_rd_req_ready_i(sready),
      .spad_rd_buffer_o(sbuffer), .spad_rd_lane_valid_o(slanes), .spad_rd_addr_o(saddr),
      .spad_rd_rsp_valid_i(srsp), .spad_rd_rsp_ready_o(srsp_ready),
      .spad_rd_rsp_lane_valid_i(rlanes), .spad_rd_rsp_data_i(rdata),
      .spad_rd_rsp_bounds_error_i(1'b0),
      .macro_cim_en_o(macro_en), .macro_cim_row_addr_o(macro_row), .macro_xin_o(macro_x),
      .macro_wsignd_cfg_o(macro_signed), .macro_reuse_count_cfg_o(macro_reuse),
      .macro_compute_ready_i(macro_ready), .macro_acc_out_i(macro_acc), .macro_acc_valid_i(macro_acc_valid),
      .macro_global_rw_en_o(global_en), .macro_global_rw_mode_o(global_mode),
      .macro_global_row_addr_o(global_addr), .macro_global_wdata_o(global_data),
      .macro_global_bwen_o(global_bwen), .macro_global_ready_i(global_ready),
      .macro_global_done_i(global_done), .macro_err_valid_i(macro_error), .macro_err_code_i(macro_error_code)
    );
    assign branch0 = '0;
    assign branch1 = '0;
    assign branch2 = '0;
    abi2_cim_macro_model macro_model (
      .clk_i(clk), .rst_ni(rst_n && !hard_flush), .cim_en_i(macro_en), .cim_row_addr_i(macro_row),
      .xin_i(macro_x), .wsignd_cfg_i(macro_signed), .reuse_count_cfg_i(macro_reuse),
      .compute_ready_o(macro_ready), .acc_out_o(macro_acc), .acc_valid_o(macro_acc_valid),
      .global_rw_en_i(global_en), .global_rw_mode_i(global_mode), .global_row_addr_i(global_addr),
      .global_wdata_i(global_data), .global_bwen_i(global_bwen), .global_ready_o(global_ready),
      .global_done_o(global_done), .err_valid_o(macro_error), .err_code_o(macro_error_code)
    );
  end else begin : g_nfu
    abi2_nfu_engine #(.STREAM_SUPPORT(1'b1)) dut (
      .clk_i(clk), .rst_ni(rst_n), .flush_i(flush), .hard_flush_i(hard_flush),
      .cmd_valid_i(cmd_valid), .cmd_ready_o(cmd_ready), .cmd_i(cmd), .stream_context_i(ctx),
      .packet_valid_o(packet_valid), .packet_ready_i(packet_ready), .packet_o(packet),
      .resadd_branch0_o(branch0), .resadd_branch1_o(branch1), .resadd_branch2_o(branch2),
      .completion_valid_o(done_valid), .completion_ready_i(done_ready), .completion_o(done), .busy_o(busy),
      .weight_req_valid_o(wreq), .weight_req_ready_i(wready), .weight_req_row_o(wrow),
      .weight_rsp_valid_i(wrsp), .weight_rsp_ready_o(wrsp_ready), .weight_rsp_data_i(wdata),
      .weight_rsp_error_i(1'b0), .spad_rd_req_valid_o(sreq), .spad_rd_req_ready_i(sready),
      .spad_rd_buffer_o(sbuffer), .spad_rd_lane_valid_o(slanes), .spad_rd_addr_o(saddr),
      .spad_rd_rsp_valid_i(srsp), .spad_rd_rsp_ready_o(srsp_ready),
      .spad_rd_rsp_lane_valid_i(rlanes), .spad_rd_rsp_data_i(rdata), .spad_rd_rsp_bounds_error_i(1'b0)
    );
  end endgenerate

  assign wready = !wrsp && ((cycle % 4) != 1);
  assign sready = !srsp && !spend && ((cycle % 5) != 2);
  assign packet_ready = !hold_packet && ((cycle % 4) != 2);
  assign done_ready = (cycle % 4) != 1;
  task automatic check(input bit okay, input string message);
    if (!okay) begin
      failures = failures + 1;
      $display("STREAM FAIL CIM=%0d case=%0d: %s @%0t", USE_CIM, cases, message, $time);
    end
  endtask

  always @(posedge clk) begin : services
    if (!rst_n || hard_flush) begin
      cycle <= 0; wrsp <= 0; srsp <= 0; spend <= 0;
    end else begin
      cycle <= cycle + 1;
      if (wrsp && wrsp_ready) wrsp <= 0;
      if (wreq && wready) begin
        for (integer b = 0; b < 16; b = b + 1) wdata[b*8 +: 8] <= weights[int'(wrow)*16+b];
        wrsp <= 1;
      end
      if (srsp && srsp_ready) srsp <= 0;
      if (sreq && sready) begin
        check(sbuffer == ABI2_BUFFER_ACT_SRC, "stream read buffer");
        pending_lanes <= slanes; pending_addr <= saddr; spend <= 1;
        reads = reads + 1;
      end
      if (spend && !block_response && !srsp) begin
        for (integer l = 0; l < 4; l = l + 1)
          rdata[l] <= mem[l][pending_addr[l]];
        rlanes <= pending_lanes; srsp <= 1; spend <= 0;
      end
    end
  end

  always @(posedge clk) begin : scoreboard
    integer h, c, pindex;
    if (!rst_n || flush || hard_flush) held = 0;
    else begin
      if (held) begin
        check(packet_valid && packet === held_packet, "held packet changed");
        check(branch0 === held_b0 && branch1 === held_b1 && branch2 === held_b2, "held branches changed");
      end
      held = packet_valid && !packet_ready;
      if (held) begin
        held_packet = packet; held_b0 = branch0; held_b1 = branch1; held_b2 = branch2;
        stalls = stalls + 1;
      end
      if (packet_valid && packet_ready) begin
        packets = packets + 1;
        check(packet.job_id == active_cmd.job_id && packet.op_tag == active_cmd.op_tag &&
            packet.descriptor_index == active_cmd.descriptor_index, "identity was not frozen");
        h = int'(packet.h);
        for (integer l = 0; l < 4; l = l + 1) if (packet.lane_valid[l]) begin
          c = int'(packet.oc[l]);
          check(h < 40 && c < 32 && !seen[h][c], "duplicate/invalid coordinate");
          seen[h][c] = 1;
          check($signed(packet.lane_data[l]) == expected[h][c],
              $sformatf("ACC h=%0d c=%0d got=%0d want=%0d", h,c,$signed(packet.lane_data[l]),expected[h][c]));
          check(packet.dst_addr[l] == int'(active_cmd.descriptor.dst_base) +
              h*((int'(active_cmd.descriptor.cout)+3)/4)+c/4, "column destination");
          if (active_cmd.descriptor.opcode == ABI2_OPCODE_RESADD) begin
            check($signed(branch0[l]) == expected_b0[h][c] &&
                $signed(branch1[l]) == expected_b1[h][c] &&
                $signed(branch2[l]) == expected_b2[h][c], "residual source alignment");
          end else begin
            pindex = int'(active_cmd.descriptor.param_base)+1;
            if (USE_CIM || active_cmd.descriptor.opcode == ABI2_OPCODE_DWCONV) pindex = pindex+c;
            if (active_cmd.descriptor.fuse_ssn)
              pindex = pindex + (h*SSN_GROUP_COUNT/int'(active_cmd.descriptor.hout))*int'(active_cmd.descriptor.cout);
            check(packet.param_index[l] == pindex, "frequency/SSN parameter coordinate");
          end
          values = values + 1;
        end
        check(packet.last_elem == (values == int'(active_cmd.descriptor.expected_output_count)), "column LAST");
      end
    end
  end

  task automatic base_command(input abi2_opcode_e opcode, input integer channels,
      input integer hin, input integer hout);
    cmd = '0; ctx = '0;
    cmd.job_id = 16'h1234; cmd.op_tag = 7'd9; cmd.descriptor_index = 7'd9;
    cmd.descriptor.opcode = opcode;
    cmd.descriptor.engine = USE_CIM ? ABI2_ENGINE_CIM : ABI2_ENGINE_NFU;
    cmd.descriptor.cin = channels; cmd.descriptor.cout = channels;
    cmd.descriptor.hin = hin; cmd.descriptor.hout = hout;
    cmd.descriptor.width = 1; cmd.descriptor.kernel_h = 1; cmd.descriptor.kernel_w = 1;
    cmd.descriptor.pad_mode = ABI2_PAD_MODE_SAME_ZERO;
    cmd.descriptor.src_sel = ABI2_BUFFER_ACT_SRC; cmd.descriptor.dst_sel = ABI2_BUFFER_ACT_SRC;
    cmd.descriptor.src_base = 13'd6000; // Poison: stream mode must not use it.
    cmd.descriptor.dst_base = 13'd7000; cmd.descriptor.param_base = 11'd37;
    cmd.descriptor.expected_output_count = hout*channels;
    ctx.enable = 1; ctx.generation = 1;
    ctx.time_base[0] = 71; ctx.time_base[1] = 509; ctx.time_base[2] = 105;
    ctx.time_base[3] = 811; ctx.time_base[4] = 320;
    for (integer h = 0; h < 40; h = h + 1)
      for (integer c = 0; c < 32; c = c + 1) begin
        expected[h][c] = 0; expected_b0[h][c] = 0; expected_b1[h][c] = 0; expected_b2[h][c] = 0;
      end
  endtask

  task automatic conv_oracle;
    integer ih, windex, v, pad, groups, dilation;
    groups = (int'(cmd.descriptor.cin)+3)/4;
    dilation = 1 << cmd.descriptor.dilation_log2;
    pad = dilation*(int'(cmd.descriptor.kernel_h)-1)/2;
    for (integer h = 0; h < int'(cmd.descriptor.hout); h = h + 1)
      for (integer c = 0; c < int'(cmd.descriptor.cout); c = c + 1)
        for (integer th = 0; th < int'(cmd.descriptor.kernel_h); th = th + 1)
          for (integer tw = 0; tw < int'(cmd.descriptor.kernel_w); tw = tw + 1) begin
            ih = h*(cmd.descriptor.stride_h_2 ? 2 : 1)+th*dilation-pad;
            if (ih >= 0 && ih < int'(cmd.descriptor.hin) && !ctx.time_zero[tw]) begin
              if (USE_CIM) begin
                for (integer ic = 0; ic < int'(cmd.descriptor.cin); ic = ic + 1) begin
                  v = $signed(mem[ic%4][int'(ctx.time_base[tw])+ih*groups+ic/4]);
                  windex = int'(cmd.descriptor.weight_base)+
                      ((c*int'(cmd.descriptor.kernel_h)+th)*int'(cmd.descriptor.kernel_w)+tw)*int'(cmd.descriptor.cin)+ic;
                  expected[h][c] = expected[h][c] + v*$signed(weights[windex]);
                end
              end else begin
                v = $signed(mem[c%4][int'(ctx.time_base[tw])+ih*groups+c/4]);
                windex = int'(cmd.descriptor.weight_base)+(th*int'(cmd.descriptor.kernel_w)+tw)*int'(cmd.descriptor.cin)+c;
                expected[h][c] = expected[h][c] + v*$signed(weights[windex]);
              end
            end
          end
  endtask

  task automatic launch;
    @(negedge clk);
    while (!cmd_ready) @(negedge clk);
    cases = cases + 1; values = 0; reads = 0; packets = 0;
    for (integer h = 0; h < 40; h = h + 1)
      for (integer c = 0; c < 32; c = c + 1) seen[h][c] = 0;
    active_cmd = cmd; active_ctx = ctx; cmd_valid = 1;
    do @(posedge clk); while (!cmd_ready);
    @(negedge clk); cmd_valid = 0; cmd = '1; ctx = '1;
  endtask
  task automatic finish_case(input bit error_expected);
    integer guard;
    guard = 0;
    while (!done_valid && guard < 20000) begin @(negedge clk); guard = guard + 1; end
    check(guard < 20000, "completion timeout");
    check((done.error_class != ABI2_RUNTIME_ERROR_NONE) == error_expected, "completion status");
    if (error_expected) check(values == 0 && reads == 0, "illegal stream context caused side effects");
    else begin
      check(values == int'(active_cmd.descriptor.expected_output_count), "output count");
      if (active_cmd.descriptor.opcode == ABI2_OPCODE_GAP_W)
        check(reads == ((int'(active_cmd.descriptor.cout)+3)/4)*
            (active_ctx.gap_old_zero ? 1 : 2), "GAP must read only newest/oldest columns");
    end
    while (!cmd_ready) @(negedge clk);
    cmd = active_cmd; ctx = active_ctx;
  endtask
  task automatic run_case;
    integer hold_guard;
    // The CIM's deterministic arithmetic latency can alias the periodic
    // ready pattern. Hold its first packet explicitly so the existing
    // payload/sideband stability checker necessarily observes backpressure.
    if (USE_CIM && cases == 0) hold_packet = 1;
    launch();
    if (USE_CIM && cases == 1) begin
      hold_guard = 0;
      while (!packet_valid && hold_guard < 20000) begin
        @(negedge clk); hold_guard = hold_guard + 1;
      end
      check(hold_guard < 20000, "CIM first held packet timeout");
      repeat (4) @(negedge clk);
      hold_packet = 0;
    end
    finish_case(0);
  endtask

  initial begin : tests
    integer groups, val, first, newbase, oldbase, guard;
    cmd = '0; ctx = '0;
    for (integer b = 0; b < 4; b = b + 1)
      for (integer a = 0; a < ACTIVATION_ENTRIES_PER_BANK; a = a + 1)
        mem[b][a] = ((a*7+b*29)%251)-125;
    for (integer a = 0; a < WEIGHT_BYTES; a = a + 1) weights[a] = (a%7)-3;
    repeat (4) @(negedge clk); rst_n = 1;

    base_command(USE_CIM ? ABI2_OPCODE_CONV2D : ABI2_OPCODE_DWCONV, USE_CIM ? 2 : 5, 5, 5);
    cmd.descriptor.kernel_h = 3; cmd.descriptor.kernel_w = 3;
    cmd.descriptor.weight_base = 3;
    cmd.descriptor.weight_end = 3 + 9*int'(cmd.descriptor.cin)*(USE_CIM ? int'(cmd.descriptor.cout) : 1);
    cmd.descriptor.fuse_ssn = !USE_CIM;
    conv_oracle(); run_case();
    // Independent kernel-w=5 mask and frequency stride/dilation coverage.
    base_command(USE_CIM ? ABI2_OPCODE_CONV2D : ABI2_OPCODE_DWCONV, 2, 9, 5);
    cmd.descriptor.kernel_h = 3; cmd.descriptor.kernel_w = 5;
    cmd.descriptor.dilation_log2 = 1; cmd.descriptor.stride_h_2 = 1;
    cmd.descriptor.weight_base = 3;
    cmd.descriptor.weight_end = 3 + 15*2*(USE_CIM ? 2 : 1);
    ctx.time_zero = 5'b10001;
    conv_oracle(); run_case();

    if (USE_CIM) begin
      base_command(ABI2_OPCODE_PWCONV, 9, 3, 3);
      cmd.descriptor.weight_end = 81;
      conv_oracle(); run_case();
      // Full 63-byte K prefix, unaligned line start, two OC groups, and the
      // maximum encoded dilation exercise bank tails and bounded stream AGU.
      base_command(ABI2_OPCODE_CONV2D, 7, 17, 9);
      cmd.descriptor.cout = 9;cmd.descriptor.expected_output_count = 81;
      cmd.descriptor.kernel_h = 3;cmd.descriptor.kernel_w = 3;
      cmd.descriptor.dilation_log2 = 3;cmd.descriptor.stride_h_2 = 1;
      cmd.descriptor.weight_base = 15;cmd.descriptor.weight_end = 582;
      ctx.time_zero = 5'b00001;
      if(kws_macro_profile_pkg::CIM_N==64)begin conv_oracle();run_case();end
      else begin launch();finish_case(1);check(program_count==0&&compute_count==0,"K63 rejected before Macro");end
      // K32 includes ICP15's final pair; output tails cross multiple M4 groups.
      for(integer kk=1;kk<=31;kk+=30)begin
        base_command(ABI2_OPCODE_PWCONV,kk,1,1);
        cmd.descriptor.cout=12;cmd.descriptor.expected_output_count=12;
        cmd.descriptor.weight_base=7;cmd.descriptor.weight_end=7+kk*12;
        conv_oracle();run_case();
      end
      for(integer oc=4;oc<=20;oc+=4)begin
        base_command(ABI2_OPCODE_PWCONV,32,3,3);
        cmd.descriptor.cout=oc;cmd.descriptor.expected_output_count=3*oc;
        cmd.descriptor.weight_base=15;cmd.descriptor.weight_end=15+32*oc;
        conv_oracle();run_case();
        check(compute_count==3*((oc+kws_macro_profile_pkg::CIM_M-1)/kws_macro_profile_pkg::CIM_M),"Macro group count");
        check(program_count==(kws_macro_profile_pkg::CIM_N/2)*((oc+kws_macro_profile_pkg::CIM_M-1)/kws_macro_profile_pkg::CIM_M),"Macro ICP count");
      end
      // K25 unaligned weights, odd Cout and negative/extreme inputs use the same oracle.
      base_command(ABI2_OPCODE_CONV2D,1,9,5);
      cmd.descriptor.kernel_h=5;cmd.descriptor.kernel_w=5;
      cmd.descriptor.cout=7;cmd.descriptor.expected_output_count=35;
      cmd.descriptor.weight_base=3;cmd.descriptor.weight_end=178;
      conv_oracle();run_case();
      if(kws_macro_profile_pkg::CIM_N==32)begin
        base_command(ABI2_OPCODE_PWCONV,33,1,1);
        cmd.descriptor.cout=4;cmd.descriptor.expected_output_count=4;cmd.descriptor.weight_end=132;
        launch();finish_case(1);check(program_count==0&&compute_count==0,"K33 rejected before Macro");
      end
    end else begin
      base_command(ABI2_OPCODE_AVGPOOL_H, 5, 7, 1);
      for (integer c = 0; c < 5; c = c + 1)
        for (integer h = 0; h < 7; h = h + 1)
          expected[0][c] = expected[0][c] + $signed(mem[c%4][71+h*2+c/4]);
      run_case();
      base_command(ABI2_OPCODE_RESADD, 5, 4, 4);
      cmd.descriptor.has_shortcut = 1;
      ctx.branch_base[0] = 102; ctx.branch_base[1] = 203; ctx.branch_base[2] = 307;
      for (integer h = 0; h < 4; h = h + 1)
        for (integer c = 0; c < 5; c = c + 1) begin
          expected_b0[h][c] = $signed(mem[c%4][102+c/4]);
          expected_b1[h][c] = $signed(mem[c%4][203+h*2+c/4]);
          expected_b2[h][c] = $signed(mem[c%4][307+h*2+c/4]);
        end
      run_case();
      // Two complete window lengths exercise wrap, both extreme signs,
      // 32 persistent channels, and a direct 101-frame summation oracle.
      for (integer q = 0; q < 220; q = q + 1) begin
        base_command(ABI2_OPCODE_GAP_W, 32, 1, 1);
        cmd.descriptor.width = 101;
        newbase = 1000+(q%102)*8;
        oldbase = (q < 101) ? 1000 : 1000+((q-101)%102)*8;
        ctx.gap_new_base = newbase; ctx.gap_old_base = oldbase; ctx.gap_old_zero = q < 101;
        first = q < 100 ? 0 : q-100;
        for (integer c = 0; c < 32; c = c + 1) begin
          val = ((q+c)%3 == 0) ? -128 : 127;
          history[q][c] = val; mem[c%4][newbase+c/4] = val;
          for (integer t = first; t <= q; t = t + 1) expected[0][c] = expected[0][c] + history[t][c];
        end
        run_case();
      end
      // New generation starts a new sum even with the same host job identity.
      base_command(ABI2_OPCODE_GAP_W, 5, 1, 1); cmd.descriptor.width = 101;
      ctx.generation = 2; ctx.gap_new_base = 4000; ctx.gap_old_zero = 1;
      for (integer c = 0; c < 5; c = c + 1) begin
        mem[c%4][4000+c/4] = -128; expected[0][c] = -128;
      end
      run_case();
      // Abort after one output group but before the second input response:
      // partial GAP work cannot survive soft cancellation.
      for (integer c = 0; c < 5; c = c + 1) expected[0][c] = -256;
      launch();
      guard = 0;
      while (values < 4 && guard < 1000) begin @(negedge clk); guard = guard + 1; end
      check(guard < 1000, "abort has one tentative output group");
      block_response = 1;
      guard = 0;
      while (!spend && guard < 1000) begin @(negedge clk); guard = guard + 1; end
      check(guard < 1000, "abort has accepted read owner");
      flush = 1; @(negedge clk); flush = 0; block_response = 0;
      while (!cmd_ready) @(negedge clk);
      check(values == 4, "GAP advanced beyond tentative output group");
      cmd = active_cmd; ctx = active_ctx;
      for (integer c = 0; c < 5; c = c + 1) expected[0][c] = -128;
      run_case(); // same generation: flush must have reset the sum to zero.
    end

    // Unmasked source span crossing entry 8191 must fail before any request.
    base_command(USE_CIM ? ABI2_OPCODE_PWCONV : ABI2_OPCODE_AVGPOOL_H, 5, 3, 1);
    cmd.descriptor.weight_end = USE_CIM ? 25 : 0;
    ctx.time_base[0] = 8191;
    launch(); finish_case(1);
    check(stalls > 0, "packet backpressure coverage");
    if (failures) $fatal(1, "abi2_stream_engine_tb FAIL CIM=%0d failures=%0d", USE_CIM, failures);
    if (USE_CIM)
      $display("abi2_stream_cim_tb PASS cases=%0d stalls=%0d", cases, stalls);
    else
      $display("abi2_stream_nfu_tb PASS cases=%0d stalls=%0d", cases, stalls);
    $finish;
  end
  initial begin #10000000; $fatal(1, "stream engine watchdog"); end
endmodule

module abi2_stream_nfu_tb;
  abi2_stream_engine_tb #(.USE_CIM(1'b0)) test();
endmodule
module abi2_stream_cim_tb;
  abi2_stream_engine_tb #(.USE_CIM(1'b1)) test();
endmodule
