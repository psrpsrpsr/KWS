`timescale 1ns/1ps

// High-density stage-5R test through real SSN commands/parameter responses.
// SSN multiplier=0 and signed offset=N provide every legal INT64 numerator.
// The independent 128-bit oracle uses sign/magnitude division and remainder.
// Internal registers are read ONLY to expose errors hidden by A8 saturation;
// no arithmetic, error or state signal is forced/deposited by this testbench.
module abi2_postop_rne_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;
  typedef logic signed [127:0] wide_t;
  localparam wide_t MIN64 = -128'sd9223372036854775808;
  localparam wide_t MAX64 = 128'sd9223372036854775807;
  localparam int PTYPE_W = $bits(abi2_parameter_type_e);
  localparam int VERSION_W = PARAMETER_TYPE_LSB-PARAMETER_VERSION_LSB;

  logic clk = 0, rst_n = 0;
  always #5 clk = ~clk;
  logic cmd_valid = 0, cmd_ready, acc_valid = 0, acc_ready;
  abi2_op_command_t cmd;
  abi2_acc32_packet_t acc;
  logic preq, pready, prsp = 0, prsp_ready, perr = 0;
  abi2_param_index_t pindex;
  abi2_parameter_record_raw_t precord = '0;
  logic lreq, lrsp_ready;
  logic [11:0] laddr;
  logic commit_valid, commit_ready = 0, error_valid, busy;
  abi2_a8_commit_packet_t commit, expected_commit;
  abi2_runtime_error_t error_info;
  logic [31:0] saturation_count;
  logic signed [63:0] numerator [0:3];
  integer shift_amount [0:3];
  logic [3:0][63:0] expected_num, expected_q, expected_rounded;
  logic [3:0] expected_increment, mask_saved;
  integer expected_clips, queue [0:3], request_total, request_seen, response_seen;
  integer pending_lane, response_delay;
  logic pending = 0, poison = 0, active_packet = 0;
  logic p_stalled = 0, c_stalled = 0;
  abi2_param_index_t held_index;
  abi2_a8_commit_packet_t held_commit;
  logic [31:0] stall_rng = 32'h58316eaf;
  logic [63:0] vector_rng = 64'h17d3048ab93f62e1;
  integer cycle = 0, packet_edge, last_parameter_edge, first_result_edge;
  integer packets = 0, active_vectors = 0, filtered_vectors = 0, random_vectors = 0;
  integer num_packets = 0, prep_packets = 0, round_packets = 0;
  integer num_lane_checks = 0, prep_lane_checks = 0, rounded_lane_checks = 0;
  integer clipped_lane_checks = 0, unclipped_lane_checks = 0;
  integer shift_hits [0:63], random_hits [0:63];
  integer failures = 0, request_stalls = 0, output_stalls = 0, poisoned_responses = 0;
  integer exact_cases = 0, tie_cases = 0, below_half_cases = 0, above_half_cases = 0;
  integer positive_cases = 0, negative_cases = 0, empty_packets = 0, sparse_packets = 0;
  integer fill = 0, latency_checks = 0, minimum_math_delta = 1000, maximum_math_delta = 0;

  abi2_shared_postop dut (
    .clk_i(clk), .rst_ni(rst_n), .flush_i(1'b0),
    .hard_flush_i(1'b0),
    .cmd_valid_i(cmd_valid), .cmd_ready_o(cmd_ready), .cmd_i(cmd),
    .acc_valid_i(acc_valid), .acc_ready_o(acc_ready), .acc_i(acc),
    .resadd_branch0_i('0), .resadd_branch1_i('0), .resadd_branch2_i('0),
    .parameter_req_valid_o(preq), .parameter_req_ready_i(pready), .parameter_req_index_o(pindex),
    .parameter_rsp_valid_i(prsp), .parameter_rsp_ready_o(prsp_ready),
    .parameter_rsp_record_i(precord), .parameter_rsp_error_i(perr),
    .lut_req_valid_o(lreq), .lut_req_ready_i(1'b1), .lut_req_addr_o(laddr),
    .lut_rsp_valid_i(1'b0), .lut_rsp_ready_o(lrsp_ready), .lut_rsp_data_i(8'h00), .lut_rsp_error_i(1'b0),
    .commit_valid_o(commit_valid), .commit_ready_i(commit_ready), .commit_o(commit),
    .error_valid_o(error_valid), .error_ready_i(1'b0), .error_o(error_info),
    .saturation_count_o(saturation_count), .busy_o(busy)
  );
  assign pready = !pending && !prsp && (stall_rng[0] || cycle%7 == 0);

  task automatic check(input logic ok, input string reason);
    if (ok !== 1'b1) begin
      failures = failures+1;
      $display("FAIL RNE packet=%0d cycle=%0d state=%0d mask=%b %s",packets,cycle,dut.state_q,mask_saved,reason);
      if (failures >= 16) $fatal(1,"RNE failure limit");
    end
  endtask
  function automatic wide_t rounded_reference(input wide_t value, input integer amount);
    wide_t magnitude, denominator, quotient, remainder;
    begin
      magnitude = value < 0 ? -value : value;
      denominator = 128'sd1 <<< amount;
      quotient = magnitude/denominator;
      remainder = magnitude%denominator;
      if (remainder*2 > denominator || (remainder*2 == denominator && quotient%2 != 0)) quotient = quotient+1;
      rounded_reference = value < 0 ? -quotient : quotient;
    end
  endfunction
  function automatic logic [63:0] advance_vector(input logic [63:0] value);
    logic [63:0] result;
    begin
      result = value^(value << 13);
      result = result^(result >> 7);
      advance_vector = result^(result << 17);
    end
  endfunction
  function automatic abi2_parameter_record_raw_t ssn_record(input logic signed [63:0] offset, input integer amount);
    begin
      ssn_record = '0;
      ssn_record[PARAMETER_TYPE_LSB +: PTYPE_W] = ABI2_PARAMETER_TYPE_SSN_CG;
      ssn_record[PARAMETER_VERSION_LSB +: VERSION_W] = PARAMETER_RECORD_VERSION;
      ssn_record[PARAM_SSN_CG_MULTIPLIER_LSB +: PARAM_SSN_CG_MULTIPLIER_WIDTH] = 0;
      ssn_record[PARAM_SSN_CG_OFFSET_LSB +: PARAM_SSN_CG_OFFSET_WIDTH] = offset;
      ssn_record[PARAM_SSN_CG_SHIFT_LSB +: PARAM_SSN_CG_SHIFT_WIDTH] = amount;
      ssn_record[PARAM_SSN_CG_FLAGS_LSB +: PARAM_SSN_CG_FLAGS_WIDTH] = PARAM_SSN_CG_FLAGS_REQUIRED_VALUE;
    end
  endfunction

  task automatic build_expected(input logic [3:0] lane_mask);
    wide_t n, denominator, floor_q, floor_r, rounded, activated, increment;
    begin
      acc = '0; expected_commit = '0; expected_num = '0; expected_q = '0;
      expected_rounded = '0; expected_increment = '0; expected_clips = 0;
      acc.job_id = cmd.job_id; acc.op_tag = cmd.op_tag; acc.descriptor_index = cmd.descriptor_index;
      acc.h = 0; acc.last_elem = 1; acc.lane_valid = lane_mask;
      expected_commit.job_id = cmd.job_id; expected_commit.op_tag = cmd.op_tag;
      expected_commit.descriptor_index = cmd.descriptor_index;
      expected_commit.last_elem = 1; expected_commit.lane_valid = lane_mask;
      request_total = 0; request_seen = 0; response_seen = 0; mask_saved = lane_mask;
      for (integer lane = 0; lane < 4; lane = lane+1) begin
        acc.param_index[lane] = 17+lane; acc.oc[lane] = lane;
        acc.dst_addr[lane] = 100+lane; expected_commit.dst_addr[lane] = 100+lane;
        acc.lane_data[lane] = lane%2 == 0 ? 32'sh7fffffff : 32'sh80000000;
        if (lane_mask[lane]) begin
          queue[request_total] = lane; request_total = request_total+1;
          active_vectors = active_vectors+1; shift_hits[shift_amount[lane]] = shift_hits[shift_amount[lane]]+1;
          n = wide_t'(numerator[lane]); denominator = 128'sd1 <<< shift_amount[lane];
          rounded = rounded_reference(n,shift_amount[lane]);
          // SV integer division truncates toward zero; convert it into floor
          // division independently of any bit-slice or arithmetic shifter.
          floor_q = n/denominator; floor_r = n%denominator;
          if (floor_r < 0) begin floor_q = floor_q-1; floor_r = floor_r+denominator; end
          increment = rounded-floor_q;
          check(increment == 0 || increment == 1,"oracle floor-to-RNE increment not in {0,1}");
          expected_num[lane] = n[63:0]; expected_q[lane] = floor_q[63:0];
          expected_increment[lane] = increment[0]; expected_rounded[lane] = rounded[63:0];
          if (n >= 0) positive_cases = positive_cases+1; else negative_cases = negative_cases+1;
          if (floor_r == 0) exact_cases = exact_cases+1;
          else if (floor_r*2 == denominator) tie_cases = tie_cases+1;
          else if (floor_r*2 < denominator) below_half_cases = below_half_cases+1;
          else above_half_cases = above_half_cases+1;
          activated = cmd.descriptor.fuse_relu && rounded < 0 ? 0 : rounded;
          if (activated > 127) begin expected_commit.lane_data[lane] = 127; expected_clips = expected_clips+1; end
          else if (activated < -128) begin expected_commit.lane_data[lane] = 8'h80; expected_clips = expected_clips+1; end
          else expected_commit.lane_data[lane] = activated[7:0];
          if (rounded > 127 || rounded < -128) clipped_lane_checks = clipped_lane_checks+1;
          else unclipped_lane_checks = unclipped_lane_checks+1;
        end
      end
    end
  endtask

  task automatic run_batch(input logic [3:0] lane_mask);
    integer guard, hold_clocks, anchor, delta;
    begin
      guard = 0;
      while (!cmd_ready && guard < 1000) begin @(negedge clk); #1; guard = guard+1; end
      if (guard == 1000) $fatal(1,"RNE command-ready watchdog");
      check(!pending && !prsp,"new RNE command before old parameter response retired");
      @(negedge clk); #1;
      packets = packets+1; cmd = '0; cmd.job_id = 16'hb000+packets;
      cmd.op_tag = packets%69; cmd.descriptor_index = packets%69;
      cmd.descriptor.opcode = ABI2_OPCODE_DWCONV; cmd.descriptor.engine = ABI2_ENGINE_NFU;
      cmd.descriptor.cout = 4; cmd.descriptor.cin = 4; cmd.descriptor.hout = 1;
      cmd.descriptor.hin = 1; cmd.descriptor.width = 1; cmd.descriptor.param_base = 16;
      cmd.descriptor.fuse_ssn = 1; cmd.descriptor.fuse_relu = packets%2;
      build_expected(lane_mask); cmd_valid = 1;
      if (lane_mask == 0) empty_packets = empty_packets+1;
      else if (lane_mask != 15) sparse_packets = sparse_packets+1;
      @(posedge clk); check(cmd_ready,"RNE command not accepted");
      @(negedge clk); #1; cmd_valid = 0;
      guard = 0;
      while (!acc_ready && guard < 1000) begin @(negedge clk); #1; guard = guard+1; end
      if (guard == 1000) $fatal(1,"RNE accumulator-ready watchdog");
      @(negedge clk); #1; acc_valid = 1; active_packet = 1;
      first_result_edge = -1; last_parameter_edge = -1;
      @(posedge clk); check(acc_ready,"RNE accumulator packet not accepted"); packet_edge = cycle;
      @(negedge clk); #1; acc_valid = 0; acc = '1;
      guard = 0;
      while (!commit_valid && !error_valid && guard < 1000) begin @(negedge clk); #1; guard = guard+1; end
      if (guard == 1000 || error_valid) $fatal(1,"RNE result watchdog/error detail=%h",error_info.detail);
      hold_clocks = packets%6;
      repeat (hold_clocks) begin @(negedge clk); #1; end
      check(commit === expected_commit,"RNE full output packet mismatch");
      check(saturation_count == expected_clips,"RNE saturation-count mismatch");
      commit_ready = 1;
      @(posedge clk);
      @(negedge clk); #1; commit_ready = 0; active_packet = 0;
      check(cmd_ready,"RNE last-element retirement did not return idle");
      check(request_seen == request_total && response_seen == request_seen && !pending && !prsp,
            "RNE parameter transaction conservation");
      check(num_packets == packets && prep_packets == packets && round_packets == packets,
            "RNE numeric observation stage missing/duplicated for this packet");
      anchor = lane_mask == 0 ? packet_edge : last_parameter_edge;
      delta = first_result_edge-anchor;
      check(delta == (lane_mask == 0 ? 10 : 6),
            "normal math is six cycles; empty packet includes four packet-check cycles");
      latency_checks = latency_checks+1;
      if (delta < minimum_math_delta) minimum_math_delta = delta;
      if (delta > maximum_math_delta) maximum_math_delta = delta;
    end
  endtask

  task automatic append_vector(input wide_t value, input integer amount, input logic random_case);
    begin
      if (value >= MIN64 && value <= MAX64) begin
        numerator[fill] = value[63:0]; shift_amount[fill] = amount; fill = fill+1;
        if (random_case) begin random_vectors = random_vectors+1; random_hits[amount] = random_hits[amount]+1; end
        if (fill == 4) begin run_batch(4'hf); fill = 0; end
      end else filtered_vectors = filtered_vectors+1;
    end
  endtask

  always @(posedge clk) begin : monitor
    if (!rst_n) begin
      cycle <= 0; pending <= 0; prsp <= 0; poison = 0; p_stalled = 0; c_stalled = 0;
      stall_rng <= 32'h58316eaf;
    end else begin
      cycle <= cycle+1;
      stall_rng <= {stall_rng[30:0],stall_rng[31]^stall_rng[21]^stall_rng[1]^stall_rng[0]};
      check(!error_valid,"unexpected arithmetic/parameter error for legal signed64 numerator");
      check(!lreq,"unexpected LUT request in pure SSN test");
      if (prsp && prsp_ready) begin
        prsp <= 0; poison = 1; response_seen = response_seen+1; last_parameter_edge = cycle;
      end
      if (preq && pready) begin
        check(active_packet && request_seen < request_total,"unsolicited parameter request");
        if (request_seen < request_total) check(pindex == 17+queue[request_seen],"parameter request order/index mismatch");
        if (pindex < 17 || pindex > 20) $fatal(1,"RNE parameter address outside fixture");
        pending_lane <= int'(pindex)-17; pending <= 1; response_delay = int'(stall_rng[4:3]);
        request_seen = request_seen+1;
      end
      if (p_stalled) check(preq && pindex === held_index,"parameter request changed while stalled");
      if (c_stalled) check(commit_valid && commit === held_commit,"output changed while stalled");
      p_stalled = preq && !pready; c_stalled = commit_valid && !commit_ready;
      if (p_stalled) request_stalls = request_stalls+1;
      if (c_stalled) output_stalls = output_stalls+1;
      held_index = pindex; held_commit = commit;
      if (commit_valid) begin
        if (first_result_edge < 0) first_result_edge = cycle;
        check(active_packet && commit === expected_commit,"unexpected/incorrect public commit");
        check(saturation_count == expected_clips,"public result clipping count mismatch");
      end
      // These states are sampled before NBA at a defined clock edge. At
      // state 18 PREP registers already hold this packet; at state 15 the
      // ROUND registers already hold the exact pre-ReLU/pre-A8 result.
      if (dut.state_q == 17) begin
        check(active_packet && saturation_count == 0,"NUM/PREP token/count alignment");
        num_packets = num_packets+1;
        for (integer lane = 0; lane < 4; lane = lane+1) begin
          check(dut.num_candidate_q[lane] === expected_num[lane],
                $sformatf("numerator lane=%0d got=%h expected=%h",lane,dut.num_candidate_q[lane],expected_num[lane]));
          num_lane_checks = num_lane_checks+1;
        end
      end
      if (dut.state_q == 18) begin
        check(active_packet && saturation_count == 0 && dut.rne_prep_error_q === 4'b0000,
              "PREP stage valid/error/count alignment");
        prep_packets = prep_packets+1;
        for (integer lane = 0; lane < 4; lane = lane+1) begin
          check(dut.rne_quotient_q[lane] === expected_q[lane] && dut.rne_increment_q[lane] === expected_increment[lane],
                $sformatf("PREP lane=%0d N=%h shift=%0d q=%h expected_q=%h inc=%b expected_inc=%b",
                          lane,expected_num[lane],shift_amount[lane],dut.rne_quotient_q[lane],expected_q[lane],
                          dut.rne_increment_q[lane],expected_increment[lane]));
          prep_lane_checks = prep_lane_checks+1;
        end
      end
      if (dut.state_q == 15) begin
        check(active_packet && saturation_count == 0 && dut.rne_round_error_q === 4'b0000,
              "ROUND stage valid/error/count alignment");
        round_packets = round_packets+1;
        for (integer lane = 0; lane < 4; lane = lane+1) begin
          check(dut.rne_rounded_q[lane] === expected_rounded[lane],
                $sformatf("rounded64 lane=%0d N=%h shift=%0d got=%h expected=%h",
                          lane,expected_num[lane],shift_amount[lane],dut.rne_rounded_q[lane],expected_rounded[lane]));
          rounded_lane_checks = rounded_lane_checks+1;
        end
      end
    end
  end
  always @(negedge clk) begin : parameter_model
    if (rst_n) begin
      if (poison) begin precord <= '1; perr <= 1; poison = 0; poisoned_responses = poisoned_responses+1; end
      if (pending && !prsp) begin
        if (response_delay > 0) response_delay = response_delay-1;
        else begin
          pending <= 0; prsp <= 1; perr <= 0;
          precord <= ssn_record(numerator[pending_lane],shift_amount[pending_lane]);
        end
      end
    end
  end

  initial begin : tests
    integer s, q, r, offset, m, lane;
    wide_t denominator, half, center;
    logic [3:0] tail_mask;
    cmd = '0; acc = '0; expected_commit = '0; mask_saved = '0;
    request_total = 0; request_seen = 0; response_seen = 0;
    first_result_edge = -1; last_parameter_edge = -1;
    for (s = 0; s < 64; s = s+1) begin shift_hits[s] = 0; random_hits[s] = 0; end
    repeat (4) @(negedge clk); #1; rst_n = 1;
    for (s = 0; s < 64; s = s+1) begin
      denominator = 128'sd1 <<< s; half = denominator/2;
      append_vector(MIN64,s,0); append_vector(MAX64,s,0);
      append_vector(MIN64+1,s,0); append_vector(MAX64-1,s,0);
      // Positive/negative odd/even floor quotients, exact multiples,
      // half-1, exact half, half+1. Out-of-INT64 candidates are excluded.
      for (q = -3; q <= 3; q = q+1) begin
        center = wide_t'(q)*denominator;
        append_vector(center,s,0);
        for (offset = -1; offset <= 1; offset = offset+1) append_vector(center+half+offset,s,0);
      end
      // A8 and ReLU crossings, with values immediately around rounding
      // transitions rather than only clearly saturated extremes.
      for (q = -130; q <= 130; q = q+1)
        if ((q >= -130 && q <= -126) || (q >= -1 && q <= 1) || (q >= 125 && q <= 130)) begin
          center = wide_t'(q)*denominator;
          append_vector(center,s,0); append_vector(center+half,s,0);
        end
      for (r = 0; r < 64; r = r+1) begin
        vector_rng = advance_vector(vector_rng);
        append_vector(wide_t'($signed(vector_rng)),s,1);
      end
    end
    if (fill != 0) begin
      tail_mask = (1 << fill)-1;
      for (lane = fill; lane < 4; lane = lane+1) begin numerator[lane] = 0; shift_amount[lane] = 0; end
      run_batch(tail_mask); fill = 0;
    end
    // Every lane mask, including empty tokens, after thousands of commands
    // without reset. Inactive lanes must not retain an old quotient/result.
    for (m = 0; m < 16; m = m+1) begin
      numerator[0] = 64'sh8000000000000000; shift_amount[0] = 0;
      numerator[1] = -64'sd5; shift_amount[1] = 1;
      numerator[2] = 64'sh7fffffffffffffff; shift_amount[2] = 63;
      numerator[3] = 64'sd255; shift_amount[3] = 1;
      run_batch(m[3:0]);
    end
    for (s = 0; s < 64; s = s+1)
      check(shift_hits[s] > 64 && random_hits[s] == 64,$sformatf("shift=%0d coverage hits=%0d random=%0d",s,shift_hits[s],random_hits[s]));
    check(random_vectors == 4096,"random vector count");
    check(num_lane_checks == 4*packets && prep_lane_checks == 4*packets && rounded_lane_checks == 4*packets,
          "every physical lane must be observed at NUM/PREP/ROUND stages");
    check(exact_cases > 0 && tie_cases > 0 && below_half_cases > 0 && above_half_cases > 0 &&
          positive_cases > 0 && negative_cases > 0 && clipped_lane_checks > 0 && unclipped_lane_checks > 0,
          "signed/exact/tie/near-half/preclip coverage");
    check(empty_packets > 0 && sparse_packets > 0 && request_stalls > 0 && output_stalls > 0 && poisoned_responses > 0,
          "mask/backpressure/poison coverage");
    if (failures != 0) $fatal(1,"abi2_postop_rne_tb FAIL failures=%0d",failures);
    $display("RNE_METRIC math_sample_delta_min=%0d max=%0d checks=%0d",minimum_math_delta,maximum_math_delta,latency_checks);
    $display("abi2_postop_rne_tb PASS packets=%0d active_vectors=%0d random_vectors=%0d filtered=%0d num_lane_checks=%0d prep_lane_checks=%0d rounded_lane_checks=%0d prep_packets=%0d round_packets=%0d exact=%0d ties=%0d below_half=%0d above_half=%0d preclip_outside_a8=%0d empty=%0d sparse=%0d poisoned_responses=%0d",
             packets,active_vectors,random_vectors,filtered_vectors,num_lane_checks,prep_lane_checks,rounded_lane_checks,
             prep_packets,round_packets,exact_cases,tie_cases,below_half_cases,above_half_cases,clipped_lane_checks,
             empty_packets,sparse_packets,poisoned_responses);
    $finish;
  end
  initial begin #20000000; $fatal(1,"RNE global watchdog"); end
endmodule
