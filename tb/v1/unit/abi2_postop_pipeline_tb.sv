`timescale 1ns/1ps

// Stage-5S post-op regression, also runnable against 5R/5A/original references.
// The golden uses signed 128-bit integer
// arithmetic and division/remainder RNE, never DUT arithmetic helpers.
// Public transactions drive the scoreboard. White-box access is limited to
// observing a flush target state and depositing the 32-bit counter boundary.
module abi2_postop_pipeline_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;
  localparam int unsigned PTYPE_WIDTH = $bits(abi2_parameter_type_e);
  localparam int unsigned PVERSION_WIDTH = PARAMETER_TYPE_LSB - PARAMETER_VERSION_LSB;
  typedef logic signed [127:0] wide_t;
  localparam wide_t MIN32 = -128'sd2147483648;
  localparam wide_t MAX32 = 128'sd2147483647;
  localparam wide_t MIN64 = -128'sd9223372036854775808;
  localparam wide_t MAX64 = 128'sd9223372036854775807;
  logic clk = 0, rst_n = 0, flush = 0;
  always #5 clk = ~clk;
  logic cmd_valid, cmd_ready, acc_valid, acc_ready;
  abi2_op_command_t cmd, active;
  abi2_acc32_packet_t acc, packet_saved;
  act8_t [3:0] b0, b1, b2;
  logic preq, pready, prsp, prsp_ready, perr;
  abi2_param_index_t pindex;
  abi2_parameter_record_raw_t precord;
  logic lreq, lready, lrsp, lrsp_ready, lerr;
  logic [11:0] laddr;
  logic [7:0] ldata;
  logic commit_valid, commit_ready, error_valid, error_ready, busy;
  abi2_a8_commit_packet_t commit, golden;
  abi2_runtime_error_t error_info;
  logic [31:0] saturation_count, golden_count;
  abi2_parameter_record_raw_t pmem [0:255];
  integer pqueue [0:255], lqueue [0:255];
  integer ptotal, ltotal, pseen, lseen, prseen, lrseen, pending_index, pending_addr, pending_lordinal;
  integer pdelay, ldelay, profile, jobs = 0, packets = 0, errors = 0, aborts = 0, failures = 0;
  integer cycle = 0, cmd_edge, packet_edge, ready_edge, result_edge;
  integer last_packet_parameter_edge, last_scale_edge, first_lut_edge, last_lut_response_edge, retire_edge;
  integer bias [0:3], mult [0:3], shifts [0:3], values [0:3];
  logic signed [63:0] offsets [0:3];
  integer branch_mult [0:2], branch_shift [0:2], branch_value [0:2][0:3];
  integer expected_detail, param_fail_index, lut_fail_ordinal;
  integer commit_stalls = 0, error_stalls = 0, poisons = 0, state_flushes = 0, drains = 0;
  integer randomized_requests = 0;
  integer reset_checks = 0;
  logic [31:0] rng = 32'h51a65c3d;
  logic trace_flush;
  integer active_flush_target = -1, flush_trace_samples = 0, flush_pos_target_hits = 0;
  logic [25:0] flush_pos_states;
  logic p_pending, l_pending, p_poison, l_poison, permit_parameter_response, permit_lut_response;
  logic no_backpressure, active_packet, aborting, count_seed_enable, reference_mode, stage5a_reference;
  logic stage5r_reference, stage5s_reference;
  logic [31:0] count_seed;
  logic p_stalled, l_stalled, c_stalled, e_stalled;
  abi2_param_index_t held_index;
  logic [11:0] held_addr;
  abi2_a8_commit_packet_t held_commit;
  abi2_runtime_error_t held_error;

  abi2_shared_postop dut (
    .clk_i(clk), .rst_ni(rst_n), .flush_i(flush),
    .hard_flush_i(1'b0),
    .cmd_valid_i(cmd_valid), .cmd_ready_o(cmd_ready), .cmd_i(cmd),
    .acc_valid_i(acc_valid), .acc_ready_o(acc_ready), .acc_i(acc),
    .resadd_branch0_i(b0), .resadd_branch1_i(b1), .resadd_branch2_i(b2),
    .parameter_req_valid_o(preq), .parameter_req_ready_i(pready), .parameter_req_index_o(pindex),
    .parameter_rsp_valid_i(prsp), .parameter_rsp_ready_o(prsp_ready),
    .parameter_rsp_record_i(precord), .parameter_rsp_error_i(perr),
    .lut_req_valid_o(lreq), .lut_req_ready_i(lready), .lut_req_addr_o(laddr),
    .lut_rsp_valid_i(lrsp), .lut_rsp_ready_o(lrsp_ready), .lut_rsp_data_i(ldata), .lut_rsp_error_i(lerr),
    .commit_valid_o(commit_valid), .commit_ready_i(commit_ready), .commit_o(commit),
    .error_valid_o(error_valid), .error_ready_i(error_ready), .error_o(error_info),
    .saturation_count_o(saturation_count), .busy_o(busy)
  );
  // Alternate periodic stalls and a reproducible PRNG profile by command.
  // Forced READY every seven clocks bounds any unlucky random stall run.
  assign pready = !p_pending && !prsp && (no_backpressure ||
      (jobs%2 ? cycle%4 != 1 : (rng[0] || cycle%7 == 0)));
  assign lready = !l_pending && !lrsp && (no_backpressure ||
      (jobs%2 ? cycle%5 == 2 : (rng[1] || cycle%7 == 0)));

  task automatic check(input logic ok, input string message);
    if (ok !== 1'b1) begin
      failures = failures+1;
      $display("FAIL POSTOP job=%0d p=%0d/%0d l=%0d/%0d %s @%0t",
               jobs,pseen,ptotal,lseen,ltotal,message,$time);
      if (failures >= 20) $fatal(1,"post-op pipeline failure limit");
    end
  endtask
  function automatic wide_t rne(input wide_t value, input integer shift);
    wide_t magnitude, divisor, quotient, remainder;
    begin
      if (shift == 0) rne = value;
      else begin
        magnitude = value < 0 ? -value : value;
        divisor = 128'sd1 <<< shift;
        quotient = magnitude/divisor; remainder = magnitude%divisor;
        if (remainder*2 > divisor || (remainder*2 == divisor && quotient%2 != 0)) quotient = quotient+1;
        rne = value < 0 ? -quotient : quotient;
      end
    end
  endfunction
  function automatic logic [7:0] lut_value(input integer address);
    lut_value = (address*13+37)&255;
  endfunction
  function automatic abi2_parameter_record_raw_t record_base(input abi2_parameter_type_e ptype);
    begin
      record_base = '0;
      record_base[PARAMETER_TYPE_LSB +: PTYPE_WIDTH] = ptype;
      record_base[PARAMETER_VERSION_LSB +: PVERSION_WIDTH] = PARAMETER_RECORD_VERSION;
    end
  endfunction
  function automatic abi2_parameter_record_raw_t affine_record(input integer b, input integer m, input integer s);
    begin
      affine_record = record_base(ABI2_PARAMETER_TYPE_AFFINE_OC);
      affine_record[PARAM_AFFINE_OC_BIAS_LSB +: PARAM_AFFINE_OC_BIAS_WIDTH] = b;
      affine_record[PARAM_AFFINE_OC_MULTIPLIER_LSB +: PARAM_AFFINE_OC_MULTIPLIER_WIDTH] = m;
      affine_record[PARAM_AFFINE_OC_SHIFT_LSB +: PARAM_AFFINE_OC_SHIFT_WIDTH] = s;
      affine_record[PARAM_AFFINE_OC_FLAGS_LSB +: PARAM_AFFINE_OC_FLAGS_WIDTH] = PARAM_AFFINE_OC_FLAGS_REQUIRED_VALUE;
    end
  endfunction
  function automatic abi2_parameter_record_raw_t ssn_record(input integer m, input logic signed [63:0] off, input integer s);
    begin
      ssn_record = record_base(ABI2_PARAMETER_TYPE_SSN_CG);
      ssn_record[PARAM_SSN_CG_MULTIPLIER_LSB +: PARAM_SSN_CG_MULTIPLIER_WIDTH] = m;
      ssn_record[PARAM_SSN_CG_OFFSET_LSB +: PARAM_SSN_CG_OFFSET_WIDTH] = off;
      ssn_record[PARAM_SSN_CG_SHIFT_LSB +: PARAM_SSN_CG_SHIFT_WIDTH] = s;
      ssn_record[PARAM_SSN_CG_FLAGS_LSB +: PARAM_SSN_CG_FLAGS_WIDTH] = PARAM_SSN_CG_FLAGS_REQUIRED_VALUE;
    end
  endfunction
  function automatic abi2_parameter_record_raw_t scale_record(input integer m, input integer s,
                                                             input integer divisor, input integer branch);
    begin
      scale_record = record_base(ABI2_PARAMETER_TYPE_SCALE);
      scale_record[PARAM_SCALE_MULTIPLIER_LSB +: PARAM_SCALE_MULTIPLIER_WIDTH] = m;
      scale_record[PARAM_SCALE_SHIFT_LSB +: PARAM_SCALE_SHIFT_WIDTH] = s;
      scale_record[PARAM_SCALE_DIVISOR_LSB +: PARAM_SCALE_DIVISOR_WIDTH] = divisor;
      scale_record[PARAM_SCALE_BRANCH_ID_LSB +: PARAM_SCALE_BRANCH_ID_WIDTH] = branch;
      scale_record[PARAM_SCALE_FLAGS_LSB +: PARAM_SCALE_FLAGS_WIDTH] = PARAM_SCALE_FLAGS_REQUIRED_VALUE;
    end
  endfunction
  function automatic abi2_parameter_record_raw_t lut_record;
    begin
      lut_record = record_base(ABI2_PARAMETER_TYPE_LUT_META);
      lut_record[PARAM_LUT_META_LUT_BASE_BYTE_LSB +: PARAM_LUT_META_LUT_BASE_BYTE_WIDTH] = 256;
      lut_record[PARAM_LUT_META_LUT_BYTES_LSB +: PARAM_LUT_META_LUT_BYTES_WIDTH] = 256;
      lut_record[PARAM_LUT_META_LUT_ID_LSB +: PARAM_LUT_META_LUT_ID_WIDTH] = 1;
    end
  endfunction

  task automatic setup(input integer new_profile, input logic relu, input logic silu, input logic shortcut);
    begin
      profile = new_profile; cmd = '0;
      cmd.descriptor.opcode = profile == 2 ? ABI2_OPCODE_AVGPOOL_H :
                              profile == 3 ? ABI2_OPCODE_RESADD : ABI2_OPCODE_DWCONV;
      cmd.descriptor.engine = ABI2_ENGINE_NFU;
      cmd.descriptor.cout = 4; cmd.descriptor.cin = 4; cmd.descriptor.hout = 3;
      cmd.descriptor.hin = 3; cmd.descriptor.width = 3; cmd.descriptor.param_base = 16;
      cmd.descriptor.fuse_bias = profile == 0;
      cmd.descriptor.fuse_ssn = profile == 1;
      cmd.descriptor.fuse_relu = relu; cmd.descriptor.fuse_silu = silu;
      cmd.descriptor.has_shortcut = shortcut;
      param_fail_index = -1; lut_fail_ordinal = -1; count_seed_enable = 0;
      permit_parameter_response = 1; permit_lut_response = 1; no_backpressure = 0;
      for (integer lane = 0; lane < 4; lane = lane+1) begin
        bias[lane] = 0; mult[lane] = 1; shifts[lane] = 0; offsets[lane] = 0; values[lane] = lane+1;
        for (integer branch = 0; branch < 3; branch = branch+1) branch_value[branch][lane] = (branch+1)*(lane+1);
      end
      for (integer branch = 0; branch < 3; branch = branch+1) begin
        branch_mult[branch] = 1; branch_shift[branch] = branch;
      end
    end
  endtask
  task automatic wait_idle;
    integer guard;
    begin
      guard = 0;
      while (!cmd_ready && guard < 10000) begin @(negedge clk); #1; guard = guard+1; end
      if (guard == 10000) $fatal(1,"post-op idle watchdog");
      check(!p_pending && !prsp && !l_pending && !lrsp,"idle before memory drain");
    end
  endtask
  task automatic start_command;
    integer lane, group, base, divisor;
    begin
      wait_idle(); @(negedge clk); #1;
      jobs = jobs+1; cmd.job_id = 16'h7500+jobs; cmd.op_tag = jobs%69; cmd.descriptor_index = jobs%69;
      active = cmd; golden_count = 0; active_packet = 0; aborting = 0;
      ptotal = 0; ltotal = 0; pseen = 0; lseen = 0; prseen = 0; lrseen = 0;
      ready_edge = -1; result_edge = -1; expected_detail = 0;
      last_scale_edge = -1;
      base = int'(cmd.descriptor.param_base)+1;
      for (lane = 0; lane < 4; lane = lane+1) begin
        if (profile == 0) pmem[base+lane] = affine_record(bias[lane],mult[lane],shifts[lane]);
        if (profile == 1)
          for (group = 0; group < 5; group = group+1)
            pmem[base+group*4+lane] = ssn_record(mult[lane],offsets[lane],shifts[lane]);
      end
      if (profile == 2) begin
        divisor = active.descriptor.opcode == ABI2_OPCODE_GAP_W ? int'(active.descriptor.width) : int'(active.descriptor.hin);
        pmem[base] = scale_record(mult[0],shifts[0],divisor,0);
      end
      if (profile == 3)
        for (lane = 0; lane < (active.descriptor.has_shortcut ? 3 : 2); lane = lane+1) begin
          pmem[base+lane] = scale_record(branch_mult[lane],branch_shift[lane],1,lane);
          pqueue[ptotal] = base+lane; ptotal = ptotal+1;
        end
      if (active.descriptor.fuse_silu) begin
        pmem[base+4] = lut_record(); pqueue[ptotal] = base+4; ptotal = ptotal+1;
      end
      cmd_valid = 1;
      @(posedge clk); check(cmd_ready,"command handshake"); cmd_edge = cycle;
      @(negedge clk); #1; cmd_valid = 0;
      check(saturation_count == 0,"new command did not clear saturation count");
    end
  endtask
  task automatic build_packet(input logic [3:0] mask, input logic last);
    integer lane, branch, group, index, common_shift, clip_count, s, expected_lut_address;
    logic math_error, parameter_error, lut_error, stop_parameters, stop_lut;
    wide_t a, product, numerator, sum, term, rounded, activated, count_sum;
    logic [7:0] clipped [0:3];
    begin
      packet_saved = '0; golden = '0; math_error = 0; parameter_error = 0; lut_error = 0;
      stop_parameters = 0; stop_lut = 0; clip_count = 0;
      packet_saved.job_id = active.job_id; packet_saved.op_tag = active.op_tag;
      packet_saved.descriptor_index = active.descriptor_index; packet_saved.h = 2;
      packet_saved.last_elem = last; packet_saved.lane_valid = mask;
      golden.job_id = active.job_id; golden.op_tag = active.op_tag;
      golden.descriptor_index = active.descriptor_index; golden.last_elem = last; golden.lane_valid = mask;
      group = (5*int'(packet_saved.h))/int'(active.descriptor.hout);
      common_shift = 0;
      for (branch = 0; branch < (active.descriptor.has_shortcut ? 3 : 2); branch = branch+1)
        if (branch_shift[branch] > common_shift) common_shift = branch_shift[branch];
      for (lane = 0; lane < 4; lane = lane+1) begin
        packet_saved.oc[lane] = lane; packet_saved.dst_addr[lane] = 200+lane;
        packet_saved.lane_data[lane] = values[lane]; golden.dst_addr[lane] = 200+lane;
        index = int'(active.descriptor.param_base)+1+(profile == 0 ? lane : profile == 1 ? group*4+lane : 0);
        packet_saved.param_index[lane] = index;
        b0[lane] = branch_value[0][lane]; b1[lane] = branch_value[1][lane]; b2[lane] = branch_value[2][lane];
        clipped[lane] = 0;
        if (mask[lane]) begin
          if (profile != 3 && !stop_parameters) begin
            pqueue[ptotal] = index; ptotal = ptotal+1;
            if (index == param_fail_index) begin stop_parameters = 1; parameter_error = 1; end
          end
          numerator = 0; s = shifts[lane];
          case (profile)
            0: begin
              a = wide_t'(values[lane])+(active.descriptor.fuse_bias ? wide_t'(bias[lane]) : 0);
              if (a < MIN32 || a > MAX32) math_error = 1;
              numerator = a*wide_t'(mult[lane]);
              if (numerator < MIN64 || numerator > MAX64) math_error = 1;
            end
            1: begin
              numerator = wide_t'(values[lane])*wide_t'(mult[lane])+wide_t'(offsets[lane]);
              if (numerator < MIN64 || numerator > MAX64) math_error = 1;
            end
            2: begin numerator = wide_t'(values[lane])*wide_t'(mult[0]); s = shifts[0]; end
            3: begin
              sum = 0; s = common_shift;
              for (branch = 0; branch < (active.descriptor.has_shortcut ? 3 : 2); branch = branch+1) begin
                product = wide_t'(branch_value[branch][lane])*wide_t'(branch_mult[branch]);
                term = product*(128'sd1 <<< (common_shift-branch_shift[branch]));
                sum = sum+term;
                // Check graph-order PREFIXES, not each aligned term alone.
                if (sum < MIN64 || sum > MAX64) math_error = 1;
              end
              numerator = sum;
            end
          endcase
          rounded = rne(numerator,s);
          activated = active.descriptor.fuse_relu && rounded < 0 ? 0 : rounded;
          if (activated > 127) begin clipped[lane] = 127; clip_count = clip_count+1; end
          else if (activated < -128) begin clipped[lane] = 8'h80; clip_count = clip_count+1; end
          else clipped[lane] = activated[7:0];
        end
      end
      expected_detail = parameter_error ? 'h04 : math_error ? (profile == 3 ? 'h0b : 'h08) : 0;
      if (expected_detail == 0) begin
        count_sum = wide_t'({1'b0,golden_count})+clip_count;
        golden_count = count_sum > 128'shffffffff ? 32'hffffffff : count_sum[31:0];
        for (lane = 0; lane < 4; lane = lane+1) begin
          golden.lane_data[lane] = clipped[lane];
          if (mask[lane] && active.descriptor.fuse_silu) begin
            expected_lut_address = 256+int'($signed(clipped[lane]))+128;
            if (!stop_lut) begin
              lqueue[ltotal] = expected_lut_address; ltotal = ltotal+1;
              if (ltotal == lut_fail_ordinal) begin stop_lut = 1; lut_error = 1; end
            end
            golden.lane_data[lane] = lut_value(expected_lut_address);
          end
        end
        if (lut_error) expected_detail = 'h09;
      end
    end
  endtask
  task automatic send_packet(input logic [3:0] mask, input logic last);
    integer guard;
    begin
      guard = 0;
      while (!acc_ready && guard < 10000) begin @(negedge clk); #1; guard = guard+1; end
      if (guard == 10000) $fatal(1,"ACC ready watchdog");
      @(negedge clk); #1;
      if (count_seed_enable) begin
        dut.saturation_count_q = count_seed; golden_count = count_seed; count_seed_enable = 0;
      end
      build_packet(mask,last); active_packet = 1; result_edge = -1;
      last_packet_parameter_edge = -1; first_lut_edge = -1; last_lut_response_edge = -1;
      acc = packet_saved; acc_valid = 1;
      @(posedge clk); check(acc_ready,"ACC packet handshake"); packet_edge = cycle;
      @(negedge clk); #1;
      acc_valid = 0; acc = '1; b0 = '1; b1 = '1; b2 = '1;
    end
  endtask
  task automatic finish_packet;
    integer guard;
    begin
      guard = 0;
      while (!commit_valid && !error_valid && guard < 10000) begin @(negedge clk); #1; guard = guard+1; end
      if (guard == 10000) $fatal(1,"post-op result watchdog");
      check(saturation_count === golden_count,"saturation count at first visible result");
      // The fixed-cycle metrics accept the first visible result at the next
      // posedge. Other cases hold it for five full clocks to test stability.
      repeat (no_backpressure ? 0 : 5) begin
        @(negedge clk); #1;
        if (expected_detail == 0)
          check(commit_valid && !error_valid && commit === golden,"commit payload/result mismatch");
        else check(error_valid && !commit_valid && error_info.error_class == ABI2_RUNTIME_ERROR_POSTOP &&
                   error_info.detail == expected_detail && error_info.descriptor_index == active.descriptor_index,
                   "error detail/identity/atomicity mismatch");
        check(saturation_count === golden_count,"saturation count under result backpressure");
        check(!preq && !lreq,"memory request leaked while result held");
      end
      if (expected_detail == 0) begin commit_ready = 1; packets = packets+1; end
      else begin error_ready = 1; errors = errors+1; end
      @(posedge clk); retire_edge = cycle;
      @(negedge clk); #1; commit_ready = 0; error_ready = 0; active_packet = 0;
      check(pseen == ptotal && prseen == pseen && lseen == ltotal && lrseen == lseen,
            "parameter/LUT transaction conservation");
      check(!p_pending && !prsp && !l_pending && !lrsp,"result retired with outstanding memory");
      if (expected_detail != 0 || packet_saved.last_elem) wait_idle();
    end
  endtask
  task automatic run_packet(input logic [3:0] mask, input logic last);
    begin send_packet(mask,last); finish_packet(); end
  endtask
  task automatic metric(input string label);
    integer anchor_edge, first_effect_edge;
    begin
      no_backpressure = 1; start_command(); run_packet(4'hf,1'b1);
      anchor_edge = profile == 3 ? packet_edge : last_packet_parameter_edge;
      first_effect_edge = active.descriptor.fuse_silu ? first_lut_edge : result_edge;
      check(first_effect_edge-anchor_edge == (reference_mode ? 2 : stage5a_reference ? 4 :
            (profile == 3 && !stage5r_reference) ? (stage5s_reference ? 9 : 13) : 6),
            "fixed math pipeline latency from public E0 anchor");
      check(retire_edge == result_edge,"no-backpressure result did not retire at its first sampling edge");
      if (profile == 3)
        check(ready_edge-last_scale_edge == (reference_mode ? 1 : 3),
              "RESADD final SCALE response to first ACC-ready sampling latency");
      if (active.descriptor.fuse_silu)
        check(result_edge-last_lut_response_edge == 1,"final LUT response to output sampling latency");
      $display("POSTOP_METRIC %s cmd_to_acc_ready=%0d packet_to_result=%0d cmd_to_result=%0d parameter_requests=%0d lut_requests=%0d",
               label,ready_edge-cmd_edge,result_edge-packet_edge,result_edge-cmd_edge,pseen,lseen);
      // All absolute edge numbers are pre-NBA posedge sample IDs. E0 is
      // the final lane parameter response (or RESADD packet acceptance).
      // In 5T RESADD, four packet checks precede math: public sampling E13.
      // STAGE5S_REFERENCE retains E9; numerical E0 for normal lanes is
      // still the last parameter response, so normal math remains six clocks.
      // For other non-SiLU 5R/5S results, VALID rises after E5 NBA and its earliest
      // public posedge sampling/retirement is E6. STAGE5A_REFERENCE uses
      // E3/E4; original REFERENCE_MODE uses E1/E2.
      $display("POSTOP_EDGE %s E0=%0d first_effect_sample=%0d effect_after_edge=%0d first_result_sample=%0d retire_sample=%0d math_sample_delta=%0d final_scale_to_acc_ready=%0d",
               label,anchor_edge,first_effect_edge,first_effect_edge-1,result_edge,retire_edge,
               first_effect_edge-anchor_edge,profile == 3 ? ready_edge-last_scale_edge : -1);
      no_backpressure = 0;
    end
  endtask

  // Control and memory-response drivers use negedges/NBA. Public handshakes
  // are sampled at posedges; the cycle counter also uses NBA to keep READY
  // stable during all active-region sampling at that edge.
  always @(posedge clk) begin : monitor
    if (!rst_n) begin
      cycle <= 0; p_pending <= 0; l_pending <= 0; prsp <= 0; lrsp <= 0;
      rng <= 32'h51a65c3d;
      p_poison = 0; l_poison = 0; p_stalled = 0; l_stalled = 0; c_stalled = 0; e_stalled = 0;
    end else begin
      cycle <= cycle+1;
      rng <= {rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};
      if (active_flush_target >= 0) begin
        if (int'(dut.state_q) >= 0 && int'(dut.state_q) <= 25)
          flush_pos_states[int'(dut.state_q)] = 1'b1;
        if (int'(dut.state_q) == active_flush_target) flush_pos_target_hits = flush_pos_target_hits+1;
        if (trace_flush && flush_trace_samples < 48) begin
          $display("FLUSH_TRACE POS cycle=%0d target=%0d state=%0d raw=%b profile=%0d opcode=%0d cmd=%b/%b acc=%b/%b param_req=%b/%b index=%0d param_rsp=%b/%b perr=%b seen=%0d/%0d responses=%0d pending=%b delay=%0d permit=%b",
                   cycle,active_flush_target,int'(dut.state_q),dut.state_q,profile,active.descriptor.opcode,
                   cmd_valid,cmd_ready,acc_valid,acc_ready,preq,pready,pindex,prsp,prsp_ready,perr,
                   pseen,ptotal,prseen,p_pending,pdelay,permit_parameter_response);
          flush_trace_samples = flush_trace_samples+1;
        end
      end
      if (acc_ready && ready_edge < 0) ready_edge = cycle;
      if ((commit_valid || error_valid) && result_edge < 0) result_edge = cycle;
      if (prsp && prsp_ready) begin
        prsp <= 0; prseen = prseen+1; p_poison = 1;
        if (active_packet && !aborting) last_packet_parameter_edge = cycle;
        if (profile == 3 && !active_packet && !aborting) last_scale_edge = cycle;
      end
      if (lrsp && lrsp_ready) begin
        lrsp <= 0; lrseen = lrseen+1; l_poison = 1; last_lut_response_edge = cycle;
      end
      if (preq && pready) begin
        check(!aborting && pseen < ptotal,"unexpected parameter request");
        if (pseen < ptotal) check(int'(pindex) == pqueue[pseen],"parameter request order/index");
        pseen = pseen+1; p_pending <= 1; pending_index <= pindex;
        pdelay = no_backpressure ? 0 : (jobs%2 ? 2 : int'(rng[6:4]));
        if (!no_backpressure && jobs%2 == 0) randomized_requests = randomized_requests+1;
      end
      if (lreq && lready) begin
        if (first_lut_edge < 0) first_lut_edge = cycle;
        check(!aborting && lseen < ltotal,"unexpected LUT request");
        if (lseen < ltotal) check(int'(laddr) == lqueue[lseen],"pre-LUT byte/address mismatch");
        check(saturation_count === golden_count,"pre-LUT count was not applied before lookup");
        lseen = lseen+1; l_pending <= 1; pending_addr <= laddr; pending_lordinal <= lseen;
        ldelay = no_backpressure ? 0 : (jobs%2 ? 3 : int'(rng[9:7]));
        if (!no_backpressure && jobs%2 == 0) randomized_requests = randomized_requests+1;
      end
      if (flush) begin
        check(!cmd_ready && !acc_ready && !preq && !lreq && !commit_valid && !error_valid,"flush output mask");
        p_stalled = 0; l_stalled = 0; c_stalled = 0; e_stalled = 0;
      end else begin
        if (p_stalled) check(preq && pindex === held_index,"parameter request changed under backpressure");
        if (l_stalled) check(lreq && laddr === held_addr,"LUT request changed under backpressure");
        if (c_stalled) check(commit_valid && commit === held_commit,"commit changed under backpressure");
        if (e_stalled) check(error_valid && error_info === held_error,"error changed under backpressure");
        p_stalled = preq && !pready; l_stalled = lreq && !lready;
        c_stalled = commit_valid && !commit_ready; e_stalled = error_valid && !error_ready;
        if (c_stalled) commit_stalls = commit_stalls+1;
        if (e_stalled) error_stalls = error_stalls+1;
        held_index = pindex; held_addr = laddr; held_commit = commit; held_error = error_info;
        if (aborting) check(!commit_valid && !error_valid,"canceled token exposed result");
        if (commit_valid) check(active_packet && expected_detail == 0 && commit === golden,"unsolicited/incorrect commit");
        if (error_valid) check(active_packet && expected_detail != 0,"unsolicited error");
      end
    end
  end
  always @(negedge clk) begin : memory_responses
    if (rst_n) begin
      if (p_poison) begin precord <= '1; perr <= 1; p_poison = 0; poisons = poisons+1; end
      if (l_poison) begin ldata <= 8'hc3; lerr <= 1; l_poison = 0; poisons = poisons+1; end
      if (p_pending && !prsp && permit_parameter_response) begin
        if (pdelay > 0) pdelay = pdelay-1;
        else begin
          p_pending <= 0; prsp <= 1; precord <= pmem[pending_index]; perr <= pending_index == param_fail_index;
        end
      end
      if (l_pending && !lrsp && permit_lut_response) begin
        if (ldelay > 0) ldelay = ldelay-1;
        else begin
          l_pending <= 0; lrsp <= 1; ldata <= lut_value(pending_addr); lerr <= pending_lordinal == lut_fail_ordinal;
        end
      end
    end
  end

  task automatic apply_flush;
    begin
      aborting = 1; flush = 1;
      @(posedge clk);
      @(negedge clk); flush = 0; #1; golden_count = 0;
      check(saturation_count == 0,"flush did not clear saturation count");
    end
  endtask
  task automatic replay(input logic resadd_replay = 1'b0);
    begin
      wait_idle(); check(!commit_valid && !error_valid,"stale result after cancel");
      active_packet = 0; aborting = 0; aborts = aborts+1;
      if (resadd_replay) begin
        setup(3,1'b0,1'b0,1'b0); branch_mult[0] = 7; branch_value[0][3] = -9;
      end else begin
        setup(0,1'b0,1'b0,1'b0); bias[3] = 7; mult[3] = 3; values[3] = -9;
      end
      start_command(); run_packet(4'b1010,1'b1);
    end
  endtask
  task automatic flush_state(input integer target);
    integer guard, sampled_state, neg_target_hits;
    logic [25:0] neg_states;
    begin
      active_flush_target = target; flush_trace_samples = 0; flush_pos_target_hits = 0;
      flush_pos_states = '0; neg_states = '0; neg_target_hits = 0;
      setup(target == 13 || target == 14 || target >= 19 ? 3 : 0,1'b0,1'b0,1'b1);
      if (profile != 3) cmd.descriptor.has_shortcut = 0;
      if (trace_flush)
        $display("FLUSH_TRACE BEGIN target=%0d profile=%0d opcode=%0d shortcut=%b state_bits=%0d expected_cfg_max=13 expected_cfg_delta=14 expected_num=6 expected_clip=15 expected_apply=16 expected_rne_prep=17 expected_rne_round=18",
                 target,profile,cmd.descriptor.opcode,cmd.descriptor.has_shortcut,$bits(dut.state_q));
      values[0] = 300; start_command();
      if (target != 13 && target != 14) send_packet(4'hf,1'b1);
      guard = 0;
      sampled_state = int'(dut.state_q);
      check(!$isunknown(dut.state_q),"unknown DUT state at flush-target initial sample");
      if (sampled_state >= 0 && sampled_state <= 25) neg_states[sampled_state] = 1'b1;
      if (sampled_state == target) neg_target_hits = neg_target_hits+1;
      // Compare the explicit opposite-edge sample. In the local XSim run,
      // a direct hierarchical enum cast inside the while condition failed
      // to exit even though both posedge and negedge traces observed target.
      while (sampled_state != target && guard < 10000) begin
        @(negedge clk); #1; guard = guard+1;
        sampled_state = int'(dut.state_q);
        check(!$isunknown(dut.state_q),"unknown DUT state while waiting for flush target");
        if (sampled_state >= 0 && sampled_state <= 25) neg_states[sampled_state] = 1'b1;
        if (sampled_state == target) neg_target_hits = neg_target_hits+1;
        if (trace_flush && guard <= 48)
          $display("FLUSH_TRACE NEG cycle=%0d guard=%0d target=%0d state=%0d raw=%b profile=%0d acc_ready=%b parameter=%0d/%0d responses=%0d",
                   cycle,guard,target,sampled_state,dut.state_q,profile,acc_ready,pseen,ptotal,prseen);
      end
      if (guard == 10000) begin
        $display("FLUSH_WATCHDOG target=%0d actual=%0d raw=%b profile=%0d opcode=%0d shortcut=%b jobs=%0d cycle=%0d ptotal=%0d pseen=%0d prseen=%0d preq=%b pready=%b prsp=%b prsp_ready=%b pending=%b delay=%0d permit=%b cmd_ready=%b acc_ready=%b commit_valid=%b error_valid=%b error_detail=%h pos_states=%h neg_states=%h pos_hits=%0d neg_hits=%0d",
                 target,int'(dut.state_q),dut.state_q,profile,active.descriptor.opcode,active.descriptor.has_shortcut,
                 jobs,cycle,ptotal,pseen,prseen,preq,pready,prsp,prsp_ready,p_pending,pdelay,
                 permit_parameter_response,cmd_ready,acc_ready,commit_valid,error_valid,error_info.detail,
                 flush_pos_states,neg_states,flush_pos_target_hits,neg_target_hits);
        $fatal(1,"flush target state=%0d watchdog",target);
      end
      if (sampled_state !== target || dut.state_q !== target)
        $fatal(1,"flush target precision failure target=%0d sampled=%0d actual=%0d raw=%b",
               target,sampled_state,dut.state_q,dut.state_q);
      if (trace_flush)
        $display("FLUSH_TRACE HIT target=%0d actual=%0d guard=%0d pos_states=%h neg_states=%h pos_hits=%0d neg_hits=%0d",
                 target,int'(dut.state_q),guard,flush_pos_states,neg_states,flush_pos_target_hits,neg_target_hits);
      apply_flush(); check(cmd_ready,"internal arithmetic/config token incorrectly entered drain");
      active_flush_target = -1;
      state_flushes = state_flushes+1; replay(target >= 19);
    end
  endtask
  task automatic reset_state(input integer target);
    integer guard, sampled_state;
    begin
      setup(3,0,0,1); start_command(); send_packet(4'hf,1);
      guard = 0; sampled_state = int'(dut.state_q);
      while (sampled_state != target && guard < 10000) begin
        @(negedge clk); #1; guard = guard+1; sampled_state = int'(dut.state_q);
      end
      if (guard == 10000 || dut.state_q !== target) $fatal(1,"reset target precision state=%0d",target);
      check(!p_pending && !prsp && !l_pending && !lrsp,"reset test requires completed command preload");
      aborting = 1; rst_n = 0;
      repeat (2) @(negedge clk);
      #1; check(!commit_valid && !error_valid && saturation_count == 0,"reset did not invalidate RESADD token");
      rst_n = 1; #1; golden_count = 0;
      reset_checks = reset_checks+1; replay(1'b1);
    end
  endtask
  task automatic flush_memory(input logic use_lut, input logic same_response_edge);
    integer guard;
    begin
      setup(0,1'b0,use_lut,1'b0); values[0] = 300;
      if (use_lut) permit_lut_response = 0; else permit_parameter_response = 0;
      start_command(); send_packet(4'hf,1'b1); guard = 0;
      while (!(use_lut ? l_pending : p_pending) && guard < 10000) begin @(negedge clk); #1; guard = guard+1; end
      if (guard == 10000) $fatal(1,"memory flush request watchdog");
      if (same_response_edge) begin
        if (use_lut) permit_lut_response = 1; else permit_parameter_response = 1;
        while (!(use_lut ? lrsp : prsp)) begin @(negedge clk); #1; end
      end
      apply_flush();
      if (!same_response_edge) check(!cmd_ready,"accepted memory request was not drained");
      permit_parameter_response = 1; permit_lut_response = 1; wait_idle();
      check(prseen == pseen && lrseen == lseen,"flush lost/double-consumed memory response");
      drains = drains+1; replay();
    end
  endtask

  initial begin : tests
    integer lane, test_profile, mode;
    cmd_valid = 0; acc_valid = 0; cmd = '0; active = '0; acc = '0; b0 = 0; b1 = 0; b2 = 0;
    commit_ready = 0; error_ready = 0; precord = 0; perr = 0; ldata = 0; lerr = 0;
    active_packet = 0; aborting = 0; golden_count = 0; ptotal = 0; ltotal = 0; pseen = 0; lseen = 0;
    prseen = 0; lrseen = 0; ready_edge = -1; result_edge = -1; expected_detail = 0;
    permit_parameter_response = 1; permit_lut_response = 1; no_backpressure = 0;
    reference_mode = $test$plusargs("REFERENCE_MODE");
    stage5a_reference = $test$plusargs("STAGE5A_REFERENCE");
    stage5r_reference = $test$plusargs("STAGE5R_REFERENCE");
    stage5s_reference = $test$plusargs("STAGE5S_REFERENCE");
    if ((int'(reference_mode)+int'(stage5a_reference)+int'(stage5r_reference)+int'(stage5s_reference)) > 1)
      $fatal(1,"select at most one reference mode");
    trace_flush = $test$plusargs("TRACE_FLUSH");
    repeat (4) @(negedge clk); #1; rst_n = 1; repeat (2) @(negedge clk); #1;
    // All arithmetic families, signed ties, shift zero and a final-lane record
    // with a distinct nonzero result; accepted input/parameter buses are poisoned.
    setup(0,0,0,0);
    values[0] = 3; values[1] = 5; values[2] = -3; values[3] = -5;
    for (lane = 0; lane < 4; lane = lane+1) shifts[lane] = 1;
    start_command(); run_packet(4'hf,1);
    setup(0,0,0,0); bias[3] = 11; mult[3] = 7; values[3] = -9; shifts[3] = 1;
    start_command(); run_packet(4'b1010,1);
    setup(0,1,0,0); values[0] = -200; values[1] = 300; values[2] = 127; values[3] = -128;
    start_command(); run_packet(4'hf,1);
    setup(1,0,0,0);
    offsets[0] = 64'sh8000000000000000; offsets[1] = 64'sh7fffffffffffffff;
    mult[0] = 0; mult[1] = 0; shifts[0] = 63; shifts[1] = 63;
    mult[2] = -2; offsets[2] = 1; shifts[2] = 1; values[2] = -3;
    start_command(); run_packet(4'hf,1);
    setup(1,0,0,0); mult[0] = 0; mult[1] = 0;
    offsets[0] = 64'sh8000000000000000; offsets[1] = 64'sh7fffffffffffffff;
    start_command(); run_packet(4'b0011,1);
    setup(1,0,0,0);
    for (lane = 0; lane < 4; lane = lane+1) begin mult[lane] = 0; shifts[lane] = 63; end
    offsets[0] = 64'sd4611686018427387904; offsets[1] = -64'sd4611686018427387904;
    offsets[2] = 64'sd6917529027641081856; offsets[3] = -64'sd6917529027641081856;
    start_command(); run_packet(4'hf,1);
    setup(2,0,0,0); mult[0] = 3; shifts[0] = 2; start_command(); run_packet(4'hf,1);
    setup(2,0,0,0); cmd.descriptor.opcode = ABI2_OPCODE_GAP_W; cmd.descriptor.width = 13;
    mult[0] = 1; shifts[0] = 63; values[0] = -2147483647;
    start_command(); run_packet(4'b0101,1);
    // Bias overflow must not disappear when the multiplier is zero.
    for (mode = 0; mode < 2; mode = mode+1) begin
      setup(0,0,0,0); values[3] = mode == 0 ? 32'sh7fffffff : 32'sh80000000;
      bias[3] = mode == 0 ? 1 : -1; mult[3] = 0; values[0] = 300;
      start_command(); run_packet(4'hf,1);
      setup(1,0,0,0); values[3] = mode == 0 ? 1 : -1;
      offsets[3] = mode == 0 ? 64'sh7fffffffffffffff : 64'sh8000000000000000;
      start_command(); run_packet(4'hf,1);
    end
    setup(3,0,0,0); start_command(); run_packet(4'hf,1);
    setup(3,1,0,1); branch_shift[2] = 7; branch_value[0][1] = -127;
    start_command(); run_packet(4'b1010,1);
    // Legal: first prefix=-2^63, next aligned TERM=+2^63, next prefix=0.
    setup(3,0,0,1); branch_shift[0] = 0; branch_shift[1] = 0; branch_shift[2] = 63;
    branch_value[0][0] = -1; branch_value[1][0] = 1; branch_value[2][0] = 0;
    start_command(); run_packet(4'b0001,1);
    // Illegal: graph-order prefix=+2^63, later cancellation yields final zero.
    setup(3,0,0,1); branch_shift[0] = 63; branch_shift[1] = 0; branch_shift[2] = 0;
    branch_value[0][0] = 0; branch_value[1][0] = 1; branch_value[2][0] = -1;
    start_command(); run_packet(4'b0001,1);
    // A previous third branch with shift 63 must not participate in the
    // following two-branch command's max-shift preparation (no reset).
    setup(3,0,0,1); branch_shift[2] = 63; start_command(); run_packet(4'b0000,1);
    setup(3,0,0,0); branch_shift[0] = 0; branch_shift[1] = 0;
    start_command(); run_packet(4'hf,1);
    // Empty packets are tokens even with SiLU/RESADD command preload, and
    // masked invalid arithmetic must not poison active lanes or the count.
    for (test_profile = 0; test_profile < 4; test_profile = test_profile+1) begin
      setup(test_profile,0,test_profile == 0,test_profile == 3);
      start_command(); run_packet(4'b0000,1);
    end
    setup(0,0,0,0); values[0] = 32'sh7fffffff; bias[0] = 1;
    start_command(); run_packet(4'b1010,1);
    // Counter is applied once before LUT/output, retained after last_elem,
    // accumulated across packets, and clamped rather than wrapping.
    setup(0,0,0,0); values[0] = 300; values[1] = -300;
    start_command(); run_packet(4'hf,0); values[2] = 400; run_packet(4'hf,1);
    setup(0,0,0,0); values[0] = 300; values[1] = -300;
    count_seed_enable = 1; count_seed = 32'hfffffffe;
    start_command(); run_packet(4'hf,0); run_packet(4'hf,1);
    // An already retired clipping prefix survives a later whole-packet
    // arithmetic error: lane 0 clips, but lane 3 overflows ACC+bias.
    setup(0,0,0,0); values[0] = 300; bias[3] = 1;
    start_command(); run_packet(4'hf,0); values[3] = 32'sh7fffffff; run_packet(4'hf,1);
    // RESADD: preserve a retired clip count when the next packet overflows,
    // even when another lane in the failing packet would also clip.
    setup(3,0,0,0); branch_mult[0] = 32'sh7fffffff; branch_mult[1] = 0;
    branch_shift[0] = 0; branch_shift[1] = 32;
    for (lane = 0; lane < 4; lane = lane+1) branch_value[0][lane] = 0;
    branch_value[0][0] = 1; start_command(); run_packet(4'hf,0);
    check(golden_count == 1,"RESADD retired clipping prefix not established");
    branch_value[0][0] = 2; branch_value[0][1] = 1; run_packet(4'hf,1);
    check(saturation_count == 1,"RESADD error added/cleared a previous clipping count");
    // A failing parameter response prevents math/count; a later LUT error
    // preserves successful pre-LUT clipping, including prior packet counts.
    setup(0,0,0,0); values[0] = 300; param_fail_index = 17;
    start_command(); run_packet(4'hf,1);
    setup(0,0,1,0); values[0] = 300; values[1] = -300;
    start_command(); run_packet(4'hf,0); lut_fail_ordinal = lseen+2;
    values[2] = 400; run_packet(4'hf,1);
    setup(0,0,0,0); metric("AFFINE");
    setup(1,0,0,0); metric("SSN");
    setup(2,0,0,0); metric("SCALE");
    setup(3,0,0,0); metric("RESADD2");
    setup(3,0,0,1); metric("RESADD3");
    setup(0,0,1,0); metric("SILU");
    if (!reference_mode) begin
      flush_state(13); flush_state(14); flush_state(6); flush_state(15); flush_state(16);
      if (!stage5a_reference) begin flush_state(17); flush_state(18); end
      if (!stage5a_reference && !stage5r_reference) begin
        flush_state(19); flush_state(20); flush_state(21);
        reset_state(19); reset_state(20); reset_state(21);
        if (!stage5s_reference) begin
          flush_state(22); flush_state(23); flush_state(24); flush_state(25);
          reset_state(22); reset_state(23); reset_state(24); reset_state(25);
        end
      end
    end
    flush_memory(0,0); flush_memory(0,1); flush_memory(1,0); flush_memory(1,1);
    check(state_flushes == (reference_mode ? 0 : stage5a_reference ? 5 : stage5r_reference ? 7 : stage5s_reference ? 10 : 14),
          "new-state cancellation coverage");
    check(reset_checks == ((reference_mode || stage5a_reference || stage5r_reference) ? 0 : stage5s_reference ? 3 : 7),
          "new-state reset coverage");
    check(drains == 4 && poisons > 0 && commit_stalls > 0 && error_stalls > 0 && randomized_requests > 0,
          "protocol/poison/stall coverage");
    if (failures != 0) $fatal(1,"abi2_postop_pipeline_tb FAIL failures=%0d",failures);
    $display("abi2_postop_pipeline_tb PASS jobs=%0d packets=%0d errors=%0d aborted=%0d state_flushes=%0d resets=%0d drains=%0d poisons=%0d randomized_requests=%0d",
             jobs,packets,errors,aborts,state_flushes,reset_checks,drains,poisons,randomized_requests);
    $finish;
  end
  initial begin #20000000; $fatal(1,"post-op pipeline global watchdog"); end
endmodule
