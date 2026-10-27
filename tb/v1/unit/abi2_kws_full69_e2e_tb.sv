`timescale 1ns/1ps
`include "tb/v1/models/abi2_cim_macro_model.sv"

// Production W8A8, descriptor-driven, full-network RTL signoff.
//
// This test loads the exact compiler fixture through the same bus-neutral
// interfaces that software/model-loading logic will use.  No production RTL
// memory is initialized hierarchically.  Every accepted execution write is
// checked against the post-descriptor WHC golden stream, giving a numerical
// checkpoint at each of the 69 descriptor boundaries in addition to the final
// two-beat/12-logit result.
module abi2_kws_full69_e2e_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  localparam int unsigned GOLDEN_ELEMENTS = 418588;
  localparam logic [31:0] PROGRAM_ID = 32'h4b571069;
  localparam logic [31:0] MODEL_ID = 32'h4b575369;
  localparam abi2_job_id_t JOB_ID = 16'h69a8;

  logic clk_i;
  logic rst_ni;
  logic flush_i;
  logic desc_cfg_req_valid_i;
  logic desc_cfg_req_ready_o;
  logic desc_cfg_req_write_i;
  abi2_desc_index_t desc_cfg_index_i;
  logic [1:0] desc_cfg_word_index_i;
  logic [31:0] desc_cfg_wdata_i;
  logic [3:0] desc_cfg_wstrb_i;
  logic desc_cfg_rsp_valid_o;
  logic desc_cfg_rsp_ready_i;
  logic [31:0] desc_cfg_rsp_rdata_o;
  logic desc_cfg_rsp_error_o;
  logic desc_staging_clear_valid_i;
  logic desc_staging_clear_ready_o;
  logic desc_commit_valid_i;
  logic desc_commit_ready_o;
  abi2_desc_index_t desc_commit_count_i;
  logic [31:0] desc_commit_program_id_i;
  logic [31:0] desc_commit_model_id_i;
  logic [7:0] desc_commit_profile_i;
  logic desc_commit_rsp_valid_o;
  logic desc_commit_rsp_ready_i;
  logic desc_commit_rsp_error_o;
  logic [3:0] desc_commit_rsp_detail_o;
  logic model_image_valid_i;
  logic [31:0] model_id_i;
  logic [7:0] model_numeric_profile_i;
  logic [11:0] model_parameter_used_records_i;
  logic [12:0] model_lut_used_bytes_i;
  logic weight_load_valid_i;
  logic weight_load_ready_o;
  logic [1:0] weight_load_bank_i;
  logic [8:0] weight_load_row_i;
  logic [31:0] weight_load_data_i;
  logic [3:0] weight_load_strb_i;
  logic weight_load_commit_o;
  logic parameter_load_valid_i;
  logic parameter_load_ready_o;
  logic [1:0] parameter_load_bank_i;
  logic [8:0] parameter_load_row_i;
  logic [127:0] parameter_load_data_i;
  logic parameter_load_commit_o;
  logic lut_load_valid_i;
  logic lut_load_ready_o;
  logic [11:0] lut_load_addr_i;
  logic [7:0] lut_load_data_i;
  logic lut_load_commit_o;
  logic lut_load_bounds_error_o;
  logic start_valid_i;
  logic start_ready_o;
  abi2_job_id_t start_job_id_i;
  logic soft_abort_i;
  logic busy_o;
  logic [3:0] phase_o;
  logic input_valid_i;
  logic input_ready_o;
  logic [63:0] input_data_i;
  logic [7:0] input_keep_i;
  logic input_last_i;
  logic output_valid_o;
  logic output_ready_i;
  logic [63:0] output_data_o;
  logic [7:0] output_keep_o;
  logic output_last_o;
  logic completion_valid_o;
  logic completion_ready_i;
  logic completion_success_o;
  abi2_job_id_t completion_job_id_o;
  abi2_runtime_error_t completion_error_o;
  logic completion_final_src_role_is_b_o;
  abi2_desc_index_t completion_retired_descriptors_o;
  abi2_desc_index_t completion_cim_descriptors_o;
  abi2_desc_index_t completion_nfu_descriptors_o;
  abi2_desc_index_t completion_barriers_o;
  abi2_desc_index_t completion_swaps_o;
  logic irq_o;
  logic trace_exec_write_valid_o;
  abi2_desc_index_t trace_descriptor_index_o;
  abi2_buffer_e trace_buffer_o;
  logic [SPAD_BANK_COUNT-1:0] trace_lane_valid_o;
  logic [SPAD_BANK_COUNT-1:0][12:0] trace_addr_o;
  logic [SPAD_BANK_COUNT-1:0][7:0] trace_data_o;
  logic macro_cim_en_o;
  logic [kws_macro_profile_pkg::COMPUTE_ROW_W-1:0] macro_cim_row_addr_o;
  logic [kws_macro_profile_pkg::XIN_WIDTH-1:0] macro_xin_o;
  logic macro_wsignd_cfg_o;
  logic [7:0] macro_reuse_count_cfg_o;
  logic macro_compute_ready_i;
  logic [kws_macro_profile_pkg::ACC_OUT_WIDTH-1:0] macro_acc_out_i;
  logic macro_acc_valid_i;
  logic macro_global_rw_en_o;
  logic macro_global_rw_mode_o;
  logic [kws_macro_profile_pkg::GLOBAL_ADDR_W-1:0] macro_global_row_addr_o;
  logic [kws_macro_profile_pkg::GLOBAL_DATA_W-1:0] macro_global_wdata_o;
  logic [kws_macro_profile_pkg::GLOBAL_BWEN_W-1:0] macro_global_bwen_o;
  logic macro_global_ready_i;
  logic macro_global_done_i;
  logic macro_err_valid_i;
  logic [3:0] macro_err_code_i;

  logic [127:0] descriptor_mem [0:DESCRIPTOR_COUNT_MAX-1];
  logic [31:0] weight_bank0 [0:511];
  logic [31:0] weight_bank1 [0:511];
  logic [31:0] weight_bank2 [0:511];
  logic [31:0] weight_bank3 [0:511];
  logic [127:0] param_bank0 [0:511];
  logic [127:0] param_bank1 [0:511];
  logic [127:0] param_bank2 [0:511];
  logic [127:0] param_bank3 [0:511];
  logic [7:0] lut_mem [0:LUT_BACKING_SECTION_BYTES-1];
  logic [7:0] input_mem [0:INPUT_ELEMENTS-1];
  logic [7:0] golden_mem [0:GOLDEN_ELEMENTS-1];
  bit golden_seen [0:GOLDEN_ELEMENTS-1];
  bit dense_macro_seen [0:PRODUCTION_DESCRIPTOR_COUNT-1];
  integer golden_base [0:PRODUCTION_DESCRIPTOR_COUNT];
  integer expected_count [0:PRODUCTION_DESCRIPTOR_COUNT-1];
  integer observed_count [0:PRODUCTION_DESCRIPTOR_COUNT-1];
  integer expected_macro_count [0:PRODUCTION_DESCRIPTOR_COUNT-1];
  integer observed_macro_count [0:PRODUCTION_DESCRIPTOR_COUNT-1];
  integer expected_macro_compute_count;
  integer observed_macro_compute_count;
  integer observed_trace_count;
  integer output_beat_count;
  integer checks;

  abi2_kws_core u_dut (.*);

  abi2_cim_macro_model u_macro_model (
    .clk_i(clk_i), .rst_ni(rst_ni),
    .cim_en_i(macro_cim_en_o),
    .cim_row_addr_i(macro_cim_row_addr_o), .xin_i(macro_xin_o),
    .wsignd_cfg_i(macro_wsignd_cfg_o),
    .reuse_count_cfg_i(macro_reuse_count_cfg_o),
    .compute_ready_o(macro_compute_ready_i),
    .acc_out_o(macro_acc_out_i), .acc_valid_o(macro_acc_valid_i),
    .global_rw_en_i(macro_global_rw_en_o),
    .global_rw_mode_i(macro_global_rw_mode_o),
    .global_row_addr_i(macro_global_row_addr_o),
    .global_wdata_i(macro_global_wdata_o),
    .global_bwen_i(macro_global_bwen_o),
    .global_ready_o(macro_global_ready_i),
    .global_done_o(macro_global_done_i),
    .err_valid_o(macro_err_valid_i), .err_code_o(macro_err_code_i)
  );

  always #5 clk_i = ~clk_i;

  // Exercise the integrated output path with deterministic beat-level
  // backpressure.  Stimulus changes only on the falling edge.
  always @(negedge clk_i) begin
    if (!rst_ni)
      output_ready_i <= 1'b1;
    else if ((phase_o == 4'd7) || (phase_o == 4'd8))
      output_ready_i <= ~output_ready_i;
    else
      output_ready_i <= 1'b1;
  end

  function automatic logic [31:0] weight_row(
    input integer bank,
    input integer row
  );
    case (bank)
      0: weight_row = weight_bank0[row];
      1: weight_row = weight_bank1[row];
      2: weight_row = weight_bank2[row];
      default: weight_row = weight_bank3[row];
    endcase
  endfunction

  function automatic logic [127:0] parameter_row(
    input integer bank,
    input integer row
  );
    case (bank)
      0: parameter_row = param_bank0[row];
      1: parameter_row = param_bank1[row];
      2: parameter_row = param_bank2[row];
      default: parameter_row = param_bank3[row];
    endcase
  endfunction

  function automatic integer descriptor_field(
    input integer descriptor_index,
    input integer word_index,
    input integer shift,
    input integer width
  );
    logic [31:0] word_value;
    logic [31:0] field_mask;
    begin
      word_value = descriptor_mem[descriptor_index][word_index*32 +: 32];
      field_mask = (32'h1 << width) - 1'b1;
      descriptor_field = (word_value >> shift) & field_mask;
    end
  endfunction

  function automatic integer descriptor_output_positions(
    input integer descriptor_index
  );
    integer opcode;
    integer width;
    integer hout;
    begin
      opcode = descriptor_field(descriptor_index, DESC_OPCODE_WORD,
                                DESC_OPCODE_SHIFT, 5);
      width = descriptor_field(descriptor_index, DESC_WIDTH_WORD,
                               DESC_WIDTH_SHIFT, 7);
      hout = descriptor_field(descriptor_index, DESC_HOUT_WORD,
                              DESC_HOUT_SHIFT, 6);
      if ((opcode == ABI2_OPCODE_GAP_W) || (opcode == ABI2_OPCODE_FC))
        descriptor_output_positions = 1;
      else if (opcode == ABI2_OPCODE_AVGPOOL_H)
        descriptor_output_positions = width;
      else
        descriptor_output_positions = width*hout;
    end
  endfunction

  task automatic check(input logic condition, input string message);
    begin
      // Four-state signoff: X/Z is never an acceptable truth value.
      if (condition !== 1'b1)
        $fatal(1, "CHECK FAILED: %s", message);
      checks = checks + 1;
    end
  endtask

  task automatic load_weight(input integer bank, input integer row);
    begin
      @(negedge clk_i);
      weight_load_bank_i = bank[1:0];
      weight_load_row_i = row[8:0];
      weight_load_data_i = weight_row(bank, row);
      weight_load_strb_i = 4'hf;
      weight_load_valid_i = 1'b1;
      do @(posedge clk_i); while (!weight_load_ready_o);
      @(negedge clk_i);
      weight_load_valid_i = 1'b0;
      if (!weight_load_commit_o)
        $fatal(1, "weight loader did not commit bank=%0d row=%0d", bank, row);
    end
  endtask

  task automatic load_parameter(input integer bank, input integer row);
    begin
      @(negedge clk_i);
      parameter_load_bank_i = bank[1:0];
      parameter_load_row_i = row[8:0];
      parameter_load_data_i = parameter_row(bank, row);
      parameter_load_valid_i = 1'b1;
      do @(posedge clk_i); while (!parameter_load_ready_o);
      @(negedge clk_i);
      parameter_load_valid_i = 1'b0;
      if (!parameter_load_commit_o)
        $fatal(1, "parameter loader did not commit bank=%0d row=%0d", bank, row);
    end
  endtask

  task automatic load_lut(input integer address);
    begin
      @(negedge clk_i);
      lut_load_addr_i = address[11:0];
      lut_load_data_i = lut_mem[address];
      lut_load_valid_i = 1'b1;
      do @(posedge clk_i); while (!lut_load_ready_o);
      @(negedge clk_i);
      lut_load_valid_i = 1'b0;
      if (!lut_load_commit_o || lut_load_bounds_error_o)
        $fatal(1, "LUT loader failed address=%0d", address);
    end
  endtask

  task automatic write_descriptor_word(
    input integer descriptor_index,
    input integer word_index
  );
    begin
      @(negedge clk_i);
      desc_cfg_index_i = descriptor_index[ABI2_DESC_INDEX_WIDTH-1:0];
      desc_cfg_word_index_i = word_index[1:0];
      desc_cfg_wdata_i =
          descriptor_mem[descriptor_index][word_index*32 +: 32];
      desc_cfg_wstrb_i = 4'hf;
      desc_cfg_req_write_i = 1'b1;
      desc_cfg_req_valid_i = 1'b1;
      do @(posedge clk_i); while (!desc_cfg_req_ready_o);
      @(negedge clk_i);
      desc_cfg_req_valid_i = 1'b0;
      wait (desc_cfg_rsp_valid_o);
      if (desc_cfg_rsp_error_o)
        $fatal(1, "descriptor write failed d=%0d w=%0d",
               descriptor_index, word_index);
      @(posedge clk_i);
    end
  endtask

  task automatic drive_input_beat(input integer beat);
    integer byte_index;
    begin
      @(negedge clk_i);
      input_data_i = '0;
      for (byte_index = 0; byte_index < 8; byte_index = byte_index + 1)
        input_data_i[byte_index*8 +: 8] = input_mem[beat*8 + byte_index];
      input_keep_i = 8'hff;
      input_last_i = (beat == (INPUT_ELEMENTS/8)-1);
      input_valid_i = 1'b1;
      do @(posedge clk_i); while (!input_ready_o);
      @(negedge clk_i);
      input_valid_i = 1'b0;
    end
  endtask

  // Compare each accepted logical SPAD write with its descriptor-boundary
  // golden tensor.  Address decoding makes the check independent of engine
  // emission order (C4 group-major or position-major).
  always @(posedge clk_i) begin : p_trace_scoreboard
    integer d;
    integer lane;
    integer cout;
    integer hout;
    integer width;
    integer dst_base;
    integer dst_sel;
    integer groups;
    integer output_positions;
    integer relative_address;
    integer position;
    integer group_index;
    integer channel;
    integer golden_index;
    if (rst_ni && trace_exec_write_valid_o) begin
      d = int'(trace_descriptor_index_o);
      if ((d < 0) || (d >= PRODUCTION_DESCRIPTOR_COUNT))
        $fatal(1, "trace descriptor out of range: %0d", d);
      cout = descriptor_field(d, DESC_COUT_WORD, DESC_COUT_SHIFT, 6);
      hout = descriptor_field(d, DESC_HOUT_WORD, DESC_HOUT_SHIFT, 6);
      width = descriptor_field(d, DESC_WIDTH_WORD, DESC_WIDTH_SHIFT, 7);
      output_positions = descriptor_output_positions(d);
      dst_base = descriptor_field(d, DESC_DST_BASE_WORD,
                                  DESC_DST_BASE_SHIFT, 13);
      dst_sel = descriptor_field(d, DESC_DST_SEL_WORD, DESC_DST_SEL_SHIFT, 2);
      groups = (cout + SPAD_BANK_COUNT - 1) / SPAD_BANK_COUNT;
      if (trace_buffer_o !== abi2_buffer_e'(dst_sel[1:0]))
        $fatal(1, "descriptor %0d destination selector mismatch", d);
      for (lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
        if (trace_lane_valid_o[lane]) begin
          relative_address = int'(trace_addr_o[lane]) - dst_base;
          if ((relative_address < 0) ||
              (relative_address >= output_positions*groups))
            $fatal(1, "descriptor %0d lane %0d bad dst address %0d",
                   d, lane, trace_addr_o[lane]);
          position = relative_address / groups;
          group_index = relative_address - position*groups;
          channel = group_index*SPAD_BANK_COUNT + lane;
          if (channel >= cout)
            $fatal(1, "descriptor %0d asserted Cout tail lane %0d", d, lane);
          golden_index = golden_base[d] + position*cout + channel;
          if ((golden_index < golden_base[d]) ||
              (golden_index >= golden_base[d+1]))
            $fatal(1, "descriptor %0d golden index escaped boundary", d);
          if (golden_seen[golden_index])
            $fatal(1, "descriptor %0d duplicated golden element %0d",
                   d, golden_index);
          if (trace_data_o[lane] !== golden_mem[golden_index])
            $fatal(1,
                "descriptor %0d numeric mismatch pos=%0d c=%0d got=%02x exp=%02x",
                d, position, channel, trace_data_o[lane],
                golden_mem[golden_index]);
          golden_seen[golden_index] = 1'b1;
          observed_count[d] = observed_count[d] + 1;
          observed_trace_count = observed_trace_count + 1;
        end
      end
    end
  end

  always @(posedge clk_i) begin : p_macro_scoreboard
    integer d;
    integer opcode;
    integer engine;
    if (rst_ni && macro_cim_en_o && macro_compute_ready_i) begin
      d = int'(trace_descriptor_index_o);
      opcode = descriptor_field(d, DESC_OPCODE_WORD, DESC_OPCODE_SHIFT, 5);
      engine = descriptor_field(d, DESC_ENGINE_WORD, DESC_ENGINE_SHIFT, 2);
      if ((engine != ABI2_ENGINE_CIM) ||
          !((opcode == ABI2_OPCODE_CONV2D) ||
            (opcode == ABI2_OPCODE_PWCONV) ||
            (opcode == ABI2_OPCODE_FC)))
        $fatal(1, "Macro-CIM used by non-dense descriptor %0d", d);
      dense_macro_seen[d] = 1'b1;
      observed_macro_count[d] = observed_macro_count[d] + 1;
      observed_macro_compute_count = observed_macro_compute_count + 1;
    end
  end

  // Architectural IRQ is level-identical to the held completion.  Checking
  // this continuously catches both an early pulse and a dropped IRQ under
  // completion backpressure.
  always @(posedge clk_i) begin
    if (rst_ni && (irq_o !== completion_valid_o))
      $fatal(1, "IRQ/completion mismatch irq=%b completion=%b",
             irq_o, completion_valid_o);
  end

  always @(posedge clk_i) begin : p_output_scoreboard
    integer byte_index;
    integer golden_index;
    if (rst_ni && output_valid_o && output_ready_i) begin
      if (output_keep_o !== 8'hff)
        $fatal(1, "output beat %0d KEEP mismatch", output_beat_count);
      if (output_last_o !== (output_beat_count == 1))
        $fatal(1, "output beat %0d LAST mismatch", output_beat_count);
      if (output_beat_count > 1)
        $fatal(1, "more than two output beats");
      for (byte_index = 0; byte_index < 8; byte_index = byte_index + 1) begin
        if ((output_beat_count*8 + byte_index) < OUTPUT_ELEMENTS) begin
          golden_index = golden_base[68] + output_beat_count*8 + byte_index;
          if (output_data_o[byte_index*8 +: 8] !== golden_mem[golden_index])
            $fatal(1, "final logit %0d mismatch got=%02x exp=%02x",
                   output_beat_count*8 + byte_index,
                   output_data_o[byte_index*8 +: 8], golden_mem[golden_index]);
        end else if (output_data_o[byte_index*8 +: 8] !== 8'h00) begin
          $fatal(1, "output ABI pad byte is not zero");
        end
      end
      output_beat_count = output_beat_count + 1;
    end
  end

  initial begin : p_watchdog
    repeat (30000000) @(posedge clk_i);
    $fatal(1, "full69 RTL E2E watchdog expired phase=%0d trace=%0d",
           phase_o, observed_trace_count);
  end

  initial begin : p_test
    integer i;
    integer d;
    integer bank;
    integer row;
    integer word_index;
    integer width;
    integer hout;
    integer cout;
    integer engine;
    integer opcode;
    integer timeout;
    logic completion_success_hold;
    abi2_runtime_error_t completion_error_hold;
    abi2_job_id_t completion_job_hold;
    logic completion_role_hold;
    abi2_desc_index_t completion_retired_hold;
    abi2_desc_index_t completion_cim_hold;
    abi2_desc_index_t completion_nfu_hold;
    abi2_desc_index_t completion_barrier_hold;
    abi2_desc_index_t completion_swap_hold;

    clk_i = 1'b0;
    rst_ni = 1'b0;
    flush_i = 1'b0;
    desc_cfg_req_valid_i = 1'b0;
    desc_cfg_req_write_i = 1'b0;
    desc_cfg_index_i = '0;
    desc_cfg_word_index_i = '0;
    desc_cfg_wdata_i = '0;
    desc_cfg_wstrb_i = '0;
    desc_cfg_rsp_ready_i = 1'b1;
    desc_staging_clear_valid_i = 1'b0;
    desc_commit_valid_i = 1'b0;
    desc_commit_count_i = PRODUCTION_DESCRIPTOR_COUNT;
    desc_commit_program_id_i = PROGRAM_ID;
    desc_commit_model_id_i = MODEL_ID;
    desc_commit_profile_i = NUMERIC_PROFILE_W8A8_SYM_RNE;
    desc_commit_rsp_ready_i = 1'b0;
    model_image_valid_i = 1'b1;
    model_id_i = MODEL_ID;
    model_numeric_profile_i = NUMERIC_PROFILE_W8A8_SYM_RNE;
    model_parameter_used_records_i = 12'd1700;
    model_lut_used_bytes_i = 13'd3072;
    weight_load_valid_i = 1'b0;
    weight_load_bank_i = '0;
    weight_load_row_i = '0;
    weight_load_data_i = '0;
    weight_load_strb_i = '0;
    parameter_load_valid_i = 1'b0;
    parameter_load_bank_i = '0;
    parameter_load_row_i = '0;
    parameter_load_data_i = '0;
    lut_load_valid_i = 1'b0;
    lut_load_addr_i = '0;
    lut_load_data_i = '0;
    start_valid_i = 1'b0;
    start_job_id_i = JOB_ID;
    soft_abort_i = 1'b0;
    input_valid_i = 1'b0;
    input_data_i = '0;
    input_keep_i = '0;
    input_last_i = 1'b0;
    output_ready_i = 1'b1;
    completion_ready_i = 1'b0;
    expected_macro_compute_count = 0;
    observed_macro_compute_count = 0;
    observed_trace_count = 0;
    output_beat_count = 0;
    checks = 0;

    for (i = 0; i < DESCRIPTOR_COUNT_MAX; i = i + 1)
      descriptor_mem[i] = '0;
    for (i = 0; i < GOLDEN_ELEMENTS; i = i + 1)
      golden_seen[i] = 1'b0;
    for (d = 0; d < PRODUCTION_DESCRIPTOR_COUNT; d = d + 1) begin
      dense_macro_seen[d] = 1'b0;
      expected_count[d] = 0;
      observed_count[d] = 0;
      expected_macro_count[d] = 0;
      observed_macro_count[d] = 0;
    end

    $readmemh("../../w8a8_rtl_fixture_s0/descriptors.mem", descriptor_mem);
    $readmemh("../../w8a8_rtl_fixture_s0/weight_bank0.mem", weight_bank0);
    $readmemh("../../w8a8_rtl_fixture_s0/weight_bank1.mem", weight_bank1);
    $readmemh("../../w8a8_rtl_fixture_s0/weight_bank2.mem", weight_bank2);
    $readmemh("../../w8a8_rtl_fixture_s0/weight_bank3.mem", weight_bank3);
    $readmemh("../../w8a8_rtl_fixture_s0/param_bank0.mem", param_bank0);
    $readmemh("../../w8a8_rtl_fixture_s0/param_bank1.mem", param_bank1);
    $readmemh("../../w8a8_rtl_fixture_s0/param_bank2.mem", param_bank2);
    $readmemh("../../w8a8_rtl_fixture_s0/param_bank3.mem", param_bank3);
    $readmemh("../../w8a8_rtl_fixture_s0/lut.mem", lut_mem);
    $readmemh("../../w8a8_rtl_fixture_s0/input_whc.mem", input_mem);
    $readmemh("../../w8a8_rtl_fixture_s0/golden_post_descriptor_whc.mem",
              golden_mem);

    // A missing/short/corrupted text image must fail before any DUT activity;
    // do not permit unknown fixture bits to compare equal to unknown RTL bits.
    for (d = 0; d < PRODUCTION_DESCRIPTOR_COUNT; d = d + 1)
      if ($isunknown(descriptor_mem[d]))
        $fatal(1, "descriptor fixture contains X/Z at %0d", d);
    for (bank = 0; bank < SPAD_BANK_COUNT; bank = bank + 1) begin
      for (row = 0; row < 512; row = row + 1) begin
        if ($isunknown(weight_row(bank, row)))
          $fatal(1, "weight fixture contains X/Z bank=%0d row=%0d",
                 bank, row);
        if ($isunknown(parameter_row(bank, row)))
          $fatal(1, "parameter fixture contains X/Z bank=%0d row=%0d",
                 bank, row);
      end
    end
    for (i = 0; i < LUT_BACKING_SECTION_BYTES; i = i + 1)
      if ($isunknown(lut_mem[i]))
        $fatal(1, "LUT fixture contains X/Z at %0d", i);
    for (i = 0; i < INPUT_ELEMENTS; i = i + 1)
      if ($isunknown(input_mem[i]))
        $fatal(1, "input fixture contains X/Z at %0d", i);
    for (i = 0; i < GOLDEN_ELEMENTS; i = i + 1)
      if ($isunknown(golden_mem[i]))
        $fatal(1, "golden fixture contains X/Z at %0d", i);

    golden_base[0] = 0;
    for (d = 0; d < PRODUCTION_DESCRIPTOR_COUNT; d = d + 1) begin
      width = descriptor_field(d, DESC_WIDTH_WORD, DESC_WIDTH_SHIFT, 7);
      hout = descriptor_field(d, DESC_HOUT_WORD, DESC_HOUT_SHIFT, 6);
      cout = descriptor_field(d, DESC_COUT_WORD, DESC_COUT_SHIFT, 6);
      engine = descriptor_field(d, DESC_ENGINE_WORD, DESC_ENGINE_SHIFT, 2);
      opcode = descriptor_field(d, DESC_OPCODE_WORD, DESC_OPCODE_SHIFT, 5);
      expected_count[d] = descriptor_output_positions(d)*cout;
      golden_base[d+1] = golden_base[d] + expected_count[d];
      if (engine == ABI2_ENGINE_CIM) begin
        if (!((opcode == ABI2_OPCODE_CONV2D) ||
              (opcode == ABI2_OPCODE_PWCONV) ||
              (opcode == ABI2_OPCODE_FC)))
          $fatal(1, "fixture routes non-dense descriptor %0d to CIM", d);
        expected_macro_compute_count = expected_macro_compute_count +
            width*hout*((cout + 7)/8);
        expected_macro_count[d] = width*hout*((cout + 7)/8);
      end else if ((opcode == ABI2_OPCODE_CONV2D) ||
                   (opcode == ABI2_OPCODE_PWCONV) ||
                   (opcode == ABI2_OPCODE_FC)) begin
        $fatal(1, "fixture routes dense descriptor %0d away from CIM", d);
      end
    end
    check(golden_base[PRODUCTION_DESCRIPTOR_COUNT] == GOLDEN_ELEMENTS,
          "descriptor geometry totals 418588 golden elements");

    repeat (8) @(posedge clk_i);
    @(negedge clk_i);
    rst_ni = 1'b1;
    repeat (3) @(posedge clk_i);

    // Populate only through the synthesizable physical loader boundary.
    for (bank = 0; bank < SPAD_BANK_COUNT; bank = bank + 1)
      for (row = 0; row < 512; row = row + 1)
        load_weight(bank, row);
    for (bank = 0; bank < SPAD_BANK_COUNT; bank = bank + 1)
      for (row = 0; row < 512; row = row + 1)
        load_parameter(bank, row);
    for (i = 0; i < LUT_BACKING_SECTION_BYTES; i = i + 1)
      load_lut(i);

    for (d = 0; d < PRODUCTION_DESCRIPTOR_COUNT; d = d + 1)
      for (word_index = 0; word_index < 4; word_index = word_index + 1)
        write_descriptor_word(d, word_index);

    @(negedge clk_i);
    desc_commit_valid_i = 1'b1;
    do @(posedge clk_i); while (!desc_commit_ready_o);
    @(negedge clk_i);
    desc_commit_valid_i = 1'b0;
    wait (desc_commit_rsp_valid_o);
    check(!desc_commit_rsp_error_o && (desc_commit_rsp_detail_o == 0),
          "69-descriptor staging bank committed atomically");
    @(negedge clk_i);
    desc_commit_rsp_ready_i = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    desc_commit_rsp_ready_i = 1'b0;

    @(negedge clk_i);
    start_valid_i = 1'b1;
    do @(posedge clk_i); while (!start_ready_o);
    @(negedge clk_i);
    start_valid_i = 1'b0;

    // The task naturally waits through full-program preflight until the input
    // loader asserts ready; 505 beats encode exactly 4,040 A8 values.
    for (i = 0; i < INPUT_ELEMENTS/8; i = i + 1)
      drive_input_beat(i);

    timeout = 0;
    while (!completion_valid_o) begin
      @(posedge clk_i);
      timeout = timeout + 1;
      if (timeout > 25000000)
        $fatal(1, "timeout waiting for full69 completion phase=%0d trace=%0d",
               phase_o, observed_trace_count);
    end

    check(completion_success_o, "full69 architectural completion succeeded");
    check(completion_job_id_o == JOB_ID, "completion job identity preserved");
    check(completion_error_o.error_class == ABI2_RUNTIME_ERROR_NONE &&
          completion_error_o.detail == 0,
          "completion carries no runtime error");
    check(completion_retired_descriptors_o == 69 &&
          completion_cim_descriptors_o == 19 &&
          completion_nfu_descriptors_o == 50,
          "completion reports exact 69/19/50 descriptor split");
    check(completion_barriers_o == 44 && completion_swaps_o == 20,
          "completion reports exact 44 barriers and 20 swaps");
    check(completion_final_src_role_is_b_o == 1'b0,
          "20 swaps return the final logical ACT_SRC role to physical A");
    check(output_beat_count == 2, "exactly two output DMA beats emitted");
    check(observed_trace_count == GOLDEN_ELEMENTS,
          "all 418588 descriptor-boundary elements observed");
    check(observed_macro_compute_count == expected_macro_compute_count,
          "Macro-CIM executed every and only required dense output tile");

    for (d = 0; d < PRODUCTION_DESCRIPTOR_COUNT; d = d + 1) begin
      if (observed_count[d] != expected_count[d])
        $fatal(1, "descriptor %0d count mismatch got=%0d expected=%0d",
               d, observed_count[d], expected_count[d]);
      engine = descriptor_field(d, DESC_ENGINE_WORD, DESC_ENGINE_SHIFT, 2);
      if ((engine == ABI2_ENGINE_CIM) && !dense_macro_seen[d])
        $fatal(1, "dense descriptor %0d never exercised Macro-CIM", d);
      if (observed_macro_count[d] != expected_macro_count[d])
        $fatal(1,
            "descriptor %0d Macro compute count mismatch got=%0d expected=%0d",
            d, observed_macro_count[d], expected_macro_count[d]);
    end
    checks = checks + 1;
    for (i = 0; i < GOLDEN_ELEMENTS; i = i + 1)
      if (!golden_seen[i])
        $fatal(1, "golden element %0d was not produced", i);
    checks = checks + 1;

    completion_success_hold = completion_success_o;
    completion_error_hold = completion_error_o;
    completion_job_hold = completion_job_id_o;
    completion_role_hold = completion_final_src_role_is_b_o;
    completion_retired_hold = completion_retired_descriptors_o;
    completion_cim_hold = completion_cim_descriptors_o;
    completion_nfu_hold = completion_nfu_descriptors_o;
    completion_barrier_hold = completion_barriers_o;
    completion_swap_hold = completion_swaps_o;
    repeat (5) begin
      @(posedge clk_i);
      check(completion_valid_o && irq_o &&
            (completion_success_o == completion_success_hold) &&
            (completion_error_o == completion_error_hold) &&
            (completion_job_id_o == completion_job_hold) &&
            (completion_final_src_role_is_b_o == completion_role_hold) &&
            (completion_retired_descriptors_o == completion_retired_hold) &&
            (completion_cim_descriptors_o == completion_cim_hold) &&
            (completion_nfu_descriptors_o == completion_nfu_hold) &&
            (completion_barriers_o == completion_barrier_hold) &&
            (completion_swaps_o == completion_swap_hold),
            "completion and IRQ remain stable under backpressure");
    end
    @(negedge clk_i);
    completion_ready_i = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    completion_ready_i = 1'b0;
    repeat (2) @(posedge clk_i);
    check(!completion_valid_o && !irq_o && !busy_o,
          "completion acknowledgement returns core to idle");

    $display("abi2_kws_full69_e2e_tb PASS (%0d checks, %0d A8 values, %0d Macro computes)",
             checks, observed_trace_count, observed_macro_compute_count);
    $finish;
  end
endmodule
