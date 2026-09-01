`timescale 1ns/1ps

module job_sequencer #(
  parameter int unsigned INPUT_BYTE_COUNT  = kws_npu_pkg::INPUT_BYTES,
  parameter int unsigned OUTPUT_BYTE_COUNT = kws_npu_pkg::OUTPUT_BYTES
) (
  input  logic                         clk_i,
  input  logic                         rst_ni,

  input  logic                         start_pulse_i,
  input  kws_npu_pkg::job_cfg_t        job_cfg_i,
  input  logic                         soft_abort_pulse_i,

  output logic                         dma_cmd_valid_o,
  input  logic                         dma_cmd_ready_i,
  output kws_npu_pkg::npu_dma_cmd_t    dma_cmd_o,
  input  logic                         dma_rsp_valid_i,
  output logic                         dma_rsp_ready_o,
  input  kws_npu_pkg::npu_dma_rsp_t    dma_rsp_i,

  output logic                         fetch_valid_o,
  input  logic                         fetch_ready_i,
  output logic [15:0]                  fetch_job_id_o,
  output logic [6:0]                   fetch_desc_index_o,
  output logic                         fetch_desc_bank_o,
  output logic                         fetch_src_role_is_b_o,
  output logic [6:0]                   fetch_desc_count_o,

  input  logic                         decoded_op_valid_i,
  output logic                         decoded_op_ready_o,
  input  kws_npu_pkg::op_cmd_t         decoded_op_i,
  input  logic                         decode_error_valid_i,
  output logic                         decode_error_ready_o,
  input  kws_npu_pkg::npu_error_event_t decode_error_i,

  output logic                         dispatch_valid_o,
  input  logic                         dispatch_ready_i,
  output kws_npu_pkg::op_cmd_t         dispatch_cmd_o,

  input  logic                         engine_rsp_valid_i,
  output logic                         engine_rsp_ready_o,
  input  kws_npu_pkg::engine_rsp_t     engine_rsp_i,
  input  logic                         commit_rsp_valid_i,
  output logic                         commit_rsp_ready_o,
  input  kws_npu_pkg::commit_rsp_t     commit_rsp_i,

  input  logic                         runtime_error_valid_i,
  output logic                         runtime_error_ready_o,
  input  kws_npu_pkg::npu_error_event_t runtime_error_i,
  input  logic                         barrier_ok_i,
  input  logic                         drain_ok_i,

  input  logic                         stall_any_i,
  input  logic                         dma_active_i,
  input  logic                         nfu_active_i,
  input  logic                         cim_active_i,
  input  logic                         postop_active_i,

  output logic                         busy_o,
  output logic                         aborting_o,
  output logic                         fatal_o,
  output kws_npu_pkg::npu_ctrl_state_e state_o,
  output logic [6:0]                   current_desc_index_o,
  output logic                         src_role_is_b_o,
  output logic                         role_swap_pulse_o,

  output logic                         completion_valid_o,
  output logic                         completion_error_o,
  output logic                         error_event_valid_o,
  output kws_npu_pkg::npu_error_event_t error_event_o,

  output logic [31:0]                  total_cycles_o,
  output logic [31:0]                  op_cycles_o,
  output logic [31:0]                  stall_cycles_o,
  output logic [31:0]                  dma_cycles_o,
  output logic [31:0]                  nfu_cycles_o,
  output logic [31:0]                  cim_cycles_o,
  output logic [31:0]                  postop_cycles_o
);
  import kws_npu_pkg::*;

  npu_ctrl_state_e state_q;
  job_cfg_t job_cfg_q;
  op_cmd_t active_cmd_q;
  npu_error_event_t error_q;
  npu_error_event_t error_event_payload_q;

  logic [6:0] pc_q;
  logic src_role_is_b_q;
  logic dma_cmd_issued_q;
  logic engine_done_seen_q;
  logic commit_done_seen_q;
  logic completion_valid_q;
  logic completion_error_q;
  logic error_event_valid_q;
  logic role_swap_pulse_q;

  logic [31:0] total_cycles_q;
  logic [31:0] op_cycles_q;
  logic [31:0] stall_cycles_q;
  logic [31:0] dma_cycles_q;
  logic [31:0] nfu_cycles_q;
  logic [31:0] cim_cycles_q;
  logic [31:0] postop_cycles_q;
  logic [31:0] drain_cycles_q;

  wire dma_cmd_handshake = dma_cmd_valid_o && dma_cmd_ready_i;
  wire dma_rsp_handshake = dma_rsp_valid_i && dma_rsp_ready_o;
  wire fetch_handshake = fetch_valid_o && fetch_ready_i;
  wire decoded_op_handshake = decoded_op_valid_i && decoded_op_ready_o;
  wire decode_error_handshake = decode_error_valid_i && decode_error_ready_o;
  wire dispatch_handshake = dispatch_valid_o && dispatch_ready_i;
  wire engine_rsp_handshake = engine_rsp_valid_i && engine_rsp_ready_o;
  wire commit_rsp_handshake = commit_rsp_valid_i && commit_rsp_ready_o;
  wire runtime_error_handshake = runtime_error_valid_i && runtime_error_ready_o;

  function automatic logic engine_rsp_matches(
    input engine_rsp_t response,
    input op_cmd_t command
  );
    return (response.job_id == command.job_id) &&
           (response.op_tag == command.op_tag) &&
           (response.desc_index == command.desc_index);
  endfunction

  function automatic logic commit_rsp_matches(
    input commit_rsp_t response,
    input op_cmd_t command
  );
    return (response.job_id == command.job_id) &&
           (response.op_tag == command.op_tag) &&
           (response.desc_index == command.desc_index);
  endfunction

  task automatic capture_error(
    input npu_error_e code,
    input logic [6:0] desc_index,
    input npu_ctrl_state_e controller_state,
    input logic [7:0] detail,
    input logic [63:0] address
  );
    begin
      if (error_q.code == NPU_ERR_NONE) begin
        error_q.code             <= code;
        error_q.desc_index       <= desc_index;
        error_q.controller_state <= controller_state;
        error_q.detail           <= detail;
        error_q.address          <= address;
        error_event_payload_q.code             <= code;
        error_event_payload_q.desc_index       <= desc_index;
        error_event_payload_q.controller_state <= controller_state;
        error_event_payload_q.detail           <= detail;
        error_event_payload_q.address          <= address;
        error_event_valid_q      <= 1'b1;
      end
    end
  endtask

  always_comb begin
    dma_cmd_valid_o = 1'b0;
    dma_cmd_o = '0;
    dma_rsp_ready_o = 1'b0;
    fetch_valid_o = 1'b0;
    fetch_job_id_o = job_cfg_q.job_id;
    fetch_desc_index_o = pc_q;
    fetch_desc_bank_o = job_cfg_q.desc_bank;
    fetch_src_role_is_b_o = src_role_is_b_q;
    fetch_desc_count_o = job_cfg_q.desc_count;
    decoded_op_ready_o = 1'b0;
    decode_error_ready_o = 1'b0;
    dispatch_valid_o = 1'b0;
    dispatch_cmd_o = active_cmd_q;
    engine_rsp_ready_o = 1'b0;
    commit_rsp_ready_o = 1'b0;
    runtime_error_ready_o = 1'b0;

    case (state_q)
      CTRL_INPUT_DMA: begin
        dma_cmd_valid_o = !dma_cmd_issued_q;
        dma_cmd_o.job_id = job_cfg_q.job_id;
        dma_cmd_o.kind = DMA_JOB_INPUT;
        dma_cmd_o.address = job_cfg_q.input_addr;
        dma_cmd_o.byte_count = INPUT_BYTE_COUNT;
        dma_rsp_ready_o = dma_cmd_issued_q;
      end

      CTRL_FETCH: begin
        fetch_valid_o = 1'b1;
      end

      CTRL_DECODE: begin
        decoded_op_ready_o = 1'b1;
        decode_error_ready_o = 1'b1;
      end

      CTRL_DISPATCH: begin
        dispatch_valid_o = 1'b1;
      end

      CTRL_RUN: begin
        engine_rsp_ready_o = 1'b1;
        commit_rsp_ready_o = 1'b1;
      end

      CTRL_OUTPUT_DMA: begin
        dma_cmd_valid_o = !dma_cmd_issued_q;
        dma_cmd_o.job_id = job_cfg_q.job_id;
        dma_cmd_o.kind = DMA_JOB_OUTPUT;
        dma_cmd_o.address = job_cfg_q.output_addr;
        dma_cmd_o.byte_count = OUTPUT_BYTE_COUNT;
        dma_rsp_ready_o = dma_cmd_issued_q;
      end

      CTRL_DRAIN: begin
        dma_rsp_ready_o = 1'b1;
        engine_rsp_ready_o = 1'b1;
        commit_rsp_ready_o = 1'b1;
      end

      default: begin
      end
    endcase

    if ((state_q != CTRL_IDLE) && (state_q != CTRL_COMPLETE) &&
        (state_q != CTRL_FATAL)) begin
      runtime_error_ready_o = 1'b1;
    end
  end

  assign busy_o = (state_q != CTRL_IDLE) && (state_q != CTRL_FATAL);
  assign aborting_o = state_q == CTRL_DRAIN;
  assign fatal_o = state_q == CTRL_FATAL;
  assign state_o = state_q;
  assign current_desc_index_o = pc_q;
  assign src_role_is_b_o = src_role_is_b_q;
  assign role_swap_pulse_o = role_swap_pulse_q;
  assign completion_valid_o = completion_valid_q;
  assign completion_error_o = completion_error_q;
  assign error_event_valid_o = error_event_valid_q;
  assign error_event_o = error_event_payload_q;
  assign total_cycles_o = total_cycles_q;
  assign op_cycles_o = op_cycles_q;
  assign stall_cycles_o = stall_cycles_q;
  assign dma_cycles_o = dma_cycles_q;
  assign nfu_cycles_o = nfu_cycles_q;
  assign cim_cycles_o = cim_cycles_q;
  assign postop_cycles_o = postop_cycles_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q <= CTRL_IDLE;
      job_cfg_q <= '0;
      active_cmd_q <= '0;
      error_q <= '0;
      error_event_payload_q <= '0;
      pc_q <= '0;
      src_role_is_b_q <= 1'b0;
      dma_cmd_issued_q <= 1'b0;
      engine_done_seen_q <= 1'b0;
      commit_done_seen_q <= 1'b0;
      completion_valid_q <= 1'b0;
      completion_error_q <= 1'b0;
      error_event_valid_q <= 1'b0;
      role_swap_pulse_q <= 1'b0;
      total_cycles_q <= '0;
      op_cycles_q <= '0;
      stall_cycles_q <= '0;
      dma_cycles_q <= '0;
      nfu_cycles_q <= '0;
      cim_cycles_q <= '0;
      postop_cycles_q <= '0;
      drain_cycles_q <= '0;
    end else begin
      completion_valid_q <= 1'b0;
      error_event_valid_q <= 1'b0;
      role_swap_pulse_q <= 1'b0;

      if ((state_q != CTRL_IDLE) && (state_q != CTRL_COMPLETE) &&
          (state_q != CTRL_FATAL)) begin
        total_cycles_q <= sat_inc32(total_cycles_q);
        if (stall_any_i) begin
          stall_cycles_q <= sat_inc32(stall_cycles_q);
        end
        if (dma_active_i) begin
          dma_cycles_q <= sat_inc32(dma_cycles_q);
        end
        if (nfu_active_i) begin
          nfu_cycles_q <= sat_inc32(nfu_cycles_q);
        end
        if (cim_active_i) begin
          cim_cycles_q <= sat_inc32(cim_cycles_q);
        end
        if (postop_active_i) begin
          postop_cycles_q <= sat_inc32(postop_cycles_q);
        end
      end

      if ((state_q == CTRL_RUN) || (state_q == CTRL_BARRIER)) begin
        op_cycles_q <= sat_inc32(op_cycles_q);
      end

      if (runtime_error_handshake && (state_q != CTRL_DRAIN)) begin
        capture_error(runtime_error_i.code, runtime_error_i.desc_index,
                      runtime_error_i.controller_state, runtime_error_i.detail,
                      runtime_error_i.address);
        state_q <= CTRL_DRAIN;
        drain_cycles_q <= '0;
      end else if (soft_abort_pulse_i && busy_o &&
                   (state_q != CTRL_DRAIN) && (state_q != CTRL_COMPLETE)) begin
        capture_error(NPU_ERR_ABORTED, pc_q, state_q, 8'h00, 64'h0);
        state_q <= CTRL_DRAIN;
        drain_cycles_q <= '0;
      end else if ((state_q != CTRL_IDLE) && (state_q != CTRL_DRAIN) &&
                   (state_q != CTRL_COMPLETE) && (state_q != CTRL_FATAL) &&
                   (job_cfg_q.watchdog_limit != 0) &&
                   (total_cycles_q >= (job_cfg_q.watchdog_limit - 1'b1))) begin
        capture_error(NPU_ERR_WATCHDOG, pc_q, state_q, 8'h00, 64'h0);
        state_q <= CTRL_DRAIN;
        drain_cycles_q <= '0;
      end else begin
        case (state_q)
          CTRL_IDLE: begin
            dma_cmd_issued_q <= 1'b0;
            if (start_pulse_i) begin
              job_cfg_q <= job_cfg_i;
              pc_q <= '0;
              src_role_is_b_q <= 1'b0;
              active_cmd_q <= '0;
              error_q <= '0;
              error_event_payload_q <= '0;
              completion_error_q <= 1'b0;
              total_cycles_q <= '0;
              op_cycles_q <= '0;
              stall_cycles_q <= '0;
              dma_cycles_q <= '0;
              nfu_cycles_q <= '0;
              cim_cycles_q <= '0;
              postop_cycles_q <= '0;
              drain_cycles_q <= '0;
              state_q <= CTRL_INPUT_DMA;
            end
          end

          CTRL_INPUT_DMA: begin
            if (dma_cmd_handshake) begin
              dma_cmd_issued_q <= 1'b1;
            end
            if (dma_rsp_handshake) begin
              dma_cmd_issued_q <= 1'b0;
              if ((dma_rsp_i.job_id != job_cfg_q.job_id) ||
                  (dma_rsp_i.kind != DMA_JOB_INPUT)) begin
                capture_error(NPU_ERR_AXI_PROTOCOL, pc_q, state_q,
                              8'h01, dma_rsp_i.error_address);
                state_q <= CTRL_DRAIN;
              end else if (dma_rsp_i.status != NPU_ERR_NONE) begin
                capture_error(dma_rsp_i.status, pc_q, state_q,
                              dma_rsp_i.detail, dma_rsp_i.error_address);
                state_q <= CTRL_DRAIN;
              end else begin
                state_q <= CTRL_FETCH;
              end
            end
          end

          CTRL_FETCH: begin
            if (fetch_handshake) begin
              state_q <= CTRL_DECODE;
            end
          end

          CTRL_DECODE: begin
            if (decode_error_handshake) begin
              capture_error(decode_error_i.code, decode_error_i.desc_index,
                            decode_error_i.controller_state,
                            decode_error_i.detail, decode_error_i.address);
              state_q <= CTRL_DRAIN;
              drain_cycles_q <= '0;
            end else if (decoded_op_handshake) begin
              active_cmd_q <= decoded_op_i;
              state_q <= CTRL_DISPATCH;
            end
          end

          CTRL_DISPATCH: begin
            if (dispatch_handshake) begin
              engine_done_seen_q <= 1'b0;
              commit_done_seen_q <= active_cmd_q.expected_output_count == 0;
              op_cycles_q <= '0;
              state_q <= CTRL_RUN;
            end
          end

          CTRL_RUN: begin
            if (engine_rsp_handshake &&
                (!engine_rsp_matches(engine_rsp_i, active_cmd_q) ||
                 (engine_rsp_i.status != NPU_ERR_NONE) ||
                 (engine_rsp_i.produced_count !=
                  active_cmd_q.expected_output_count) ||
                 engine_done_seen_q)) begin
              capture_error(
                (!engine_rsp_matches(engine_rsp_i, active_cmd_q) ||
                 engine_done_seen_q) ? NPU_ERR_INTERNAL :
                  ((engine_rsp_i.status != NPU_ERR_NONE) ?
                    engine_rsp_i.status : NPU_ERR_NFU),
                pc_q, state_q,
                engine_rsp_matches(engine_rsp_i, active_cmd_q) ? 8'h10 : 8'he1,
                64'h0
              );
              state_q <= CTRL_DRAIN;
              drain_cycles_q <= '0;
            end else if (commit_rsp_handshake &&
                         (!commit_rsp_matches(commit_rsp_i, active_cmd_q) ||
                          (commit_rsp_i.status != NPU_ERR_NONE) ||
                          (commit_rsp_i.committed_count !=
                           active_cmd_q.expected_output_count) ||
                          commit_done_seen_q ||
                          (active_cmd_q.expected_output_count == 0))) begin
              capture_error(
                (!commit_rsp_matches(commit_rsp_i, active_cmd_q) ||
                 commit_done_seen_q ||
                 (active_cmd_q.expected_output_count == 0)) ?
                  NPU_ERR_POSTOP :
                  ((commit_rsp_i.status != NPU_ERR_NONE) ?
                    commit_rsp_i.status : NPU_ERR_POSTOP),
                pc_q, state_q, 8'he2, 64'h0
              );
              state_q <= CTRL_DRAIN;
              drain_cycles_q <= '0;
            end else begin
              if (engine_rsp_handshake) begin
                engine_done_seen_q <= 1'b1;
              end
              if (commit_rsp_handshake) begin
                commit_done_seen_q <= 1'b1;
              end

              if ((engine_done_seen_q || engine_rsp_handshake) &&
                  (commit_done_seen_q || commit_rsp_handshake)) begin
                if (active_cmd_q.desc.phase_barrier) begin
                  state_q <= CTRL_BARRIER;
                end else if (active_cmd_q.desc.last) begin
                  dma_cmd_issued_q <= 1'b0;
                  state_q <= CTRL_OUTPUT_DMA;
                end else begin
                  pc_q <= pc_q + 1'b1;
                  state_q <= CTRL_FETCH;
                end
              end
            end
          end

          CTRL_BARRIER: begin
            if (barrier_ok_i) begin
              if (active_cmd_q.desc.swap_on_done) begin
                src_role_is_b_q <= ~src_role_is_b_q;
                role_swap_pulse_q <= 1'b1;
              end
              if (active_cmd_q.desc.last) begin
                dma_cmd_issued_q <= 1'b0;
                state_q <= CTRL_OUTPUT_DMA;
              end else begin
                pc_q <= pc_q + 1'b1;
                state_q <= CTRL_FETCH;
              end
            end
          end

          CTRL_OUTPUT_DMA: begin
            if (dma_cmd_handshake) begin
              dma_cmd_issued_q <= 1'b1;
            end
            if (dma_rsp_handshake) begin
              dma_cmd_issued_q <= 1'b0;
              if ((dma_rsp_i.job_id != job_cfg_q.job_id) ||
                  (dma_rsp_i.kind != DMA_JOB_OUTPUT)) begin
                capture_error(NPU_ERR_AXI_PROTOCOL, pc_q, state_q,
                              8'h02, dma_rsp_i.error_address);
                state_q <= CTRL_DRAIN;
              end else if (dma_rsp_i.status != NPU_ERR_NONE) begin
                capture_error(dma_rsp_i.status, pc_q, state_q,
                              dma_rsp_i.detail, dma_rsp_i.error_address);
                state_q <= CTRL_DRAIN;
              end else begin
                completion_valid_q <= 1'b1;
                completion_error_q <= 1'b0;
                state_q <= CTRL_COMPLETE;
              end
            end
          end

          CTRL_DRAIN: begin
            drain_cycles_q <= sat_inc32(drain_cycles_q);
            if (drain_ok_i) begin
              completion_valid_q <= 1'b1;
              completion_error_q <= 1'b1;
              state_q <= CTRL_COMPLETE;
            end else if ((job_cfg_q.drain_limit != 0) &&
                         (drain_cycles_q >= (job_cfg_q.drain_limit - 1'b1))) begin
              if (error_q.code == NPU_ERR_NONE) begin
                capture_error(NPU_ERR_DRAIN_TIMEOUT, pc_q, CTRL_FATAL,
                              8'h00, 64'h0);
              end else begin
                error_q.detail <= 8'h00;
                error_event_payload_q.code <= NPU_ERR_DRAIN_TIMEOUT;
                error_event_payload_q.desc_index <= pc_q;
                error_event_payload_q.controller_state <= CTRL_FATAL;
                error_event_payload_q.detail <= 8'h00;
                error_event_payload_q.address <= error_q.address;
                error_event_valid_q <= 1'b1;
              end
              completion_valid_q <= 1'b1;
              completion_error_q <= 1'b1;
              state_q <= CTRL_FATAL;
            end
          end

          CTRL_COMPLETE: begin
            state_q <= CTRL_IDLE;
          end

          CTRL_FATAL: begin
            state_q <= CTRL_FATAL;
          end

          default: begin
            capture_error(NPU_ERR_INTERNAL, pc_q, state_q, 8'hff, 64'h0);
            state_q <= CTRL_DRAIN;
            drain_cycles_q <= '0;
          end
        endcase
      end
    end
  end

endmodule
