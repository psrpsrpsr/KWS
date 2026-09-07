`timescale 1ns/1ps

// Sequential, deadlock-free ABI2 descriptor issue/retirement controller.
// Whole-program preflight must have succeeded before start_valid_i is raised.
// This controller intentionally permits only one descriptor in flight; a
// phase barrier additionally waits for the execute fabric to report complete
// quiescence before applying an ACT_SRC/ACT_DST role swap.
module abi2_job_sequencer (
  input  logic                                      clk_i,
  input  logic                                      rst_ni,
  input  logic                                      flush_i,

  input  logic                                      start_valid_i,
  output logic                                      start_ready_o,
  input  abi2_runtime_pkg::abi2_job_id_t            start_job_id_i,
  input  logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                     start_descriptor_count_i,
  input  logic                                      start_src_role_is_b_i,

  output logic                                      descriptor_req_valid_o,
  input  logic                                      descriptor_req_ready_i,
  output abi2_runtime_pkg::abi2_desc_index_t        descriptor_req_index_o,
  input  logic                                      descriptor_rsp_valid_i,
  output logic                                      descriptor_rsp_ready_o,
  input  logic [127:0]                              descriptor_rsp_raw_i,
  input  logic                                      descriptor_rsp_error_i,

  output logic                                      command_valid_o,
  input  logic                                      command_ready_i,
  output abi2_runtime_pkg::abi2_op_command_t        command_o,

  input  logic                                      retire_valid_i,
  output logic                                      retire_ready_o,
  input  abi2_runtime_pkg::abi2_engine_completion_t retire_i,
  input  logic                                      fabric_quiescent_i,

  output logic                                      result_valid_o,
  input  logic                                      result_ready_i,
  output logic                                      result_success_o,
  output abi2_runtime_pkg::abi2_runtime_error_t     result_error_o,
  output logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                     result_retired_descriptors_o,
  output logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                     result_cim_descriptors_o,
  output logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                     result_nfu_descriptors_o,
  output logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                     result_barriers_o,
  output logic [abi2_runtime_pkg::ABI2_DESC_INDEX_WIDTH-1:0]
                                                     result_swaps_o,
  output logic                                      src_role_is_b_o,
  output logic                                      busy_o
);
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  localparam logic [7:0] DETAIL_BAD_START = 8'h31;
  localparam logic [7:0] DETAIL_DESCRIPTOR_FETCH = 8'h32;
  localparam logic [7:0] DETAIL_RETIRE_IDENTITY = 8'h33;
  localparam logic [7:0] DETAIL_RETIRE_COUNT = 8'h34;

  typedef enum logic [3:0] {
    ST_IDLE,
    ST_FETCH_REQ,
    ST_FETCH_RSP,
    ST_ISSUE,
    ST_WAIT_RETIRE,
    ST_BARRIER,
    ST_RESULT
  } state_e;

  state_e state_q;
  abi2_job_id_t job_id_q;
  abi2_desc_index_t descriptor_index_q;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] descriptor_count_q;
  logic src_role_is_b_q;
  abi2_decoded_descriptor_t descriptor_q;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] retired_q;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] cim_q;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] nfu_q;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] barriers_q;
  logic [ABI2_DESC_INDEX_WIDTH-1:0] swaps_q;
  logic result_success_q;
  abi2_runtime_error_t result_error_q;

  logic decoded_valid_c;
  logic [7:0] decoded_detail_c;
  abi2_decoded_descriptor_t decoded_descriptor_c;
  logic retire_identity_c;
  logic retire_count_c;

  abi2_desc_to_runtime u_decode (
    .raw_i(descriptor_rsp_raw_i),
    .descriptor_index_i(descriptor_index_q),
    .descriptor_count_i(descriptor_count_q),
    .descriptor_valid_o(decoded_valid_c),
    .error_detail_o(decoded_detail_c),
    .descriptor_o(decoded_descriptor_c)
  );

  assign start_ready_o = rst_ni && !flush_i && (state_q == ST_IDLE);
  assign descriptor_req_valid_o = rst_ni && !flush_i &&
                                  (state_q == ST_FETCH_REQ);
  assign descriptor_req_index_o = descriptor_index_q;
  assign descriptor_rsp_ready_o = rst_ni && !flush_i &&
                                  (state_q == ST_FETCH_RSP);

  assign command_valid_o = rst_ni && !flush_i && (state_q == ST_ISSUE);
  always_comb begin
    command_o = '0;
    command_o.job_id = job_id_q;
    command_o.op_tag = descriptor_index_q;
    command_o.descriptor_index = descriptor_index_q;
    command_o.src_role_is_b = src_role_is_b_q;
    command_o.descriptor = descriptor_q;
  end

  assign retire_ready_o = rst_ni && !flush_i &&
                          (state_q == ST_WAIT_RETIRE);
  assign retire_identity_c =
      (retire_i.job_id == job_id_q) &&
      (retire_i.op_tag == descriptor_index_q) &&
      (retire_i.descriptor_index == descriptor_index_q);
  assign retire_count_c =
      retire_i.produced_count == descriptor_q.expected_output_count;

  assign result_valid_o = rst_ni && !flush_i && (state_q == ST_RESULT);
  assign result_success_o = result_success_q;
  assign result_error_o = result_error_q;
  assign result_retired_descriptors_o = retired_q;
  assign result_cim_descriptors_o = cim_q;
  assign result_nfu_descriptors_o = nfu_q;
  assign result_barriers_o = barriers_q;
  assign result_swaps_o = swaps_q;
  assign src_role_is_b_o = src_role_is_b_q;
  assign busy_o = state_q != ST_IDLE;

  task automatic latch_error(
    input abi2_runtime_error_class_e error_class,
    input logic [7:0] detail
  );
    begin
      result_success_q                <= 1'b0;
      result_error_q.error_class      <= error_class;
      result_error_q.detail          <= detail;
      result_error_q.descriptor_index <= descriptor_index_q;
      state_q                         <= ST_RESULT;
    end
  endtask

  task automatic finish_or_advance;
    begin
      if (descriptor_q.last) begin
        result_success_q <= 1'b1;
        result_error_q   <= '0;
        state_q          <= ST_RESULT;
      end else begin
        descriptor_index_q <= descriptor_index_q + 1'b1;
        state_q             <= ST_FETCH_REQ;
      end
    end
  endtask

  always_ff @(posedge clk_i or negedge rst_ni) begin : p_sequencer
    if (!rst_ni) begin
      state_q            <= ST_IDLE;
      job_id_q           <= '0;
      descriptor_index_q <= '0;
      descriptor_count_q <= '0;
      src_role_is_b_q    <= 1'b0;
      descriptor_q       <= '0;
      retired_q          <= '0;
      cim_q              <= '0;
      nfu_q              <= '0;
      barriers_q         <= '0;
      swaps_q            <= '0;
      result_success_q   <= 1'b0;
      result_error_q     <= '0;
    end else if (flush_i) begin
      state_q            <= ST_IDLE;
      descriptor_index_q <= '0;
      descriptor_count_q <= '0;
      retired_q          <= '0;
      cim_q              <= '0;
      nfu_q              <= '0;
      barriers_q         <= '0;
      swaps_q            <= '0;
      result_success_q   <= 1'b0;
      result_error_q     <= '0;
    end else begin
      unique case (state_q)
        ST_IDLE: begin
          if (start_valid_i && start_ready_o) begin
            job_id_q           <= start_job_id_i;
            descriptor_count_q <= start_descriptor_count_i;
            descriptor_index_q <= '0;
            src_role_is_b_q    <= start_src_role_is_b_i;
            retired_q          <= '0;
            cim_q              <= '0;
            nfu_q              <= '0;
            barriers_q         <= '0;
            swaps_q            <= '0;
            result_success_q   <= 1'b0;
            result_error_q     <= '0;
            if ((start_descriptor_count_i == 0) ||
                (start_descriptor_count_i > DESCRIPTOR_COUNT_MAX)) begin
              result_error_q.error_class <= ABI2_RUNTIME_ERROR_BAD_JOB;
              result_error_q.detail <= DETAIL_BAD_START;
              result_error_q.descriptor_index <= '0;
              state_q <= ST_RESULT;
            end else begin
              state_q <= ST_FETCH_REQ;
            end
          end
        end

        ST_FETCH_REQ: begin
          if (descriptor_req_valid_o && descriptor_req_ready_i)
            state_q <= ST_FETCH_RSP;
        end

        ST_FETCH_RSP: begin
          if (descriptor_rsp_valid_i && descriptor_rsp_ready_o) begin
            if (descriptor_rsp_error_i)
              latch_error(ABI2_RUNTIME_ERROR_BAD_DESCRIPTOR,
                          DETAIL_DESCRIPTOR_FETCH);
            else if (!decoded_valid_c)
              latch_error(ABI2_RUNTIME_ERROR_BAD_DESCRIPTOR,
                          decoded_detail_c);
            else begin
              descriptor_q <= decoded_descriptor_c;
              state_q      <= ST_ISSUE;
            end
          end
        end

        ST_ISSUE: begin
          if (command_valid_o && command_ready_i)
            state_q <= ST_WAIT_RETIRE;
        end

        ST_WAIT_RETIRE: begin
          if (retire_valid_i && retire_ready_o) begin
            if (!retire_identity_c)
              latch_error(ABI2_RUNTIME_ERROR_PROTOCOL,
                          DETAIL_RETIRE_IDENTITY);
            else if (retire_i.error_class != ABI2_RUNTIME_ERROR_NONE)
              latch_error(retire_i.error_class, retire_i.error_detail);
            else if (!retire_count_c)
              latch_error(ABI2_RUNTIME_ERROR_PROTOCOL, DETAIL_RETIRE_COUNT);
            else begin
              retired_q <= retired_q + 1'b1;
              if (descriptor_q.engine == ABI2_ENGINE_CIM)
                cim_q <= cim_q + 1'b1;
              else if (descriptor_q.engine == ABI2_ENGINE_NFU)
                nfu_q <= nfu_q + 1'b1;
              if (descriptor_q.phase_barrier) begin
                barriers_q <= barriers_q + 1'b1;
                state_q <= ST_BARRIER;
              end else begin
                finish_or_advance();
              end
            end
          end
        end

        ST_BARRIER: begin
          if (fabric_quiescent_i) begin
            if (descriptor_q.swap_on_done) begin
              src_role_is_b_q <= ~src_role_is_b_q;
              swaps_q         <= swaps_q + 1'b1;
            end
            finish_or_advance();
          end
        end

        ST_RESULT: begin
          if (result_valid_o && result_ready_i)
            state_q <= ST_IDLE;
        end

        default: latch_error(ABI2_RUNTIME_ERROR_INTERNAL,
                             DETAIL_BAD_START);
      endcase
    end
  end
endmodule
