`timescale 1ns/1ps

module abi2_runtime_pkg_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  int unsigned checks;
  abi2_op_command_t command;
  abi2_acc32_packet_t acc_packet;
  abi2_a8_commit_packet_t commit_packet;
  abi2_engine_completion_t completion;
  abi2_runtime_error_t runtime_error;

  task automatic check(input logic condition, input string name);
    begin
      checks = checks + 1;
      if (!condition)
        $fatal(1, "abi2_runtime_pkg_tb check %0d failed: %s", checks, name);
    end
  endtask

  task automatic check_policy(
    input abi2_opcode_e opcode,
    input logic expected_dense,
    input abi2_engine_e expected_engine,
    input string name
  );
    begin
      check(abi2_dense_opcode(opcode) == expected_dense,
            {name, " dense classification"});
      check(abi2_engine_policy(opcode) == expected_engine,
            {name, " engine policy"});
    end
  endtask

  initial begin
    checks = 0;
    command = '0;
    acc_packet = '0;
    commit_packet = '0;
    completion = '0;
    runtime_error = '0;

    check(ABI2_DESC_INDEX_WIDTH == $clog2(DESCRIPTOR_COUNT_MAX),
          "descriptor index width derives from ABI limit");
    check(ABI2_PARAM_INDEX_WIDTH == $clog2(PARAMETER_RECORD_COUNT),
          "parameter index width derives from ABI limit");
    check(ABI2_SPAD_ADDR_WIDTH == $clog2(ACTIVATION_ENTRIES_PER_BANK),
          "SPAD address width derives from ABI limit");
    check($bits(acc_packet.lane_valid) == SPAD_BANK_COUNT,
          "ACC32 packet has generated lane count");
    check($bits(acc_packet.lane_data[0]) == ACCUMULATOR_BITS,
          "ACC32 packet uses generated accumulator width");
    check($bits(commit_packet.lane_data[0]) == $bits(act8_t),
          "commit packet uses generated A8 type");

    check_policy(ABI2_OPCODE_NOP,       1'b0, ABI2_ENGINE_CTRL, "NOP");
    check_policy(ABI2_OPCODE_CONV2D,    1'b1, ABI2_ENGINE_CIM,  "CONV2D");
    check_policy(ABI2_OPCODE_PWCONV,    1'b1, ABI2_ENGINE_CIM,  "PWCONV");
    check_policy(ABI2_OPCODE_DWCONV,    1'b0, ABI2_ENGINE_NFU,  "DWCONV");
    check_policy(ABI2_OPCODE_AVGPOOL_H, 1'b0, ABI2_ENGINE_NFU,  "AVGPOOL_H");
    check_policy(ABI2_OPCODE_GAP_W,     1'b0, ABI2_ENGINE_NFU,  "GAP_W");
    check_policy(ABI2_OPCODE_RESADD,    1'b0, ABI2_ENGINE_NFU,  "RESADD");
    check_policy(ABI2_OPCODE_FC,        1'b1, ABI2_ENGINE_CIM,  "FC");
    check_policy(ABI2_OPCODE_COPY,      1'b0, ABI2_ENGINE_NFU,  "COPY");
    check(abi2_engine_policy(abi2_opcode_e'(5'h1f)) == ABI2_ENGINE_ILLEGAL,
          "unknown opcode is illegal");

    check(!abi2_f1_selector(ABI2_BUFFER_ACT_SRC), "ACT_SRC is not F1");
    check(!abi2_f1_selector(ABI2_BUFFER_ACT_DST), "ACT_DST is not F1");
    check(abi2_f1_selector(ABI2_BUFFER_F1_P0), "F1_P0 selector");
    check(abi2_f1_selector(ABI2_BUFFER_F1_P1), "F1_P1 selector");

    check(abi2_channel_groups(abi2_channel_t'(1)) == 1,
          "one channel is one C4 group");
    check(abi2_channel_groups(abi2_channel_t'(4)) == 1,
          "four channels are one C4 group");
    check(abi2_channel_groups(abi2_channel_t'(5)) == 2,
          "five channels are two C4 groups");
    check(abi2_channel_groups(abi2_channel_t'(DESC_COUT_MAX)) ==
          ABI2_MAX_CHANNEL_GROUPS,
          "maximum channel group count");

    // Address contract: base + (w*H+h)*ceil(C/4) + floor(c/4).
    check(abi2_whc_c4_entry(abi2_spad_addr_t'(0),
                            abi2_width_t'(0), abi2_height_t'(0),
                            abi2_height_t'(3), abi2_channel_t'(5),
                            abi2_channel_t'(0)) == 0,
          "WHC/C4 origin");
    check(abi2_whc_c4_entry(abi2_spad_addr_t'(10),
                            abi2_width_t'(2), abi2_height_t'(1),
                            abi2_height_t'(3), abi2_channel_t'(5),
                            abi2_channel_t'(4)) == 25,
          "WHC/C4 nonzero KAT");
    check(abi2_whc_c4_entry(abi2_spad_addr_t'(100),
                            abi2_width_t'(100), abi2_height_t'(39),
                            abi2_height_t'(40), abi2_channel_t'(32),
                            abi2_channel_t'(31)) == 32419,
          "WHC/C4 maximum-shape arithmetic is not truncated to SPAD width");

    // Normative SSN KATs plus first/last-height boundaries.
    check(abi2_ssn_group(abi2_height_t'(0), abi2_height_t'(3)) == 0,
          "SSN h0/hout3");
    check(abi2_ssn_group(abi2_height_t'(2), abi2_height_t'(3)) == 3,
          "SSN h2/hout3");
    check(abi2_ssn_group(abi2_height_t'(4), abi2_height_t'(5)) == 4,
          "SSN h4/hout5");
    check(abi2_ssn_group(abi2_height_t'(0), abi2_height_t'(40)) == 0,
          "SSN first row boundary");
    check(abi2_ssn_group(abi2_height_t'(39), abi2_height_t'(40)) == 4,
          "SSN last row boundary");
    check(abi2_ssn_group(abi2_height_t'(0), abi2_height_t'(0)) == 0,
          "SSN invalid zero height is total");

    // Compile/pack smoke for the common tagged payloads.
    command.job_id = abi2_job_id_t'(16'h6a02);
    command.op_tag = abi2_desc_index_t'(68);
    command.descriptor_index = abi2_desc_index_t'(68);
    command.src_role_is_b = 1'b1;
    command.descriptor.opcode = ABI2_OPCODE_FC;
    command.descriptor.engine = ABI2_ENGINE_CIM;
    command.descriptor.expected_output_count = abi2_output_count_t'(OUTPUT_ELEMENTS);
    check((command.job_id == 16'h6a02) &&
          (command.op_tag == 68) &&
          command.src_role_is_b &&
          (command.descriptor.engine == ABI2_ENGINE_CIM),
          "tagged command field roundtrip");

    acc_packet.lane_valid = '1;
    acc_packet.lane_data[3] = acc32_t'(-32'sd17);
    acc_packet.h = abi2_height_t'(4);
    acc_packet.oc[3] = abi2_channel_t'(7);
    acc_packet.last_elem = 1'b1;
    check((acc_packet.lane_valid == {SPAD_BANK_COUNT{1'b1}}) &&
          (acc_packet.lane_data[3] == -32'sd17) &&
          (acc_packet.h == 4) && (acc_packet.oc[3] == 7) &&
          acc_packet.last_elem,
          "ACC32 packet field roundtrip");

    runtime_error.error_class = ABI2_RUNTIME_ERROR_BAD_PARAMETER;
    runtime_error.detail = 8'h35;
    runtime_error.descriptor_index = abi2_desc_index_t'(17);
    completion.error_class = runtime_error.error_class;
    completion.error_detail = runtime_error.detail;
    completion.descriptor_index = runtime_error.descriptor_index;
    check((completion.error_class == ABI2_RUNTIME_ERROR_BAD_PARAMETER) &&
          (completion.error_detail == 8'h35) &&
          (completion.descriptor_index == 17),
          "unified runtime error/completion fields");

    $display("abi2_runtime_pkg_tb PASS checks=%0d", checks);
    $finish;
  end
endmodule
