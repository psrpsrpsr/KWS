`timescale 1ns/1ps
`include "tb/v1/models/abi2_cim_macro_model.sv"

// Compile-once/run-many production W8A8 logits regression.
//
// FIXTURE_ROOT contains the shared program/model *.mem files plus three raw
// byte streams:
//   inputs.bin         SAMPLE_COUNT consecutive 4,040-byte WHC tensors
//   golden_logits.bin  SAMPLE_COUNT consecutive 12-byte signed-A8 tensors
//   labels.bin         SAMPLE_COUNT one-byte class labels
//
// Program/model state is loaded and committed once.  Every sample after the
// first is deliberately launched without reset or flush so stale per-job RTL
// state cannot be hidden by the testbench.
module kws_dual_finite_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  localparam int unsigned LOGIT_ELEMENTS = 12;
  localparam logic [31:0] PROGRAM_ID = 32'h4b571069;
  localparam logic [31:0] MODEL_ID = 32'h4b575369;
  localparam abi2_job_id_t JOB_ID_BASE = 16'h8000;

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
  logic [7:0] golden_logits [0:LOGIT_ELEMENTS-1];
  logic [7:0] observed_logits [0:LOGIT_ELEMENTS-1];
  logic [7:0] label_mem [0:0];

  integer expected_macro_compute_count;
  integer observed_macro_compute_count;
  integer output_beat_count;
  integer active_fixture_index;
  integer checks;
  longint unsigned cycle_count;

  abi2_kws_dual_core u_dut (.*, .stream_start_valid_i(0), .stream_start_ready_o(), .stream_session_id_i(0), .stream_model_ready_i(0), .stream_model_image_sha256_i(0), .stream_stop_i(0), .stream_abort_i(0), .stream_busy_o(), .stream_phase_o(), .stream_done_valid_o(), .stream_done_ready_i(0), .stream_status_o(), .stream_session_id_o(), .stream_frames_committed_o(), .stream_decisions_o(), .stream_max_frame_cycles_o(), .stream_input_valid_i(0), .stream_input_ready_o(), .stream_input_data_i(0), .stream_input_last_i(0), .stream_input_frame_i(0), .stream_output_valid_o(), .stream_output_ready_i(0), .stream_output_data_o(), .stream_output_last_o(), .stream_output_window_end_o(), .stream_output_startup_context_o(), .stream_trace_write_o(), .stream_trace_frame_o(), .stream_trace_node_o(), .stream_trace_lanes_o(), .stream_trace_addr_o(), .stream_trace_data_o(), .stream_trace_frame_commit_o(), .stream_saturation_count_o(), .stream_macro_program_count_o(), .stream_macro_compute_count_o());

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

  always @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni)
      cycle_count <= 0;
    else
      cycle_count <= cycle_count + 1;
  end

  // Deterministic output backpressure exercises both beat-hold paths on every
  // job without coupling the pattern to fixture data.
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

  function automatic integer observed_prediction;
    integer index;
    integer best_value;
    integer candidate_value;
    begin
      observed_prediction = 0;
      best_value = $signed(observed_logits[0]);
      for (index = 1; index < LOGIT_ELEMENTS; index = index + 1) begin
        candidate_value = $signed(observed_logits[index]);
        if (candidate_value > best_value) begin
          best_value = candidate_value;
          observed_prediction = index;
        end
      end
    end
  endfunction

  task automatic check(input logic condition, input string message);
    begin
      if (condition !== 1'b1)
        $fatal(1, "CHECK FAILED fixture_index=%0d: %s",
               active_fixture_index, message);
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

  always @(posedge clk_i) begin : p_macro_scoreboard
    integer descriptor_index;
    integer opcode;
    integer engine;
    if (rst_ni && macro_cim_en_o && macro_compute_ready_i) begin
      descriptor_index = int'(trace_descriptor_index_o);
      opcode = descriptor_field(descriptor_index, DESC_OPCODE_WORD,
                                DESC_OPCODE_SHIFT, 5);
      engine = descriptor_field(descriptor_index, DESC_ENGINE_WORD,
                                DESC_ENGINE_SHIFT, 2);
      if ((engine != ABI2_ENGINE_CIM) ||
          !((opcode == ABI2_OPCODE_CONV2D) ||
            (opcode == ABI2_OPCODE_PWCONV) ||
            (opcode == ABI2_OPCODE_FC)))
        $fatal(1, "Macro-CIM used by non-dense descriptor %0d",
               descriptor_index);
      observed_macro_compute_count = observed_macro_compute_count + 1;
    end
  end

  always @(posedge clk_i) begin
    if (rst_ni && (irq_o !== completion_valid_o))
      $fatal(1, "IRQ/completion mismatch irq=%b completion=%b",
             irq_o, completion_valid_o);
  end

  always @(posedge clk_i) begin : p_output_scoreboard
    integer byte_index;
    integer logit_index;
    if (rst_ni && output_valid_o && output_ready_i) begin
      if (output_keep_o !== 8'hff)
        $fatal(1, "fixture_index=%0d output beat %0d KEEP mismatch",
               active_fixture_index, output_beat_count);
      if (output_last_o !== (output_beat_count == 1))
        $fatal(1, "fixture_index=%0d output beat %0d LAST mismatch",
               active_fixture_index, output_beat_count);
      if (output_beat_count > 1)
        $fatal(1, "fixture_index=%0d emitted more than two output beats",
               active_fixture_index);
      for (byte_index = 0; byte_index < 8; byte_index = byte_index + 1) begin
        logit_index = output_beat_count*8 + byte_index;
        if (logit_index < LOGIT_ELEMENTS) begin
          observed_logits[logit_index] =
              output_data_o[byte_index*8 +: 8];
          if (output_data_o[byte_index*8 +: 8] !==
              golden_logits[logit_index])
            $fatal(1,
                "fixture_index=%0d logit=%0d mismatch got=%02x expected=%02x",
                active_fixture_index, logit_index,
                output_data_o[byte_index*8 +: 8],
                golden_logits[logit_index]);
        end else if (output_data_o[byte_index*8 +: 8] !== 8'h00) begin
          $fatal(1, "fixture_index=%0d output ABI pad byte %0d is not zero",
                 active_fixture_index, logit_index);
        end
      end
      output_beat_count = output_beat_count + 1;
    end
  end

  initial begin : p_test
    string fixture_dir;
    string fixture_path;
    integer sample_count;
    integer sample_start;
    integer input_fd;
    integer logits_fd;
    integer labels_fd;
    integer bytes_read;
    integer fixture_index;
    integer prediction;
    integer correct_count;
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
    integer dense_count;
    integer timeout;
    longint unsigned job_cycle_start;

    fixture_dir = "";
    sample_count = 0;
    sample_start = 0;
    if (!$value$plusargs("FIXTURE_ROOT=%s", fixture_dir))
      $fatal(1, "missing required +FIXTURE_ROOT plusarg");
    if (!$value$plusargs("SAMPLE_COUNT=%d", sample_count))
      $fatal(1, "missing required +SAMPLE_COUNT plusarg");
    if (!$value$plusargs("SAMPLE_START=%d", sample_start))
      sample_start = 0;
    if ((sample_count <= 0) || (sample_count > 32768))
      $fatal(1, "SAMPLE_COUNT must be in 1..32768, got %0d", sample_count);
    if ((sample_start < 0) || ((sample_start + sample_count) > 32768))
      $fatal(1, "SAMPLE_START/count range is invalid: start=%0d count=%0d",
             sample_start, sample_count);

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
    start_job_id_i = JOB_ID_BASE;
    soft_abort_i = 1'b0;
    input_valid_i = 1'b0;
    input_data_i = '0;
    input_keep_i = '0;
    input_last_i = 1'b0;
    output_ready_i = 1'b1;
    completion_ready_i = 1'b0;
    expected_macro_compute_count = 0;
    observed_macro_compute_count = 0;
    output_beat_count = 0;
    active_fixture_index = -1;
    checks = 0;
    correct_count = 0;

    for (i = 0; i < DESCRIPTOR_COUNT_MAX; i = i + 1)
      descriptor_mem[i] = 'x;
    for (bank = 0; bank < SPAD_BANK_COUNT; bank = bank + 1)
      for (row = 0; row < 512; row = row + 1) begin
        case (bank)
          0: begin weight_bank0[row] = 'x; param_bank0[row] = 'x; end
          1: begin weight_bank1[row] = 'x; param_bank1[row] = 'x; end
          2: begin weight_bank2[row] = 'x; param_bank2[row] = 'x; end
          default: begin weight_bank3[row] = 'x; param_bank3[row] = 'x; end
        endcase
      end
    for (i = 0; i < LUT_BACKING_SECTION_BYTES; i = i + 1)
      lut_mem[i] = 'x;

    fixture_path = $sformatf("%s/descriptors.mem", fixture_dir);
    $readmemh(fixture_path, descriptor_mem);
    fixture_path = $sformatf("%s/weight_bank0.mem", fixture_dir);
    $readmemh(fixture_path, weight_bank0);
    fixture_path = $sformatf("%s/weight_bank1.mem", fixture_dir);
    $readmemh(fixture_path, weight_bank1);
    fixture_path = $sformatf("%s/weight_bank2.mem", fixture_dir);
    $readmemh(fixture_path, weight_bank2);
    fixture_path = $sformatf("%s/weight_bank3.mem", fixture_dir);
    $readmemh(fixture_path, weight_bank3);
    fixture_path = $sformatf("%s/param_bank0.mem", fixture_dir);
    $readmemh(fixture_path, param_bank0);
    fixture_path = $sformatf("%s/param_bank1.mem", fixture_dir);
    $readmemh(fixture_path, param_bank1);
    fixture_path = $sformatf("%s/param_bank2.mem", fixture_dir);
    $readmemh(fixture_path, param_bank2);
    fixture_path = $sformatf("%s/param_bank3.mem", fixture_dir);
    $readmemh(fixture_path, param_bank3);
    fixture_path = $sformatf("%s/lut.mem", fixture_dir);
    $readmemh(fixture_path, lut_mem);

    fixture_path = $sformatf("%s/inputs.bin", fixture_dir);
    input_fd = $fopen(fixture_path, "rb");
    if (input_fd == 0)
      $fatal(1, "cannot open inputs fixture: %s", fixture_path);
    fixture_path = $sformatf("%s/golden_logits.bin", fixture_dir);
    logits_fd = $fopen(fixture_path, "rb");
    if (logits_fd == 0)
      $fatal(1, "cannot open logits fixture: %s", fixture_path);
    fixture_path = $sformatf("%s/labels.bin", fixture_dir);
    labels_fd = $fopen(fixture_path, "rb");
    if (labels_fd == 0)
      $fatal(1, "cannot open labels fixture: %s", fixture_path);

    for (d = 0; d < PRODUCTION_DESCRIPTOR_COUNT; d = d + 1)
      if ($isunknown(descriptor_mem[d]))
        $fatal(1, "descriptor fixture contains X/Z at %0d", d);
    for (bank = 0; bank < SPAD_BANK_COUNT; bank = bank + 1)
      for (row = 0; row < 512; row = row + 1) begin
        if ($isunknown(weight_row(bank, row)))
          $fatal(1, "weight fixture contains X/Z bank=%0d row=%0d",
                 bank, row);
        if ($isunknown(parameter_row(bank, row)))
          $fatal(1, "parameter fixture contains X/Z bank=%0d row=%0d",
                 bank, row);
      end
    for (i = 0; i < LUT_BACKING_SECTION_BYTES; i = i + 1)
      if ($isunknown(lut_mem[i]))
        $fatal(1, "LUT fixture contains X/Z at %0d", i);

    dense_count = 0;
    for (d = 0; d < PRODUCTION_DESCRIPTOR_COUNT; d = d + 1) begin
      width = descriptor_field(d, DESC_WIDTH_WORD, DESC_WIDTH_SHIFT, 7);
      hout = descriptor_field(d, DESC_HOUT_WORD, DESC_HOUT_SHIFT, 6);
      cout = descriptor_field(d, DESC_COUT_WORD, DESC_COUT_SHIFT, 6);
      engine = descriptor_field(d, DESC_ENGINE_WORD, DESC_ENGINE_SHIFT, 2);
      opcode = descriptor_field(d, DESC_OPCODE_WORD, DESC_OPCODE_SHIFT, 5);
      if (engine == ABI2_ENGINE_CIM) begin
        if (!((opcode == ABI2_OPCODE_CONV2D) ||
              (opcode == ABI2_OPCODE_PWCONV) ||
              (opcode == ABI2_OPCODE_FC)))
          $fatal(1, "fixture routes non-dense descriptor %0d to CIM", d);
        expected_macro_compute_count = expected_macro_compute_count +
            width*hout*((cout + 7)/8);
        dense_count = dense_count + 1;
      end else if ((opcode == ABI2_OPCODE_CONV2D) ||
                   (opcode == ABI2_OPCODE_PWCONV) ||
                   (opcode == ABI2_OPCODE_FC)) begin
        $fatal(1, "fixture routes dense descriptor %0d away from CIM", d);
      end
    end
    check(dense_count == 19, "program contains exactly 19 CIM descriptors");

    repeat (8) @(posedge clk_i);
    @(negedge clk_i);
    rst_ni = 1'b1;
    repeat (3) @(posedge clk_i);

    // Shared model/program publication happens exactly once.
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

    // Advance all three compact streams together.  This allows a host runner
    // to reuse one elaborated snapshot in bounded run-many batches without
    // creating per-sample fixtures.
    for (i = 0; i < sample_start; i = i + 1) begin
      bytes_read = $fread(input_mem, input_fd);
      if (bytes_read != INPUT_ELEMENTS)
        $fatal(1, "short inputs.bin while seeking SAMPLE_START=%0d", sample_start);
      bytes_read = $fread(golden_logits, logits_fd);
      if (bytes_read != LOGIT_ELEMENTS)
        $fatal(1, "short golden_logits.bin while seeking SAMPLE_START=%0d", sample_start);
      bytes_read = $fread(label_mem, labels_fd);
      if (bytes_read != 1)
        $fatal(1, "short labels.bin while seeking SAMPLE_START=%0d", sample_start);
    end

    for (fixture_index = sample_start;
         fixture_index < (sample_start + sample_count);
         fixture_index = fixture_index + 1) begin
      active_fixture_index = fixture_index;
      for (i = 0; i < INPUT_ELEMENTS; i = i + 1)
        input_mem[i] = 'x;
      for (i = 0; i < LOGIT_ELEMENTS; i = i + 1) begin
        golden_logits[i] = 'x;
        observed_logits[i] = 'x;
      end
      label_mem[0] = 'x;

      bytes_read = $fread(input_mem, input_fd);
      if (bytes_read != INPUT_ELEMENTS)
        $fatal(1,
            "fixture_index=%0d short inputs.bin record got=%0d expected=%0d",
            fixture_index, bytes_read, INPUT_ELEMENTS);
      bytes_read = $fread(golden_logits, logits_fd);
      if (bytes_read != LOGIT_ELEMENTS)
        $fatal(1,
            "fixture_index=%0d short golden_logits.bin record got=%0d expected=%0d",
            fixture_index, bytes_read, LOGIT_ELEMENTS);
      bytes_read = $fread(label_mem, labels_fd);
      if (bytes_read != 1)
        $fatal(1,
            "fixture_index=%0d short labels.bin record got=%0d expected=1",
            fixture_index, bytes_read);
      if (label_mem[0] >= LOGIT_ELEMENTS)
        $fatal(1, "fixture_index=%0d label is out of range: %0d",
               fixture_index, label_mem[0]);

      for (i = 0; i < INPUT_ELEMENTS; i = i + 1)
        if ($isunknown(input_mem[i]))
          $fatal(1, "fixture_index=%0d input contains X/Z at %0d",
                 fixture_index, i);
      for (i = 0; i < LOGIT_ELEMENTS; i = i + 1)
        if ($isunknown(golden_logits[i]))
          $fatal(1, "fixture_index=%0d golden logit contains X/Z at %0d",
                 fixture_index, i);

      output_beat_count = 0;
      observed_macro_compute_count = 0;
      start_job_id_i = abi2_job_id_t'(JOB_ID_BASE + fixture_index);
      job_cycle_start = cycle_count;

      @(negedge clk_i);
      start_valid_i = 1'b1;
      do @(posedge clk_i); while (!start_ready_o);
      @(negedge clk_i);
      start_valid_i = 1'b0;

      for (i = 0; i < INPUT_ELEMENTS/8; i = i + 1)
        drive_input_beat(i);

      timeout = 0;
      while (!completion_valid_o) begin
        @(posedge clk_i);
        timeout = timeout + 1;
        if (timeout > 25000000)
          $fatal(1,
              "fixture_index=%0d timeout phase=%0d macro_computes=%0d",
              fixture_index, phase_o, observed_macro_compute_count);
      end

      check(completion_success_o, "architectural completion succeeded");
      check(completion_job_id_o == start_job_id_i,
            "completion job identity preserved");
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
            "20 swaps return final ACT_SRC role to physical A");
      check(output_beat_count == 2, "exactly two output beats emitted");
      check(observed_macro_compute_count == expected_macro_compute_count,
            "Macro-CIM compute count matches production program");

      prediction = observed_prediction();
      if (prediction == label_mem[0])
        correct_count = correct_count + 1;
      $display(
          "ABI2_LOGITS_SAMPLE PASS fixture_index=%0d label=%0d prediction=%0d cycles=%0d",
          fixture_index, label_mem[0], prediction,
          cycle_count - job_cycle_start);

      @(negedge clk_i);
      completion_ready_i = 1'b1;
      @(posedge clk_i);
      @(negedge clk_i);
      completion_ready_i = 1'b0;
      repeat (2) @(posedge clk_i);
      check(!completion_valid_o && !irq_o && !busy_o && start_ready_o,
            "completion ACK returned core and all children to idle");
    end

    $fclose(input_fd);
    $fclose(logits_fd);
    $fclose(labels_fd);
    $display(
        "kws_dual_finite_tb PASS samples=%0d correct=%0d checks=%0d",
        sample_count, correct_count, checks);
    $finish;
  end
endmodule
