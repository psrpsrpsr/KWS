`timescale 1ns/1ps

// Stage-5S exact arithmetic test. Only public commands/packets/responses drive
// the DUT. Read-only stage observations expose errors hidden by truncation,
// clipping or whole-packet rejection. Golden uses signed128 multiply/range
// comparisons, rather than DUT sign-extension checks or arithmetic helpers.
module abi2_postop_resadd_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;
  typedef logic signed [127:0] wide_t;
  localparam wide_t MIN64 = -128'sd9223372036854775808;
  localparam wide_t MAX64 = 128'sd9223372036854775807;
  logic clk = 0, rst_n = 0;
  always #5 clk = ~clk;
  logic cmd_valid = 0, cmd_ready, acc_valid = 0, acc_ready;
  abi2_op_command_t cmd;
  abi2_acc32_packet_t acc;
  act8_t [3:0] b0, b1, b2;
  logic preq, pready = 0, prsp = 0, prsp_ready, perr = 0;
  abi2_param_index_t pindex;
  abi2_parameter_record_raw_t precord = '0;
  logic lreq, lrsp_ready;
  logic [11:0] laddr;
  logic commit_valid, commit_ready = 0, error_valid, error_ready = 0, busy;
  abi2_a8_commit_packet_t commit, expected_commit;
  abi2_runtime_error_t error_info;
  logic [31:0] saturation_count;
  integer multipliers [0:2], shifts [0:2], values [0:2][0:3];
  integer branches, common_shift;
  logic [3:0] lane_mask, prefix_error, final_error;
  logic [3:0][2:0][39:0] expected_product;
  logic [3:0][2:0][127:0] expected_term;
  logic [3:0][127:0] expected_prefix;
  logic [3:0][63:0] expected_num;
  integer expected_clips, expected_requests = 0, seen_requests = 0, seen_responses = 0;
  integer cases = 0, success = 0, errors = 0, failures = 0, cycle = 0;
  integer packet_edge, first_result_edge, latency_checks = 0;
  integer stage_visits [0:3], product_checks = 0, term_checks = 0, prefix_checks = 0, numerator_checks = 0;
  integer delta_hits [0:63], empty_cases = 0, sparse_cases = 0;
  integer prefix0_overflows = 0, prefix01_overflows = 0, final_only_overflows = 0;
  integer canceled_overflows = 0, legal_wide_terms = 0, masked_wide_terms = 0;
  integer negative_overflows = 0, positive_overflows = 0, poison_count = 0;
  integer request_stalls = 0, output_stalls = 0;
  logic active_packet = 0, p_stalled = 0, o_stalled = 0;
  abi2_param_index_t held_index;
  abi2_a8_commit_packet_t held_commit;
  abi2_runtime_error_t held_error;
  logic held_commit_valid, held_error_valid;
  logic [31:0] vector_rng = 32'h612ad903;

  abi2_shared_postop dut (
    .clk_i(clk), .rst_ni(rst_n), .flush_i(1'b0),
    .hard_flush_i(1'b0),
    .cmd_valid_i(cmd_valid), .cmd_ready_o(cmd_ready), .cmd_i(cmd),
    .acc_valid_i(acc_valid), .acc_ready_o(acc_ready), .acc_i(acc),
    .resadd_branch0_i(b0), .resadd_branch1_i(b1), .resadd_branch2_i(b2),
    .parameter_req_valid_o(preq), .parameter_req_ready_i(pready), .parameter_req_index_o(pindex),
    .parameter_rsp_valid_i(prsp), .parameter_rsp_ready_o(prsp_ready),
    .parameter_rsp_record_i(precord), .parameter_rsp_error_i(perr),
    .lut_req_valid_o(lreq), .lut_req_ready_i(1'b1), .lut_req_addr_o(laddr),
    .lut_rsp_valid_i(1'b0), .lut_rsp_ready_o(lrsp_ready), .lut_rsp_data_i(8'h00), .lut_rsp_error_i(1'b0),
    .commit_valid_o(commit_valid), .commit_ready_i(commit_ready), .commit_o(commit),
    .error_valid_o(error_valid), .error_ready_i(error_ready), .error_o(error_info),
    .saturation_count_o(saturation_count), .busy_o(busy)
  );
  task automatic step;
    @(negedge clk); #1;
  endtask
  task automatic check(input logic ok, input string reason);
    if (ok !== 1'b1) begin
      failures = failures+1;
      $display("FAIL RESADD case=%0d cycle=%0d state=%0d %s",cases,cycle,dut.state_q,reason);
      if (failures >= 16) $fatal(1,"RESADD failure limit");
    end
  endtask
  function automatic logic [31:0] next_random(input logic [31:0] old);
    logic [31:0] value;
    begin value = old^(old<<13); value = value^(value>>17); next_random = value^(value<<5); end
  endfunction
  function automatic wide_t rne(input wide_t value, input integer amount);
    wide_t mag, divisor, quotient, remainder;
    begin
      mag = value < 0 ? -value : value;
      divisor = 128'sd1 <<< amount;
      quotient = mag/divisor; remainder = mag%divisor;
      if (remainder*2 > divisor || (remainder*2 == divisor && quotient%2 != 0)) quotient = quotient+1;
      rne = value < 0 ? -quotient : quotient;
    end
  endfunction
  function automatic abi2_parameter_record_raw_t scale_record(input integer branch);
    begin
      scale_record = '0;
      scale_record[PARAMETER_TYPE_LSB +: $bits(abi2_parameter_type_e)] = ABI2_PARAMETER_TYPE_SCALE;
      scale_record[PARAMETER_VERSION_LSB +: PARAMETER_TYPE_LSB-PARAMETER_VERSION_LSB] = PARAMETER_RECORD_VERSION;
      scale_record[PARAM_SCALE_MULTIPLIER_LSB +: PARAM_SCALE_MULTIPLIER_WIDTH] = multipliers[branch];
      scale_record[PARAM_SCALE_SHIFT_LSB +: PARAM_SCALE_SHIFT_WIDTH] = shifts[branch];
      scale_record[PARAM_SCALE_DIVISOR_LSB +: PARAM_SCALE_DIVISOR_WIDTH] = 1;
      scale_record[PARAM_SCALE_BRANCH_ID_LSB +: PARAM_SCALE_BRANCH_ID_WIDTH] = branch;
      scale_record[PARAM_SCALE_FLAGS_LSB +: PARAM_SCALE_FLAGS_WIDTH] = PARAM_SCALE_FLAGS_REQUIRED_VALUE;
    end
  endfunction
  task automatic clear_vectors;
    begin
      for (integer b = 0; b < 3; b = b+1) begin
        multipliers[b] = 1; shifts[b] = 0;
        for (integer l = 0; l < 4; l = l+1) values[b][l] = 0;
      end
    end
  endtask
  task automatic build_expected(input logic relu);
    wide_t product, term, sum, rounded, activated;
    logic bad, outside_term;
    begin
      common_shift = 0;
      for (integer b = 0; b < branches; b = b+1)
        if (shifts[b] > common_shift) common_shift = shifts[b];
      expected_product = '0; expected_term = '0; expected_prefix = '0;
      expected_num = '0; prefix_error = '0; final_error = '0;
      expected_commit = '0; expected_clips = 0; acc = '0;
      acc.job_id = cmd.job_id; acc.op_tag = cmd.op_tag; acc.descriptor_index = cmd.descriptor_index;
      acc.h = 0; acc.last_elem = 1; acc.lane_valid = lane_mask;
      expected_commit.job_id = cmd.job_id; expected_commit.op_tag = cmd.op_tag;
      expected_commit.descriptor_index = cmd.descriptor_index;
      expected_commit.last_elem = 1; expected_commit.lane_valid = lane_mask;
      for (integer l = 0; l < 4; l = l+1) begin
        acc.oc[l] = l; acc.dst_addr[l] = 100+l; acc.lane_data[l] = 32'sh80000000;
        expected_commit.dst_addr[l] = 100+l;
        b0[l] = values[0][l]; b1[l] = values[1][l]; b2[l] = values[2][l];
        sum = 0; bad = 0; outside_term = 0;
        for (integer b = 0; b < branches; b = b+1) begin
          product = wide_t'(values[b][l])*wide_t'(multipliers[b]);
          term = product*(128'sd1 <<< (common_shift-shifts[b]));
          if (!lane_mask[l]) begin
            if (term < MIN64 || term > MAX64) masked_wide_terms = masked_wide_terms+1;
          end else begin
            expected_product[l][b] = product[39:0]; expected_term[l][b] = term;
            delta_hits[common_shift-shifts[b]] = delta_hits[common_shift-shifts[b]]+1;
            outside_term = outside_term || (term < MIN64 || term > MAX64);
            sum = sum+term;
            if (sum < MIN64 || sum > MAX64) begin
              if (b == 0) prefix0_overflows = prefix0_overflows+1;
              if (b == 1) prefix01_overflows = prefix01_overflows+1;
              if (b == 2 && !bad) final_only_overflows = final_only_overflows+1;
              if (sum < MIN64) negative_overflows = negative_overflows+1;
              else positive_overflows = positive_overflows+1;
              bad = 1;
            end
            if (b == 1) begin expected_prefix[l] = sum; prefix_error[l] = bad; end
          end
        end
        if (lane_mask[l]) begin
          expected_num[l] = sum[63:0]; final_error[l] = bad;
          if (bad && sum >= MIN64 && sum <= MAX64) canceled_overflows = canceled_overflows+1;
          if (!bad && outside_term) legal_wide_terms = legal_wide_terms+1;
          if (!bad) begin
            rounded = rne(sum,common_shift); activated = relu && rounded < 0 ? 0 : rounded;
            if (activated > 127) begin expected_commit.lane_data[l] = 127; expected_clips = expected_clips+1; end
            else if (activated < -128) begin expected_commit.lane_data[l] = 8'h80; expected_clips = expected_clips+1; end
            else expected_commit.lane_data[l] = activated[7:0];
          end
        end
      end
      if (|final_error) expected_clips = 0; // whole-packet atomicity
    end
  endtask

  task automatic run_case(input integer branch_count, input logic [3:0] mask, input logic relu);
    integer guard;
    begin
      guard = 0;
      while (!cmd_ready && guard < 1000) begin step(); guard = guard+1; end
      if (guard == 1000) $fatal(1,"RESADD idle watchdog");
      step(); cases = cases+1; branches = branch_count; lane_mask = mask;
      if (mask == 0) empty_cases = empty_cases+1;
      else if (mask != 15) sparse_cases = sparse_cases+1;
      cmd = '0; cmd.job_id = 16'hc000+cases; cmd.op_tag = cases%69; cmd.descriptor_index = cases%69;
      cmd.descriptor.opcode = ABI2_OPCODE_RESADD; cmd.descriptor.engine = ABI2_ENGINE_NFU;
      cmd.descriptor.cout = 4; cmd.descriptor.cin = 4; cmd.descriptor.hout = 1;
      cmd.descriptor.hin = 1; cmd.descriptor.width = 1; cmd.descriptor.param_base = 16;
      cmd.descriptor.has_shortcut = branches == 3; cmd.descriptor.fuse_relu = relu;
      build_expected(relu); expected_requests = expected_requests+branches;
      cmd_valid = 1; @(posedge clk); check(cmd_ready,"command acceptance"); step(); cmd_valid = 0;
      for (integer b = 0; b < branches; b = b+1) begin
        guard = 0;
        while (!preq && guard < 1000) begin step(); guard = guard+1; end
        if (guard == 1000) $fatal(1,"RESADD parameter request watchdog");
        repeat ((cases+b)%4) step();
        check(pindex == 17+b,"parameter request order/index");
        pready = 1; @(posedge clk); check(preq && pindex == 17+b,"parameter request handshake");
        step(); pready = 0;
        repeat ((cases*3+b)%5) step();
        prsp = 1; precord = scale_record(b); perr = 0;
        @(posedge clk); check(prsp_ready,"parameter response handshake");
        step(); prsp = 0; precord = '1; perr = 1; poison_count = poison_count+1;
      end
      guard = 0;
      while (!acc_ready && guard < 1000) begin step(); guard = guard+1; end
      if (guard == 1000) $fatal(1,"RESADD packet-ready watchdog");
      check(seen_requests == expected_requests && seen_responses == expected_requests,"preload conservation");
      step(); active_packet = 1; first_result_edge = -1; acc_valid = 1;
      @(posedge clk); check(acc_ready,"packet acceptance"); packet_edge = cycle;
      step(); acc_valid = 0; acc = '1; b0 = '1; b1 = '1; b2 = '1;
      guard = 0;
      while (!commit_valid && !error_valid && guard < 1000) begin step(); guard = guard+1; end
      if (guard == 1000) $fatal(1,"RESADD result watchdog");
      repeat (1+cases%5) step();
      check(saturation_count == expected_clips,"clipping counter / error atomicity");
      if (|final_error) begin
        check(error_valid && !commit_valid && error_info.error_class == ABI2_RUNTIME_ERROR_POSTOP &&
              error_info.detail == 8'h0b && error_info.descriptor_index == cmd.descriptor_index,"prefix-overflow error identity");
        errors = errors+1; error_ready = 1;
      end else begin
        check(commit_valid && !error_valid && commit === expected_commit,"exact output packet");
        success = success+1; commit_ready = 1;
      end
      @(posedge clk); step(); commit_ready = 0; error_ready = 0; active_packet = 0;
      check(cmd_ready && !busy && !preq && !lreq,"retirement/unsolicited request");
      check(first_result_edge-packet_edge == 13,"RESADD public packet-to-first-result must be thirteen cycles");
      latency_checks = latency_checks+1;
      for (integer s = 0; s < 4; s = s+1)
        check(stage_visits[s] == cases,$sformatf("stage %0d observation lost/duplicated",s));
    end
  endtask

  always @(posedge clk) begin
    if (!rst_n) begin cycle <= 0; p_stalled = 0; o_stalled = 0; end
    else begin
      cycle <= cycle+1;
      if (preq && pready) seen_requests = seen_requests+1;
      if (prsp && prsp_ready) seen_responses = seen_responses+1;
      if (p_stalled) check(preq && pindex === held_index,"stalled request changed");
      p_stalled = preq && !pready; held_index = pindex;
      if (p_stalled) request_stalls = request_stalls+1;
      if (o_stalled) check(commit_valid === held_commit_valid && error_valid === held_error_valid &&
                           commit === held_commit && error_info === held_error,"stalled output/error changed");
      o_stalled = (commit_valid && !commit_ready) || (error_valid && !error_ready);
      if (o_stalled) output_stalls = output_stalls+1;
      held_commit = commit; held_error = error_info; held_commit_valid = commit_valid; held_error_valid = error_valid;
      check(!lreq,"unexpected RESADD LUT request");
      if (active_packet) check(!preq,"extra parameter request after RESADD packet acceptance");
      if (commit_valid || error_valid) begin
        check(active_packet,"unsolicited result");
        if (first_result_edge < 0) first_result_edge = cycle;
        check(saturation_count == expected_clips,"public saturation count");
        if (|final_error) check(error_valid && !commit_valid,"overflow packet leaked commit");
        else check(commit_valid && !error_valid && commit === expected_commit,"public result mismatch");
      end
      if (dut.state_q == 20) begin
        check(active_packet,"product ownership"); stage_visits[0] = stage_visits[0]+1;
        for (integer l = 0; l < 4; l = l+1) for (integer b = 0; b < 3; b = b+1) begin
          check(dut.resadd_product_q[l][b] === expected_product[l][b],$sformatf("40-bit product lane=%0d branch=%0d",l,b));
          product_checks = product_checks+1;
        end
      end
      if (dut.state_q == 21) begin
        check(active_packet,"alignment ownership"); stage_visits[1] = stage_visits[1]+1;
        for (integer l = 0; l < 4; l = l+1) for (integer b = 0; b < 3; b = b+1) begin
          check(dut.resadd_term_q[l][b] === expected_term[l][b],$sformatf("128-bit alignment lane=%0d branch=%0d",l,b));
          term_checks = term_checks+1;
        end
      end
      if (dut.state_q == 6) begin
        check(active_packet,"prefix ownership"); stage_visits[2] = stage_visits[2]+1;
        for (integer l = 0; l < 4; l = l+1) begin
          check(dut.resadd_prefix01_q[l] === expected_prefix[l] && dut.resadd_prefix_error_q[l] === prefix_error[l],
                $sformatf("128-bit prefix01/sticky error lane=%0d",l)); prefix_checks = prefix_checks+1;
        end
      end
      if (dut.state_q == 17) begin
        check(active_packet,"numerator ownership"); stage_visits[3] = stage_visits[3]+1;
        for (integer l = 0; l < 4; l = l+1) begin
          check(dut.num_candidate_q[l] === expected_num[l] && dut.num_error_q[l] === final_error[l],
                $sformatf("final numerator/error lane=%0d",l)); numerator_checks = numerator_checks+1;
        end
      end
    end
  end

  initial begin : tests
    integer d, count, sample, sign_case, branch_pick;
    logic [3:0] mask;
    cmd = '0; acc = '0; b0 = '0; b1 = '0; b2 = '0; expected_commit = '0;
    first_result_edge = -1;
    for (integer i = 0; i < 4; i = i+1) stage_visits[i] = 0;
    for (integer i = 0; i < 64; i = i+1) delta_hits[i] = 0;
    repeat (4) step(); rst_n = 1;
    // Legal oversized second and third terms; neither may be checked alone.
    clear_vectors(); shifts[2] = 63; multipliers[2] = 0; values[0][0] = -1; values[1][0] = 1;
    run_case(3,4'h1,0);
    clear_vectors(); shifts[0] = 63; multipliers[0] = 0; values[1][0] = -1; values[2][0] = 1;
    run_case(3,4'h1,0);
    clear_vectors(); shifts[0] = 1; shifts[1] = 1; shifts[2] = 63;
    multipliers[1] = 3; multipliers[2] = 0; values[0][0] = 1; values[1][0] = -1;
    run_case(3,4'h1,0);
    for (sign_case = 0; sign_case < 2; sign_case = sign_case+1) begin
      // First or second prefix invalid, final sum returns to zero.
      clear_vectors(); shifts[2] = 63; multipliers[2] = 0;
      values[0][0] = sign_case ? -2 : 1; values[1][0] = -values[0][0]; run_case(3,4'h1,0);
      clear_vectors(); shifts[0] = 63; multipliers[0] = 0;
      values[1][0] = sign_case ? -2 : 1; values[2][0] = -values[1][0]; run_case(3,4'h1,0);
      // Only the last prefix overflows; both earlier prefixes are valid.
      clear_vectors(); shifts[0] = 63; multipliers[0] = 0;
      shifts[1] = sign_case ? 0 : 1; shifts[2] = shifts[1];
      values[1][0] = sign_case ? -1 : 1; values[2][0] = values[1][0]; run_case(3,4'h1,0);
    end
    clear_vectors(); shifts[0] = 1; shifts[1] = 1;
    values[0][0] = 3; values[0][1] = 5; values[0][2] = -3; values[0][3] = -5;
    run_case(2,4'hf,0); run_case(2,4'hf,1);
    // All alignment distances, two/three branches, lane masks and extremes.
    for (d = 0; d < 64; d = d+1) for (count = 2; count <= 3; count = count+1)
      for (sample = 0; sample < 8; sample = sample+1) begin
        clear_vectors();
        for (integer b = 0; b < 3; b = b+1) begin
          vector_rng = next_random(vector_rng);
          multipliers[b] = sample == 0 ? 32'sh7fffffff : sample == 1 ? 0 : sample == 2 ? 1 : int'(vector_rng & 32'h7fffffff);
          shifts[b] = d;
          for (integer l = 0; l < 4; l = l+1) begin
            vector_rng = next_random(vector_rng);
            values[b][l] = sample == 0 ? (l%2 ? 127 : -128) : int'(vector_rng[7:0])-128;
          end
        end
        branch_pick = sample%count; shifts[branch_pick] = 0;
        if (count == 2) shifts[2] = 63; // stale/inactive third record
        mask = sample == 0 ? 4'hf : sample == 1 ? 4'h0 : sample == 2 ? 4'ha : vector_rng[3:0];
        run_case(count,mask,sample[0]);
      end
    check(product_checks == cases*12 && term_checks == cases*12 && prefix_checks == cases*4 && numerator_checks == cases*4,
          "nonvacuous full-stage comparison counts");
    for (integer i = 0; i < 64; i = i+1) check(delta_hits[i] > 0,$sformatf("uncovered alignment delta %0d",i));
    check(prefix0_overflows > 0 && prefix01_overflows > 0 && final_only_overflows > 0 &&
          canceled_overflows > 0 && legal_wide_terms > 0 && masked_wide_terms > 0 &&
          positive_overflows > 0 && negative_overflows > 0,"prefix/overflow corner coverage");
    check(empty_cases > 0 && sparse_cases > 0 && request_stalls > 0 && output_stalls > 0 &&
          seen_requests == expected_requests && seen_responses == expected_requests && success+errors == cases,
          "protocol/mask/accounting coverage");
    if (failures) $fatal(1,"abi2_postop_resadd_tb FAIL failures=%0d",failures);
    $display("RESADD_METRIC packet_to_first_result=13 checks=%0d",latency_checks);
    $display("abi2_postop_resadd_tb PASS cases=%0d success=%0d errors=%0d products=%0d terms=%0d prefixes=%0d numerators=%0d prefix0_bad=%0d prefix01_bad=%0d final_only_bad=%0d canceled_bad=%0d legal_wide_terms=%0d masked_wide_terms=%0d empty=%0d sparse=%0d parameter_requests=%0d poisoned_responses=%0d",
             cases,success,errors,product_checks,term_checks,prefix_checks,numerator_checks,prefix0_overflows,prefix01_overflows,
             final_only_overflows,canceled_overflows,legal_wide_terms,masked_wide_terms,empty_cases,sparse_cases,seen_requests,poison_count);
    $finish;
  end
  initial begin #20000000; $fatal(1,"RESADD global watchdog"); end
endmodule
