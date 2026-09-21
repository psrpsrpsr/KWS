`timescale 1ns/1ps

// Full production-program preflight against the exported W8A8 fixture.
// The test reconstructs the global interleaved parameter address space from
// the four bank images and independently marks every header/body record that
// is legal to touch.  This proves that the 150 alignment-padding records in
// the 1700-record used prefix are never inspected.
module abi2_program_preflight_fixture_tb;

  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  logic clk_i;
  logic rst_ni;
  logic flush_i;
  logic start_valid_i;
  logic start_ready_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] start_descriptor_count_i;
  logic [11:0] start_parameter_used_records_i;
  logic [12:0] start_lut_used_bytes_i;
  logic result_valid_o;
  logic result_ready_i;
  logic result_approved_o;
  logic [7:0] result_error_class_o;
  logic [7:0] result_error_detail_o;
  logic [7:0] result_record_error_detail_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] result_first_descriptor_o;
  logic [10:0] result_first_record_o;
  logic [7:0] result_first_body_ordinal_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] result_validated_descriptors_o;
  logic [15:0] result_parameter_records_read_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] result_cim_descriptors_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] result_nfu_descriptors_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] result_barrier_descriptors_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] result_swap_descriptors_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] result_last_descriptors_o;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] result_last_descriptor_index_o;
  logic busy_o;
  logic descriptor_req_valid_o;
  logic descriptor_req_ready_i;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] descriptor_req_index_o;
  logic descriptor_rsp_valid_i;
  logic descriptor_rsp_ready_o;
  logic [127:0] descriptor_rsp_raw_i;
  logic descriptor_rsp_error_i;
  logic param_req_valid_o;
  logic param_req_ready_i;
  logic [10:0] param_req_index_o;
  logic param_rsp_valid_i;
  logic param_rsp_ready_o;
  abi2_parameter_record_raw_t param_rsp_record_i;
  logic param_rsp_error_i;

  logic [127:0] descriptor_mem [0:DESCRIPTOR_COUNT_MAX-1];
  abi2_parameter_record_raw_t param_bank0 [0:511];
  abi2_parameter_record_raw_t param_bank1 [0:511];
  abi2_parameter_record_raw_t param_bank2 [0:511];
  abi2_parameter_record_raw_t param_bank3 [0:511];
  logic expected_parameter_access [0:PARAMETER_RECORD_COUNT-1];
  logic observed_parameter_access [0:PARAMETER_RECORD_COUNT-1];

  logic descriptor_pending_q;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] descriptor_pending_index_q;
  logic [2:0] descriptor_delay_q;
  logic parameter_pending_q;
  logic [10:0] parameter_pending_index_q;
  logic [2:0] parameter_delay_q;
  logic [15:0] lfsr_q;
  integer descriptor_request_count;
  integer parameter_request_count;
  integer expected_parameter_count;
  integer checks;

  abi2_program_preflight u_dut (
    .clk_i                              (clk_i),
    .rst_ni                             (rst_ni),
    .flush_i                            (flush_i),
    .hard_flush_i                       (1'b0),
    .start_valid_i                      (start_valid_i),
    .start_ready_o                      (start_ready_o),
    .start_descriptor_count_i           (start_descriptor_count_i),
    .start_parameter_used_records_i     (start_parameter_used_records_i),
    .start_lut_used_bytes_i             (start_lut_used_bytes_i),
    .result_valid_o                     (result_valid_o),
    .result_ready_i                     (result_ready_i),
    .result_approved_o                  (result_approved_o),
    .result_error_class_o               (result_error_class_o),
    .result_error_detail_o              (result_error_detail_o),
    .result_record_error_detail_o       (result_record_error_detail_o),
    .result_first_descriptor_o          (result_first_descriptor_o),
    .result_first_record_o              (result_first_record_o),
    .result_first_body_ordinal_o        (result_first_body_ordinal_o),
    .result_validated_descriptors_o     (result_validated_descriptors_o),
    .result_parameter_records_read_o    (result_parameter_records_read_o),
    .result_cim_descriptors_o           (result_cim_descriptors_o),
    .result_nfu_descriptors_o           (result_nfu_descriptors_o),
    .result_barrier_descriptors_o       (result_barrier_descriptors_o),
    .result_swap_descriptors_o          (result_swap_descriptors_o),
    .result_last_descriptors_o          (result_last_descriptors_o),
    .result_last_descriptor_index_o     (result_last_descriptor_index_o),
    .busy_o                             (busy_o),
    .descriptor_req_valid_o             (descriptor_req_valid_o),
    .descriptor_req_ready_i             (descriptor_req_ready_i),
    .descriptor_req_index_o             (descriptor_req_index_o),
    .descriptor_rsp_valid_i             (descriptor_rsp_valid_i),
    .descriptor_rsp_ready_o             (descriptor_rsp_ready_o),
    .descriptor_rsp_raw_i               (descriptor_rsp_raw_i),
    .descriptor_rsp_error_i             (descriptor_rsp_error_i),
    .param_req_valid_o                  (param_req_valid_o),
    .param_req_ready_i                  (param_req_ready_i),
    .param_req_index_o                  (param_req_index_o),
    .param_rsp_valid_i                  (param_rsp_valid_i),
    .param_rsp_ready_o                  (param_rsp_ready_o),
    .param_rsp_record_i                 (param_rsp_record_i),
    .param_rsp_error_i                  (param_rsp_error_i)
  );

  always #5 clk_i = ~clk_i;

  function automatic abi2_parameter_record_raw_t global_parameter_record(
    input logic [10:0] index
  );
    begin
      case (index[1:0])
        2'd0: global_parameter_record = param_bank0[index[10:2]];
        2'd1: global_parameter_record = param_bank1[index[10:2]];
        2'd2: global_parameter_record = param_bank2[index[10:2]];
        default: global_parameter_record = param_bank3[index[10:2]];
      endcase
    end
  endfunction

  assign descriptor_req_ready_i = rst_ni && !descriptor_pending_q &&
      !descriptor_rsp_valid_i && lfsr_q[0];
  assign param_req_ready_i = rst_ni && !parameter_pending_q &&
      !param_rsp_valid_i && lfsr_q[1];

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      lfsr_q <= 16'hb4d3;
      descriptor_pending_q <= 1'b0;
      descriptor_pending_index_q <= '0;
      descriptor_delay_q <= '0;
      descriptor_rsp_valid_i <= 1'b0;
      descriptor_rsp_raw_i <= '0;
      descriptor_rsp_error_i <= 1'b0;
      descriptor_request_count <= 0;
    end else begin
      lfsr_q <= {lfsr_q[14:0], lfsr_q[15] ^ lfsr_q[13] ^
                                   lfsr_q[12] ^ lfsr_q[10]};
      if (descriptor_rsp_valid_i && descriptor_rsp_ready_o)
        descriptor_rsp_valid_i <= 1'b0;
      if (descriptor_req_valid_o && descriptor_req_ready_i) begin
        if (descriptor_pending_q || descriptor_rsp_valid_i)
          $fatal(1, "fixture descriptor memory exceeded one outstanding");
        if (descriptor_req_index_o != descriptor_request_count)
          $fatal(1, "descriptor walk is not sequential: got %0d expected %0d",
                 descriptor_req_index_o, descriptor_request_count);
        descriptor_pending_q <= 1'b1;
        descriptor_pending_index_q <= descriptor_req_index_o;
        descriptor_delay_q <= {1'b0, lfsr_q[3:2]};
        descriptor_request_count <= descriptor_request_count + 1;
      end
      if (descriptor_pending_q) begin
        if (descriptor_delay_q != 0) begin
          descriptor_delay_q <= descriptor_delay_q - 1'b1;
        end else if (!descriptor_rsp_valid_i) begin
          descriptor_rsp_valid_i <= 1'b1;
          descriptor_rsp_raw_i <= descriptor_mem[descriptor_pending_index_q];
          descriptor_pending_q <= 1'b0;
        end
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      parameter_pending_q <= 1'b0;
      parameter_pending_index_q <= '0;
      parameter_delay_q <= '0;
      param_rsp_valid_i <= 1'b0;
      param_rsp_record_i <= '0;
      param_rsp_error_i <= 1'b0;
      parameter_request_count <= 0;
    end else begin
      if (param_rsp_valid_i && param_rsp_ready_o)
        param_rsp_valid_i <= 1'b0;
      if (param_req_valid_o && param_req_ready_i) begin
        if (parameter_pending_q || param_rsp_valid_i)
          $fatal(1, "fixture parameter memory exceeded one outstanding");
        if (param_req_index_o >= 11'd1700)
          $fatal(1, "parameter request crossed logical used prefix: %0d",
                 param_req_index_o);
        if (!expected_parameter_access[param_req_index_o])
          $fatal(1, "preflight accessed alignment padding record %0d",
                 param_req_index_o);
        if (observed_parameter_access[param_req_index_o])
          $fatal(1, "preflight accessed parameter record %0d twice",
                 param_req_index_o);
        observed_parameter_access[param_req_index_o] <= 1'b1;
        parameter_pending_q <= 1'b1;
        parameter_pending_index_q <= param_req_index_o;
        parameter_delay_q <= {1'b0, lfsr_q[6:5]};
        parameter_request_count <= parameter_request_count + 1;
      end
      if (parameter_pending_q) begin
        if (parameter_delay_q != 0) begin
          parameter_delay_q <= parameter_delay_q - 1'b1;
        end else if (!param_rsp_valid_i) begin
          param_rsp_valid_i <= 1'b1;
          param_rsp_record_i <=
              global_parameter_record(parameter_pending_index_q);
          parameter_pending_q <= 1'b0;
        end
      end
    end
  end

  task automatic check(input logic condition, input string message);
    begin
      if (!condition)
        $fatal(1, "CHECK FAILED: %s", message);
      checks = checks + 1;
    end
  endtask

  initial begin
    integer i;
    integer d;
    integer r;
    integer param_base;
    integer body_count;
    integer barrier_from_image;
    integer swap_from_image;
    integer last_from_image;
    integer cim_from_image;
    integer nfu_from_image;
    integer timeout;
    logic [127:0] header_record;
    logic [7:0] approved_class_hold;
    logic [15:0] approved_reads_hold;

    clk_i = 1'b0;
    rst_ni = 1'b0;
    flush_i = 1'b0;
    start_valid_i = 1'b0;
    start_descriptor_count_i = '0;
    start_parameter_used_records_i = '0;
    start_lut_used_bytes_i = '0;
    result_ready_i = 1'b0;
    checks = 0;
    expected_parameter_count = 0;
    barrier_from_image = 0;
    swap_from_image = 0;
    last_from_image = 0;
    cim_from_image = 0;
    nfu_from_image = 0;
    for (i = 0; i < DESCRIPTOR_COUNT_MAX; i = i + 1)
      descriptor_mem[i] = '0;
    for (i = 0; i < PARAMETER_RECORD_COUNT; i = i + 1) begin
      expected_parameter_access[i] = 1'b0;
      observed_parameter_access[i] = 1'b0;
    end

    // The ABI2 regression runner executes each test below build/<run>/<top>;
    // two parent traversals therefore reach the shared build fixture.
    $readmemh("../../w8a8_rtl_fixture_s0/descriptors.mem", descriptor_mem);
    $readmemh("../../w8a8_rtl_fixture_s0/param_bank0.mem", param_bank0);
    $readmemh("../../w8a8_rtl_fixture_s0/param_bank1.mem", param_bank1);
    $readmemh("../../w8a8_rtl_fixture_s0/param_bank2.mem", param_bank2);
    $readmemh("../../w8a8_rtl_fixture_s0/param_bank3.mem", param_bank3);

    // Independently derive the exact record set and schedule counts from the
    // frozen fixture instead of trusting DUT diagnostics.
    for (d = 0; d < PRODUCTION_DESCRIPTOR_COUNT; d = d + 1) begin
      param_base = descriptor_mem[d][96 + DESC_PARAM_BASE_SHIFT +: 11];
      header_record = global_parameter_record(param_base[10:0]);
      body_count = header_record[PARAM_OP_HEADER_BODY_COUNT_LSB +:
                                 PARAM_OP_HEADER_BODY_COUNT_WIDTH];
      for (r = param_base; r <= param_base + body_count; r = r + 1) begin
        if (expected_parameter_access[r])
          $fatal(1, "fixture parameter programs overlap at record %0d", r);
        expected_parameter_access[r] = 1'b1;
        expected_parameter_count = expected_parameter_count + 1;
      end
      barrier_from_image = barrier_from_image +
          descriptor_mem[d][DESC_PHASE_BARRIER_SHIFT];
      swap_from_image = swap_from_image +
          descriptor_mem[d][DESC_SWAP_ON_DONE_SHIFT];
      last_from_image = last_from_image +
          descriptor_mem[d][DESC_LAST_SHIFT];
      if (descriptor_mem[d][DESC_ENGINE_SHIFT +: 2] == ABI2_ENGINE_CIM)
        cim_from_image = cim_from_image + 1;
      if (descriptor_mem[d][DESC_ENGINE_SHIFT +: 2] == ABI2_ENGINE_NFU)
        nfu_from_image = nfu_from_image + 1;
    end
    check(expected_parameter_count == 1550,
          "fixture contains exactly 1550 header/body records");
    check(1700 - expected_parameter_count == 150,
          "fixture used prefix contains exactly 150 padding records");
    check(cim_from_image == 19 && nfu_from_image == 50,
          "fixture encodes 19 CIM and 50 NFU descriptors");
    check(barrier_from_image == 44 && swap_from_image == 20 &&
          last_from_image == 1 && descriptor_mem[68][DESC_LAST_SHIFT],
          "fixture scheduling flags are 44/20/last68");

    repeat (5) @(posedge clk_i);
    rst_ni = 1'b1;
    repeat (2) @(posedge clk_i);

    @(negedge clk_i);
    start_descriptor_count_i = PRODUCTION_DESCRIPTOR_COUNT;
    start_parameter_used_records_i = 12'd1700;
    start_lut_used_bytes_i = 13'd3072;
    start_valid_i = 1'b1;
    do @(posedge clk_i); while (!start_ready_o);
    @(negedge clk_i);
    start_valid_i = 1'b0;
    // These live ports may now change; the running job must use the snapshot.
    start_descriptor_count_i = 7'd1;
    start_parameter_used_records_i = 12'd4;
    start_lut_used_bytes_i = 13'd0;

    timeout = 0;
    while (!result_valid_o) begin
      @(posedge clk_i);
      timeout = timeout + 1;
      if (timeout > 40000)
        $fatal(1, "timeout waiting for real 69-op preflight");
    end

    check(result_approved_o, "real 69-op W8A8 program approved");
    check(result_error_class_o == ABI2_RUNTIME_ERROR_NONE &&
          result_error_detail_o == 0 &&
          result_record_error_detail_o == 0,
          "approved production program has no diagnostic");
    check(result_validated_descriptors_o == 69 &&
          descriptor_request_count == 69,
          "all 69 descriptors fetched and validated exactly once");
    check(result_parameter_records_read_o == 1550 &&
          parameter_request_count == 1550,
          "all 1550 non-padding parameter records read exactly once");
    check(result_cim_descriptors_o == 19 &&
          result_nfu_descriptors_o == 50,
          "preflight preserves mandatory 19-CIM/50-NFU split");
    check(result_barrier_descriptors_o == 44 &&
          result_swap_descriptors_o == 20,
          "preflight observes 44 barriers and 20 swaps");
    check(result_last_descriptors_o == 1 &&
          result_last_descriptor_index_o == 68,
          "one terminal descriptor occurs at index 68");
    check(result_first_descriptor_o == {ABI2_DESC_INDEX_WIDTH{1'b1}} &&
          result_first_record_o == 11'h7ff &&
          result_first_body_ordinal_o == 8'hff,
          "approved result exposes no false failure location");
    for (i = 0; i < 1700; i = i + 1) begin
      if (observed_parameter_access[i] != expected_parameter_access[i])
        $fatal(1, "record coverage mismatch at global record %0d", i);
    end
    checks = checks + 1;

    approved_class_hold = result_error_class_o;
    approved_reads_hold = result_parameter_records_read_o;
    repeat (5) begin
      @(posedge clk_i);
      check(result_valid_o && result_approved_o &&
            result_error_class_o == approved_class_hold &&
            result_parameter_records_read_o == approved_reads_hold,
            "production result stable under backpressure");
    end
    @(negedge clk_i);
    result_ready_i = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    result_ready_i = 1'b0;
    check(start_ready_o && !busy_o,
          "preflight returns idle only after result acceptance");

    $display("abi2_program_preflight_fixture_tb PASS (%0d checks)", checks);
    $finish;
  end

endmodule
