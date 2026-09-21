`timescale 1ns/1ps

// Public-input golden checks plus read-only stage observations. No forces,
// deposits, DUT helper calls or dependence on a changing input after E0.
module abi2_postop_packet_check_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;
  logic clk = 0, rst_n = 0, flush = 0;
  always #5 clk = ~clk;
  logic cmd_valid = 0, cmd_ready, acc_valid = 0, acc_ready;
  abi2_op_command_t cmd = '0, active;
  abi2_acc32_packet_t acc = '0, sample;
  act8_t [3:0] b0 = '0, b1 = '0, b2 = '0;
  logic preq, pready = 0, prsp = 0, prsp_ready, perr = 0;
  abi2_param_index_t pindex;
  abi2_parameter_record_raw_t precord = '0;
  logic lreq, lrsp_ready, commit_valid, commit_ready = 0, error_valid, error_ready = 0, busy;
  logic [11:0] laddr;
  logic [31:0] saturation_count;
  abi2_a8_commit_packet_t commit, golden;
  abi2_runtime_error_t error_info;
  integer profile, branches, expected_group, expected_offset, detail;
  integer lane_base [0:3], expected_index [0:3];
  logic identity_bad, height_bad;
  logic [3:0] channel_bad, index_bad;
  integer cycle = 0, packet_edge, result_edge, request_count = 0, response_count = 0;
  integer cases = 0, successes = 0, errors = 0, cancels = 0, resets = 0, failures = 0;
  integer stage_checks [0:2], group_hits [0:4], detail_hits [0:7];
  integer empty_cases = 0, sparse_cases = 0, wrapped_rejections = 0;
  integer request_stalls = 0, output_stalls = 0, poisons = 0;
  integer expected_total_requests = 0, packet_start_requests;
  integer initial_count, expected_count, count_retention_checks = 0;
  integer cancel_hits [0:3], reset_hits [0:3];
  logic observing = 0, canceled = 0;

  abi2_shared_postop dut (
    .clk_i(clk), .rst_ni(rst_n), .flush_i(flush),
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
  task automatic check(input logic ok, input string why);
    if (ok !== 1'b1) begin
      failures = failures+1;
      $display("FAIL PACKET case=%0d profile=%0d cycle=%0d state=%0d detail=%0d %s",
               cases,profile,cycle,dut.state_q,detail,why);
      if (failures >= 12) $fatal(1,"packet failure limit");
    end
  endtask
  task automatic setup(input integer p, input integer height, input integer channels, input integer base);
    begin
      profile = p; branches = 2+(cases%2); active = '0;
      active.job_id = 100+cases; active.op_tag = cases%69; active.descriptor_index = cases%69;
      active.descriptor.opcode = p == 0 ? ABI2_OPCODE_PWCONV : p == 1 ? ABI2_OPCODE_DWCONV :
                                 p == 2 ? ABI2_OPCODE_AVGPOOL_H : ABI2_OPCODE_RESADD;
      active.descriptor.engine = ABI2_ENGINE_NFU;
      active.descriptor.fuse_ssn = p == 1;
      active.descriptor.has_shortcut = p == 3 && branches == 3;
      active.descriptor.hout = height; active.descriptor.hin = 1;
      active.descriptor.cout = channels; active.descriptor.cin = 1;
      active.descriptor.width = 1; active.descriptor.param_base = base;
    end
  endtask
  task automatic packet(input integer h, input logic [3:0] mask);
    integer group, index;
    begin
      sample = '0; sample.job_id = active.job_id; sample.op_tag = active.op_tag;
      sample.descriptor_index = active.descriptor_index; sample.h = h;
      sample.lane_valid = mask; sample.last_elem = 1;
      group = active.descriptor.hout != 0 && h < int'(active.descriptor.hout) ?
              (h*5)/int'(active.descriptor.hout) : 0;
      for (integer l = 0; l < 4; l = l+1) begin
        sample.oc[l] = active.descriptor.cout == 0 ? l : l%int'(active.descriptor.cout);
        sample.lane_data[l] = 3*l-4; sample.dst_addr[l] = 20+7*l;
        index = int'(active.descriptor.param_base)+1+
                (profile <= 1 ? int'(sample.oc[l]) : 0)+
                (profile == 1 ? group*int'(active.descriptor.cout) : 0);
        sample.param_index[l] = abi2_param_index_t'(index);
      end
    end
  endtask
  task automatic predict;
    begin
      identity_bad = sample.job_id != active.job_id || sample.op_tag != active.op_tag ||
                     sample.descriptor_index != active.descriptor_index;
      height_bad = int'(sample.h) >= int'(active.descriptor.hout);
      expected_group = !height_bad && active.descriptor.hout != 0 ?
                       (int'(sample.h)*5)/int'(active.descriptor.hout) : 0;
      expected_offset = profile == 1 ? expected_group*int'(active.descriptor.cout) : 0;
      golden = '0; golden.job_id = sample.job_id; golden.op_tag = sample.op_tag;
      golden.descriptor_index = sample.descriptor_index; golden.lane_valid = sample.lane_valid;
      golden.dst_addr = sample.dst_addr; golden.last_elem = sample.last_elem;
      expected_count = initial_count;
      for (integer l = 0; l < 4; l = l+1) begin
        lane_base[l] = int'(active.descriptor.param_base)+1+(profile <= 1 ? int'(sample.oc[l]) : 0);
        expected_index[l] = lane_base[l]+expected_offset;
        channel_bad[l] = sample.lane_valid[l] && int'(sample.oc[l]) >= int'(active.descriptor.cout);
        index_bad[l] = sample.lane_valid[l] && profile != 3 &&
                       int'(sample.param_index[l]) != expected_index[l];
        if (sample.lane_valid[l]) begin
          if ($signed(sample.lane_data[l]) > 127) begin
            golden.lane_data[l] = 127; expected_count = expected_count+1;
          end else if ($signed(sample.lane_data[l]) < -128) begin
            golden.lane_data[l] = -128; expected_count = expected_count+1;
          end else golden.lane_data[l] = act8_t'(sample.lane_data[l]);
        end
        if (index_bad[l] && expected_index[l] > 2047 &&
            int'(sample.param_index[l]) == expected_index[l]%2048) wrapped_rejections = wrapped_rejections+1;
      end
      detail = identity_bad ? 2 : (height_bad || |channel_bad) ? 3 : |index_bad ? 7 : 0;
      if (detail != 0) expected_count = initial_count;
      if (profile == 1 && !height_bad) group_hits[expected_group] = group_hits[expected_group]+1;
      if (sample.lane_valid == 0) empty_cases = empty_cases+1;
      else if (sample.lane_valid != 15) sparse_cases = sparse_cases+1;
    end
  endtask
  function automatic abi2_parameter_record_raw_t record_value(input integer branch);
    begin
      record_value = '0;
      record_value[PARAMETER_TYPE_LSB +: $bits(abi2_parameter_type_e)] =
          profile == 0 ? ABI2_PARAMETER_TYPE_AFFINE_OC : profile == 1 ? ABI2_PARAMETER_TYPE_SSN_CG : ABI2_PARAMETER_TYPE_SCALE;
      record_value[PARAMETER_VERSION_LSB +: PARAMETER_TYPE_LSB-PARAMETER_VERSION_LSB] = PARAMETER_RECORD_VERSION;
      if (profile == 0) begin
        record_value[PARAM_AFFINE_OC_MULTIPLIER_LSB +: PARAM_AFFINE_OC_MULTIPLIER_WIDTH] = 1;
      end else if (profile == 1) begin
        record_value[PARAM_SSN_CG_MULTIPLIER_LSB +: PARAM_SSN_CG_MULTIPLIER_WIDTH] = 1;
      end else begin
        record_value[PARAM_SCALE_MULTIPLIER_LSB +: PARAM_SCALE_MULTIPLIER_WIDTH] = 1;
        record_value[PARAM_SCALE_DIVISOR_LSB +: PARAM_SCALE_DIVISOR_WIDTH] = 1;
        record_value[PARAM_SCALE_BRANCH_ID_LSB +: PARAM_SCALE_BRANCH_ID_WIDTH] = branch;
        record_value[PARAM_SCALE_FLAGS_LSB +: PARAM_SCALE_FLAGS_WIDTH] = PARAM_SCALE_FLAGS_REQUIRED_VALUE;
      end
    end
  endfunction
  task automatic serve(input integer index, input integer branch);
    integer guard;
    begin
      guard = 0;
      while (!preq && guard < 150) begin step(); guard = guard+1; end
      if (guard == 150) $fatal(1,"packet parameter request watchdog");
      repeat (cases%4) begin step(); check(preq && int'(pindex) == index,"stalled request index"); end
      check(int'(pindex) == index,"parameter request order/index");
      pready = 1; @(posedge clk); check(preq,"parameter request acceptance");
      step(); pready = 0; repeat ((cases+branch)%4) step();
      prsp = 1; perr = 0; precord = record_value(branch);
      @(posedge clk); check(prsp_ready,"parameter response acceptance");
      step(); prsp = 0; perr = 1; precord = '1; poisons = poisons+1;
      expected_total_requests = expected_total_requests+1;
    end
  endtask
  task automatic run_case(input integer cancel_target = -1, input logic reset_cancel = 0,
                          input logic continue_cmd = 0);
    integer guard, sampled_state, start_stage_checks [0:2];
    begin
      cases = cases+1; initial_count = continue_cmd ? int'(saturation_count) : 0;
      predict(); canceled = 0;
      for (integer i = 0; i < 3; i = i+1) start_stage_checks[i] = stage_checks[i];
      if (!continue_cmd) begin
        check(cmd_ready,"case begins idle"); cmd = active; cmd_valid = 1;
        @(posedge clk); check(cmd_ready,"command acceptance");
        step(); cmd_valid = 0; cmd = '1; poisons = poisons+1;
      end else check(acc_ready && !cmd_ready,"continuation must retain command ownership");
      if (profile == 3 && !continue_cmd) begin
        for (integer b = 0; b < branches; b = b+1) serve((int'(active.descriptor.param_base)+1+b)%2048,b);
      end
      guard = 0;
      while (!acc_ready && guard < 150) begin step(); guard = guard+1; end
      if (guard == 150) $fatal(1,"packet ready watchdog");
      acc = sample; b1 = '0; b2 = '0;
      for (integer l = 0; l < 4; l = l+1) b0[l] = act8_t'(sample.lane_data[l]);
      observing = 1; result_edge = -1; packet_start_requests = request_count; acc_valid = 1;
      @(posedge clk); check(acc_ready,"packet acceptance"); packet_edge = cycle;
      step(); acc_valid = 0; acc = '1; b0 = '1; b1 = '1; b2 = '1; poisons = poisons+1;
      if (cancel_target >= 0) begin
        guard = 0; sampled_state = int'(dut.state_q);
        while (sampled_state != cancel_target && guard < 150) begin
          step(); guard = guard+1; sampled_state = int'(dut.state_q);
        end
        if (guard == 150 || dut.state_q !== cancel_target) $fatal(1,"packet cancel target missed");
        canceled = 1;
        if (reset_cancel) rst_n = 0; else flush = 1;
        #1; check(!acc_ready && !preq && !lreq && !commit_valid && !error_valid,"cancel immediately gates interfaces");
        repeat (2) step();
        if (reset_cancel) begin rst_n = 1; resets = resets+1; reset_hits[cancel_target-22] = reset_hits[cancel_target-22]+1; end
        else begin flush = 0; cancels = cancels+1; cancel_hits[cancel_target-22] = cancel_hits[cancel_target-22]+1; end
        #1; check(cmd_ready && saturation_count == 0,"check token canceled without drain");
        check(request_count == packet_start_requests,"canceled check issued a request");
        observing = 0; repeat (2) step(); check(!commit_valid && !error_valid,"late output after check cancel");
      end else begin
        if (detail == 0 && profile != 3) begin
          for (integer l = 0; l < 4; l = l+1)
            if (sample.lane_valid[l]) serve(expected_index[l],0);
        end
        guard = 0;
        while (!commit_valid && !error_valid && guard < 150) begin step(); guard = guard+1; end
        if (guard == 150) $fatal(1,"packet output watchdog");
        repeat (2+cases%5) begin
          check(detail == 0 ? commit_valid && !error_valid && commit === golden :
                error_valid && !commit_valid && error_info.detail == detail &&
                error_info.error_class == ABI2_RUNTIME_ERROR_POSTOP && error_info.descriptor_index == active.descriptor_index,
                "result, identity, error priority or stalled payload");
          check(!preq && !lreq && saturation_count == expected_count,"result side effects/count atomicity"); step();
        end
        if (detail != 0) begin
          check(result_edge-packet_edge == 5,"packet error first public sample must be E5");
          check(request_count == packet_start_requests,"rejected packet accessed parameter memory");
          error_ready = 1; errors = errors+1;
        end else begin
          if (profile == 3) check(result_edge-packet_edge == 13,"RESADD includes four check clocks");
          else if (sample.lane_valid == 0) check(result_edge-packet_edge == 10,"empty packet includes four check clocks");
          commit_ready = 1; successes = successes+1;
        end
        detail_hits[detail] = detail_hits[detail]+1;
        @(posedge clk); step(); error_ready = 0; commit_ready = 0; observing = 0;
        check((detail != 0 || sample.last_elem) ? cmd_ready : acc_ready && !cmd_ready,
              "retirement preserves last-element ownership");
        if (continue_cmd && detail != 0) begin
          check(saturation_count == initial_count && initial_count == 1,"packet error retains retired saturation prefix");
          count_retention_checks = count_retention_checks+1;
        end
        for (integer i = 0; i < 3; i = i+1)
          check(stage_checks[i] == start_stage_checks[i]+1,"missing or repeated check stage");
      end
      check(request_count == response_count && request_count == expected_total_requests,"request/response conservation");
    end
  endtask
  always @(posedge clk) begin
    cycle <= cycle+1;
    if (rst_n) begin
      if (preq && pready) request_count = request_count+1;
      if (prsp && prsp_ready) response_count = response_count+1;
      if (preq && !pready) request_stalls = request_stalls+1;
      if ((commit_valid && !commit_ready) || (error_valid && !error_ready)) output_stalls = output_stalls+1;
      check(!lreq,"unexpected LUT request");
      if (observing && !canceled) begin
        if ((commit_valid || error_valid) && result_edge < 0) result_edge = cycle;
        if (int'(dut.state_q) >= 22 && int'(dut.state_q) <= 25)
          check(!acc_ready && !preq && !lreq && !commit_valid && !error_valid && saturation_count == initial_count,
                "check stage must have no external effects");
        if (dut.state_q == 23) begin
          check(dut.packet_group_q == expected_group && dut.packet_identity_bad_q === identity_bad &&
                dut.packet_height_bad_q === height_bad && dut.packet_channel_bad_q === channel_bad,"E1 group/contract flags");
          for (integer l = 0; l < 4; l = l+1) check(dut.packet_lane_base_q[l] == lane_base[l],"E1 full-width lane base");
          stage_checks[0] = stage_checks[0]+1;
        end
        if (dut.state_q == 24) begin
          check(dut.packet_offset_q == expected_offset,"E2 SSN offset"); stage_checks[1] = stage_checks[1]+1;
        end
        if (dut.state_q == 25) begin
          check(dut.packet_index_bad_q === index_bad,"E3 per-lane index errors"); stage_checks[2] = stage_checks[2]+1;
        end
      end
    end
  end
  initial begin : tests
    integer base, channels;
    for (integer i = 0; i < 3; i = i+1) stage_checks[i] = 0;
    for (integer i = 0; i < 4; i = i+1) begin cancel_hits[i] = 0; reset_hits[i] = 0; end
    for (integer i = 0; i < 5; i = i+1) group_hits[i] = 0;
    for (integer i = 0; i < 8; i = i+1) detail_hits[i] = 0;
    repeat (4) step(); rst_n = 1; step();
    // Full encoded height cross-product; base/channel/mask rotate rather
    // than claiming an exhaustive Cartesian scan of every descriptor field.
    for (integer hmax = 0; hmax < 64; hmax = hmax+1) begin
      for (integer h = 0; h < 64; h = h+1) begin
        channels = (h%4 == 0) ? 1 : (h%4 == 1) ? 5 : (h%4 == 2) ? 32 : 63;
        base = h%3 == 0 ? 0 : h%3 == 1 ? 2047-5*channels : 2047;
        setup(1,hmax,channels,base); packet(h,4'(h%16)); run_case();
      end
    end
    // Every lane can independently fail; masking suppresses only lane
    // checks, not packet identity/height. Multi-error cases check priority.
    for (integer p = 0; p < 4; p = p+1) begin
      for (integer l = 0; l < 4; l = l+1) begin
        for (integer mode = 0; mode < 10; mode = mode+1) begin
          setup(p,7,4,16); packet(6,15);
          case (mode)
            0: sample.param_index[l] = sample.param_index[l]+1;
            1: sample.oc[l] = 4;
            2: sample.h = 7;
            3: sample.job_id = sample.job_id+1;
            4: sample.op_tag = sample.op_tag+1;
            5: sample.descriptor_index = sample.descriptor_index+1;
            6: begin sample.job_id = sample.job_id+1; sample.h = 7; sample.param_index[l] = 0; end
            7: begin sample.h = 7; sample.param_index[l] = 0; end
            8: begin sample.lane_valid[l] = 0; sample.oc[l] = 63; sample.param_index[l] = 0; end
            9: begin sample.lane_valid = 0; sample.job_id = sample.job_id+1; end
          endcase
          run_case();
        end
      end
      for (integer mask = 0; mask < 16; mask = mask+1) begin
        setup(p,1,63,p == 3 ? 16 : 2047); packet(0,4'(mask)); run_case();
        setup(p,1,0,16); packet(0,4'(mask)); run_case();
      end
    end
    // Exact new-state cancels and immediate next-command reuse without a
    // reset for flush cases; alternate profile/geometry/base on the replay.
    for (integer state = 22; state <= 25; state = state+1) begin
      for (integer mode = 0; mode < 2; mode = mode+1) begin
        setup(1,63,63,16); packet(62,15); run_case(state,1'(mode));
        setup(0,1,4,64); packet(0,4'b1010); run_case();
      end
    end
    for (integer kind = 0; kind < 3; kind = kind+1) begin
      setup(0,1,4,32); packet(0,1); sample.last_elem = 0; sample.lane_data[0] = 300; run_case();
      packet(0,15); sample.lane_data[1] = 300;
      if (kind == 0) sample.job_id = sample.job_id+1;
      else if (kind == 1) sample.h = 1;
      else sample.param_index[3] = 0;
      run_case(-1,0,1);
    end
    check(count_retention_checks == 3,"all packet errors retain previously applied counts");
    for (integer i = 0; i < 5; i = i+1) check(group_hits[i] > 0,"SSN group coverage");
    for (integer i = 0; i < 4; i = i+1) check(cancel_hits[i] == 1 && reset_hits[i] == 1,"exact new-state cancel coverage");
    check(detail_hits[0] > 0 && detail_hits[2] > 0 && detail_hits[3] > 0 && detail_hits[7] > 0,"all error classes covered");
    check(empty_cases > 0 && sparse_cases > 0 && wrapped_rejections > 0 &&
          request_stalls > 0 && output_stalls > 0 && poisons > 0,"boundary/protocol coverage");
    if (failures) $fatal(1,"abi2_postop_packet_check_tb FAIL failures=%0d",failures);
    $display("abi2_postop_packet_check_tb PASS cases=%0d success=%0d errors=%0d cancels=%0d resets=%0d stages=%0d/%0d/%0d identity=%0d metadata=%0d index=%0d wrapped=%0d empty=%0d sparse=%0d requests=%0d responses=%0d poisons=%0d request_stalls=%0d output_stalls=%0d count_retention=%0d",
             cases,successes,errors,cancels,resets,stage_checks[0],stage_checks[1],stage_checks[2],
             detail_hits[2],detail_hits[3],detail_hits[7],wrapped_rejections,empty_cases,sparse_cases,
             request_count,response_count,poisons,request_stalls,output_stalls,count_retention_checks);
    $finish;
  end
  initial begin #20000000; $fatal(1,"packet check global watchdog"); end
endmodule
