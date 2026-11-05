// SOC_CHANGE BEGIN F023_B001 | source lines 1-385 | annotated lines 3-387 | base insertion anchor after line 0
// SOC_CHANGE NOTE F023_B001 | Snapshot task commands and completion identities while leaving execution to the backend.
`timescale 1ns/1ps
// SoC task command mailbox. External execution owns all algorithm progress.
// 单任务命令快照、序号完成记录与排空边界；不实现计算控制算法。
module soc_task_mailbox #(
  parameter bit NPU_AUDIO_TASK_ENABLE = 1'b0
) (
  input logic clk_i,
  input logic rst_ni,
  input logic cfg_valid_i,
  input logic cfg_write_i,
  input logic [7:0] cfg_addr_i,
  input logic [31:0] cfg_wdata_i,
  input logic [3:0] cfg_be_i,
  output logic cfg_ready_o,
  output logic [31:0] cfg_rdata_o,
  output logic cfg_error_o,
  input logic backend_ready_i,
  input logic [2:0] backend_cap_i,
  input logic backend_audio_ready_i,
  input logic [31:0] backend_audio_cap_i,
  input logic [15:0] supported_resources_i,
  input logic [15:0] offered_resources_i,
  input logic [31:0] model_generation_i,
  input logic drain_done_i,
  input logic resources_released_i,
  input logic external_fault_i,
  input logic [63:0] external_fault_addr_i,
  input logic quiesce_req_i,
  output logic quiesce_ack_o,
  output logic task_active_o,
  output logic config_protect_o,
  output logic irq_o,
  output logic task_valid_o,
  input logic task_ready_i,
  output logic [31:0] task_seq_o,
  output logic [31:0] task_id_o,
  output logic [63:0] task_input_addr_o,
  output logic [63:0] task_output_addr_o,
  output logic [31:0] task_input_bytes_o,
  output logic [31:0] task_output_capacity_o,
  output logic [31:0] task_resource_mask_o,
  output logic [31:0] task_flags_o,
  output logic [31:0] task_generation_o,
  output logic task_audio_valid_o,
  output logic [63:0] task_audio_desc_addr_o,
  output logic [31:0] task_audio_desc_bytes_o,
  output logic abort_req_o,
  input logic abort_ack_i,
  input logic result_valid_i,
  output logic result_ready_o,
  input logic [31:0] result_seq_i,
  input logic [31:0] result_id_i,
  input logic [31:0] result_error_i,
  input logic [31:0] result_bytes_i,
  input logic [63:0] result_fault_addr_i
);
  localparam logic [31:0] ERR_BAD_MODE = 1;
  localparam logic [31:0] ERR_BUSY = 2;
  localparam logic [31:0] ERR_RESULT_UNREAD = 3;
  localparam logic [31:0] ERR_BAD_LENGTH = 4;
  localparam logic [31:0] ERR_BAD_ADDRESS = 5;
  localparam logic [31:0] ERR_BAD_RESOURCE = 6;
  localparam logic [31:0] ERR_BACKEND_NOT_READY = 7;
  localparam logic [31:0] ERR_ABORTED = 12;
  localparam logic [31:0] ERR_PROTOCOL = 14;
  localparam logic [31:0] ERR_QUIESCE = 15;
  localparam logic [31:0] ERR_SOC_FAULT = 16;

  logic mode_q, active_q, completion_q, task_pending_q, dispatched_q;
  logic candidate_q, abort_q, abort_seen_q;
  logic fatal_q;
  logic [63:0] fatal_addr_q;
  logic [63:0] input_addr_q, output_addr_q;
  logic [31:0] input_bytes_q, capacity_q, id_q, resource_q, flags_q;
  logic [31:0] seq_q, snapshot_id_q, generation_q;
  logic [63:0] snapshot_input_q, snapshot_output_q;
  logic [31:0] snapshot_bytes_q, snapshot_capacity_q;
  logic [31:0] snapshot_resource_q, snapshot_flags_q;
  // Audio staging is distinct from the existing task enable MODE register.
  logic audio_mode_q, snapshot_audio_q;
  logic [63:0] audio_desc_addr_q, snapshot_audio_desc_q;
  logic [31:0] audio_desc_bytes_q, snapshot_audio_bytes_q;
  logic [31:0] complete_seq_q, complete_id_q, complete_bytes_q, complete_error_q;
  logic [63:0] complete_fault_q;
  logic [31:0] candidate_error_q, candidate_bytes_q;
  logic [63:0] candidate_fault_q;
  logic [31:0] submit_q, ack_seq_q;
  logic [1:0] irq_enable_q, irq_status_q;
  logic mapped_c, writable_c, parameters_c, start_attempt_c;
  logic [31:0] reject_c;
  logic [64:0] input_end_c, capacity_end_c, output_end_c;
  logic input_range_c, output_range_c, overlap_c;
  logic [64:0] audio_desc_end_c;
  logic audio_desc_range_c, audio_desc_overlap_c;
  logic dispatch_c, publish_c, write_commit_c, result_match_c;
  logic resource_valid_c;
  logic [31:0] expected_result_bytes_c;

  // Every allowed physical interval is checked independently: no holes are assumed.
  function automatic logic l2_range(input logic [63:0] base, input logic [64:0] last);
    l2_range = ((base >= 64'h1c000000) && (last <= 65'h1c008000)) ||
               ((base >= 64'h1c008000) && (last <= 65'h1c010000)) ||
               ((base >= 64'h1c010000) && (last <= 65'h1c090000));
  endfunction

  assign input_end_c = {1'b0, input_addr_q} + {33'b0, input_bytes_q};
  assign capacity_end_c = {1'b0, output_addr_q} + {33'b0, capacity_q};
  assign output_end_c = {1'b0, output_addr_q} + 65'd16;
  assign input_range_c = l2_range(input_addr_q, input_end_c);
  assign output_range_c = l2_range(output_addr_q, capacity_end_c);
  assign overlap_c = ({1'b0, input_addr_q} < output_end_c) &&
                     ({1'b0, output_addr_q} < input_end_c);
  assign audio_desc_end_c = {1'b0, audio_desc_addr_q} + {33'b0, audio_desc_bytes_q};
  assign audio_desc_range_c = l2_range(audio_desc_addr_q, audio_desc_end_c);
  // B overlap uses its actual 16-byte result, not the larger available capacity.
  assign audio_desc_overlap_c = (({1'b0, audio_desc_addr_q} < input_end_c) &&
      ({1'b0, input_addr_q} < audio_desc_end_c)) ||
      (({1'b0, audio_desc_addr_q} < output_end_c) &&
      ({1'b0, output_addr_q} < audio_desc_end_c));
  assign cfg_ready_o = 1'b1;
  assign task_valid_o = task_pending_q && !abort_q && !quiesce_req_i && !external_fault_i;
  assign dispatch_c = task_valid_o && task_ready_i;
  assign task_seq_o = seq_q;
  assign task_id_o = snapshot_id_q;
  assign task_input_addr_o = snapshot_input_q;
  assign task_output_addr_o = snapshot_output_q;
  assign task_input_bytes_o = snapshot_bytes_q;
  assign task_output_capacity_o = snapshot_capacity_q;
  assign task_resource_mask_o = snapshot_resource_q;
  assign task_flags_o = snapshot_flags_q;
  assign task_generation_o = generation_q;
  assign task_audio_valid_o = NPU_AUDIO_TASK_ENABLE && snapshot_audio_q;
  assign task_audio_desc_addr_o = (NPU_AUDIO_TASK_ENABLE && snapshot_audio_q) ? snapshot_audio_desc_q : 64'b0;
  assign task_audio_desc_bytes_o = (NPU_AUDIO_TASK_ENABLE && snapshot_audio_q) ? snapshot_audio_bytes_q : 32'b0;
  assign task_active_o = active_q;
  assign config_protect_o = active_q;
  assign quiesce_ack_o = !active_q && !task_pending_q && drain_done_i && resources_released_i;
  assign abort_req_o = active_q && abort_q && dispatched_q && !abort_seen_q;
  // Accept stale results to prevent a foreign response from deadlocking its producer.
  // Such a response is diagnosed and cannot complete the current task.
  assign result_ready_o = !candidate_q;
  assign result_match_c = active_q && (dispatched_q || dispatch_c) &&
                          (result_seq_i == seq_q) && (result_id_i == snapshot_id_q);
  assign publish_c = candidate_q && active_q && drain_done_i && resources_released_i;
  assign irq_o = |(irq_status_q & irq_enable_q);
  assign resource_valid_c = (resource_q[31:16] == 0) &&
                           ((resource_q[15:0] & ~supported_resources_i) == 0) &&
                           ((resource_q[15:0] & ~offered_resources_i) == 0) &&
                           ((resource_q == 0) || backend_cap_i[2]);
  // STR1 records are published through the ring; its mailbox completion has no payload.
  assign expected_result_bytes_c =
      (snapshot_flags_q == kws_soc_pkg::TASK_FLAG_STREAM) ? 32'd0 : 32'd16;
  assign start_attempt_c = cfg_valid_i && cfg_write_i && (cfg_addr_i == 8'h0c) &&
                           (cfg_be_i == 4'hf) && (cfg_wdata_i == 32'd1);
  assign write_commit_c = cfg_valid_i && cfg_write_i && !cfg_error_o && (cfg_be_i == 4'hf);

  // Validation is performed before any snapshot or execution side effect.
  always_comb begin
    reject_c = 0;
    if (!mode_q) reject_c = ERR_BAD_MODE;
    else if (active_q) reject_c = ERR_BUSY;
    else if (completion_q) reject_c = ERR_RESULT_UNREAD;
    else if (external_fault_i) reject_c = ERR_SOC_FAULT;
    else if (quiesce_req_i || !drain_done_i || !resources_released_i) reject_c = ERR_QUIESCE;
    else if (flags_q == kws_soc_pkg::TASK_FLAG_STREAM) begin
      // STR1 has its own readiness and descriptor contract. Finite A/B DMA is unused.
      if (!NPU_AUDIO_TASK_ENABLE || !audio_mode_q) reject_c = ERR_BAD_RESOURCE;
      else if (!backend_audio_ready_i ||
               ((backend_audio_cap_i & kws_soc_pkg::AUDIO_CAP_STREAM) == 0))
        reject_c = ERR_BACKEND_NOT_READY;
      else if ((input_bytes_q != 0) || (capacity_q != 0) ||
               (audio_desc_bytes_q != kws_soc_pkg::DESC_BYTES)) reject_c = ERR_BAD_LENGTH;
      else if (!resource_valid_c || (resource_q != kws_soc_pkg::I2S_RESOURCE_MASK))
        reject_c = ERR_BAD_RESOURCE;
      else if ((input_addr_q != 0) || (output_addr_q != 0) ||
               (audio_desc_addr_q[63:32] != 0) || (audio_desc_addr_q[3:0] != 0) ||
               audio_desc_end_c[64] || !audio_desc_range_c ||
               ({1'b0, audio_desc_addr_q[11:0]} + {1'b0, audio_desc_bytes_q[11:0]} > 13'd4096))
        reject_c = ERR_BAD_ADDRESS;
    end
    else if (!backend_cap_i[0] || !backend_ready_i) reject_c = ERR_BACKEND_NOT_READY;
    else if ((input_bytes_q != 32'd4040) || (capacity_q < 32'd16)) reject_c = ERR_BAD_LENGTH;
    else if ((flags_q != 0) || !resource_valid_c) reject_c = ERR_BAD_RESOURCE;
    else if ((input_addr_q[63:32] != 0) || (output_addr_q[63:32] != 0) ||
             (input_addr_q[2:0] != 0) || (output_addr_q[2:0] != 0) ||
             input_end_c[64] || capacity_end_c[64] || !input_range_c || !output_range_c || overlap_c)
      reject_c = ERR_BAD_ADDRESS;
    else if (NPU_AUDIO_TASK_ENABLE && !audio_mode_q &&
             ((audio_desc_addr_q != 0) || (audio_desc_bytes_q != 0))) reject_c = ERR_BAD_ADDRESS;
    else if (NPU_AUDIO_TASK_ENABLE && audio_mode_q) begin
      if (!backend_audio_ready_i || !backend_audio_cap_i[0]) reject_c = ERR_BACKEND_NOT_READY;
      else if ((resource_q[15:0] & 16'h0011) != 16'h0011) reject_c = ERR_BAD_RESOURCE;
      else if (audio_desc_bytes_q != 32'd128) reject_c = ERR_BAD_LENGTH;
      else if ((audio_desc_addr_q[63:32] != 0) || (audio_desc_addr_q[3:0] != 0) ||
               audio_desc_end_c[64] || !audio_desc_range_c || audio_desc_overlap_c)
        reject_c = ERR_BAD_ADDRESS;
    end
  end

  // Offsets are relative to management-page TASK window 0x800.
  always_comb begin
    mapped_c = 1'b1;
    writable_c = 1'b0;
    parameters_c = 1'b0;
    cfg_rdata_o = 0;
    case (cfg_addr_i)
      8'h00: cfg_rdata_o = kws_soc_pkg::STR1_SESSION_ABI_VERSION;
      8'h04: cfg_rdata_o = {29'b0, backend_cap_i[2] && (supported_resources_i != 0),
                          1'b0, backend_cap_i[0]};
      8'h08: begin cfg_rdata_o = {31'b0, mode_q}; writable_c = 1'b1; end
      8'h0c: writable_c = 1'b1;
      8'h10: begin cfg_rdata_o = input_addr_q[31:0]; writable_c = 1'b1; parameters_c = 1'b1; end
      8'h14: begin cfg_rdata_o = input_addr_q[63:32]; writable_c = 1'b1; parameters_c = 1'b1; end
      8'h18: begin cfg_rdata_o = output_addr_q[31:0]; writable_c = 1'b1; parameters_c = 1'b1; end
      8'h1c: begin cfg_rdata_o = output_addr_q[63:32]; writable_c = 1'b1; parameters_c = 1'b1; end
      8'h20: begin cfg_rdata_o = input_bytes_q; writable_c = 1'b1; parameters_c = 1'b1; end
      8'h24: begin cfg_rdata_o = capacity_q; writable_c = 1'b1; parameters_c = 1'b1; end
      8'h28: begin cfg_rdata_o = id_q; writable_c = 1'b1; parameters_c = 1'b1; end
      8'h2c: begin cfg_rdata_o = resource_q; writable_c = 1'b1; parameters_c = 1'b1; end
      8'h30: begin cfg_rdata_o = flags_q; writable_c = 1'b1; parameters_c = 1'b1; end
      8'h34: cfg_rdata_o = {28'b0, active_q && (candidate_q || abort_q),
                          completion_q && (complete_error_q != 0), completion_q, active_q};
      8'h38: cfg_rdata_o = seq_q;
      8'h3c: cfg_rdata_o = complete_seq_q;
      8'h40: cfg_rdata_o = complete_id_q;
      8'h44: cfg_rdata_o = complete_bytes_q;
      8'h48: cfg_rdata_o = complete_error_q;
      8'h4c: cfg_rdata_o = complete_fault_q[31:0];
      8'h50: cfg_rdata_o = complete_fault_q[63:32];
      8'h54: begin cfg_rdata_o = {30'b0, irq_enable_q}; writable_c = 1'b1; end
      8'h58: begin cfg_rdata_o = {30'b0, irq_status_q}; writable_c = 1'b1; end
      8'h5c: cfg_rdata_o = submit_q;
      8'h60: begin cfg_rdata_o = ack_seq_q; writable_c = 1'b1; end
      8'h64: cfg_rdata_o = {26'b0, quiesce_req_i, backend_ready_i, abort_seen_q,
                          candidate_q, task_pending_q, dispatched_q} |
                          ((NPU_AUDIO_TASK_ENABLE && backend_audio_ready_i) ?
                           kws_soc_pkg::MB_DIAG_AUDIO_READY : 32'b0);
      8'h68: begin
        mapped_c = NPU_AUDIO_TASK_ENABLE; cfg_rdata_o = audio_desc_addr_q[31:0];
        writable_c = 1'b1; parameters_c = 1'b1;
      end
      8'h6c: begin
        mapped_c = NPU_AUDIO_TASK_ENABLE; cfg_rdata_o = audio_desc_addr_q[63:32];
        writable_c = 1'b1; parameters_c = 1'b1;
      end
      8'h70: begin
        mapped_c = NPU_AUDIO_TASK_ENABLE; cfg_rdata_o = audio_desc_bytes_q;
        writable_c = 1'b1; parameters_c = 1'b1;
      end
      8'h74: begin
        mapped_c = NPU_AUDIO_TASK_ENABLE;
        cfg_rdata_o = NPU_AUDIO_TASK_ENABLE ? {30'b0, backend_audio_cap_i[1:0]} : 32'b0;
      end
      8'h78: begin
        mapped_c = NPU_AUDIO_TASK_ENABLE; cfg_rdata_o = {31'b0, audio_mode_q};
        writable_c = 1'b1; parameters_c = 1'b1;
      end
      8'h7c: begin
        mapped_c = NPU_AUDIO_TASK_ENABLE;
        cfg_rdata_o = NPU_AUDIO_TASK_ENABLE ? kws_soc_pkg::STR1_SESSION_ABI_VERSION : 32'b0;
      end
      default: mapped_c = 1'b0;
    endcase
    cfg_error_o = cfg_valid_i && (!mapped_c || (cfg_addr_i[1:0] != 0));
    if (cfg_valid_i && cfg_write_i && (cfg_be_i != 0)) begin
      if (!writable_c || (cfg_be_i != 4'hf)) cfg_error_o = 1'b1;
      if (parameters_c && (active_q || completion_q)) cfg_error_o = 1'b1;
      case (cfg_addr_i)
        8'h08: if ((cfg_wdata_i > 1) || active_q || completion_q || !drain_done_i ||
                    !resources_released_i || quiesce_req_i) cfg_error_o = 1'b1;
        8'h0c: begin
          case (cfg_wdata_i)
            32'd0: ;
            32'd1: if (reject_c != 0) cfg_error_o = 1'b1;
            32'd2: if (!active_q) cfg_error_o = 1'b1;
            32'd4: if (!completion_q || (ack_seq_q != complete_seq_q)) cfg_error_o = 1'b1;
            default: cfg_error_o = 1'b1;
          endcase
        end
        8'h54, 8'h58: if (cfg_wdata_i[31:2] != 0) cfg_error_o = 1'b1;
        8'h78: if (cfg_wdata_i > 1) cfg_error_o = 1'b1;
        default: ;
      endcase
    end
  end

  // One synchronous SoC domain, asynchronous active-low assertion.
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      mode_q <= 0; active_q <= 0; completion_q <= 0; task_pending_q <= 0;
      dispatched_q <= 0; candidate_q <= 0; abort_q <= 0; abort_seen_q <= 0;
      fatal_q <= 0; fatal_addr_q <= 0;
      input_addr_q <= 0; output_addr_q <= 0; input_bytes_q <= 0; capacity_q <= 0;
      id_q <= 0; resource_q <= 0; flags_q <= 0; seq_q <= 0;
      snapshot_id_q <= 0; generation_q <= 0; snapshot_input_q <= 0; snapshot_output_q <= 0;
      snapshot_bytes_q <= 0; snapshot_capacity_q <= 0; snapshot_resource_q <= 0; snapshot_flags_q <= 0;
      audio_mode_q <= 0; audio_desc_addr_q <= 0; audio_desc_bytes_q <= 0;
      snapshot_audio_q <= 0; snapshot_audio_desc_q <= 0; snapshot_audio_bytes_q <= 0;
      complete_seq_q <= 0; complete_id_q <= 0; complete_bytes_q <= 0; complete_error_q <= 0;
      complete_fault_q <= 0; candidate_error_q <= 0; candidate_bytes_q <= 0; candidate_fault_q <= 0;
      submit_q <= 0; ack_seq_q <= 0; irq_enable_q <= 0; irq_status_q <= 0;
    end else begin
      if (write_commit_c) begin
        case (cfg_addr_i)
          8'h08: mode_q <= cfg_wdata_i[0];
          8'h10: input_addr_q[31:0] <= cfg_wdata_i;
          8'h14: input_addr_q[63:32] <= cfg_wdata_i;
          8'h18: output_addr_q[31:0] <= cfg_wdata_i;
          8'h1c: output_addr_q[63:32] <= cfg_wdata_i;
          8'h20: input_bytes_q <= cfg_wdata_i;
          8'h24: capacity_q <= cfg_wdata_i;
          8'h28: id_q <= cfg_wdata_i;
          8'h2c: resource_q <= cfg_wdata_i;
          8'h30: flags_q <= cfg_wdata_i;
          8'h68: audio_desc_addr_q[31:0] <= cfg_wdata_i;
          8'h6c: audio_desc_addr_q[63:32] <= cfg_wdata_i;
          8'h70: audio_desc_bytes_q <= cfg_wdata_i;
          8'h78: audio_mode_q <= cfg_wdata_i[0];
          8'h54: irq_enable_q <= cfg_wdata_i[1:0];
          8'h58: irq_status_q <= irq_status_q & ~cfg_wdata_i[1:0];
          8'h60: ack_seq_q <= cfg_wdata_i;
          8'h0c: begin
            if (cfg_wdata_i == 32'd1) begin
              active_q <= 1; task_pending_q <= 1; dispatched_q <= 0; candidate_q <= 0;
              abort_q <= 0; abort_seen_q <= 0; seq_q <= seq_q + 32'd1;
              fatal_q <= 0; fatal_addr_q <= 0;
              snapshot_id_q <= id_q; generation_q <= model_generation_i;
              snapshot_input_q <= input_addr_q; snapshot_output_q <= output_addr_q;
              snapshot_bytes_q <= input_bytes_q; snapshot_capacity_q <= capacity_q;
              snapshot_resource_q <= resource_q; snapshot_flags_q <= flags_q;
              snapshot_audio_q <= NPU_AUDIO_TASK_ENABLE && audio_mode_q;
              snapshot_audio_desc_q <= audio_desc_addr_q; snapshot_audio_bytes_q <= audio_desc_bytes_q;
            end else if (cfg_wdata_i == 32'd2) begin
              abort_q <= 1;
              if (!dispatched_q && !dispatch_c) begin
                task_pending_q <= 0; candidate_q <= 1;
                candidate_error_q <= ERR_ABORTED; candidate_bytes_q <= 0; candidate_fault_q <= 0;
              end
            end else if (cfg_wdata_i == 32'd4) completion_q <= 0;
          end
          default: ;
        endcase
      end
      if (start_attempt_c) begin
        if (reject_c == 0) submit_q <= 32'd1;
        else submit_q <= {reject_c[15:0], 14'b0, 2'b10};
      end
      if (dispatch_c) begin task_pending_q <= 0; dispatched_q <= 1; end
      if (abort_req_o && abort_ack_i) abort_seen_q <= 1;
      // Lifecycle quiesce is a stop request, including a task not yet dispatched.
      if (quiesce_req_i && active_q) begin
        abort_q <= 1;
        if (!dispatched_q && !dispatch_c) begin
          task_pending_q <= 0; candidate_q <= 1;
          candidate_error_q <= ERR_ABORTED; candidate_bytes_q <= 0; candidate_fault_q <= 0;
        end
      end
      // Fatal SoC faults cannot be converted into success by a backend response.
      if (external_fault_i && active_q) begin
        fatal_q <= 1; abort_q <= 1;
        if (!fatal_q) fatal_addr_q <= external_fault_addr_i;
        if (!dispatched_q && !dispatch_c) begin
          task_pending_q <= 0; candidate_q <= 1;
          candidate_error_q <= ERR_SOC_FAULT; candidate_bytes_q <= 0;
          candidate_fault_q <= external_fault_addr_i;
        end
      end
      if (result_valid_i && result_ready_o) begin
        if (result_match_c) begin
          candidate_q <= 1;
          candidate_fault_q <= fatal_q ? fatal_addr_q :
                               (external_fault_i ? external_fault_addr_i : result_fault_addr_i);
          if (fatal_q || external_fault_i) begin
            candidate_error_q <= ERR_SOC_FAULT; candidate_bytes_q <= 0;
          end else if (abort_q || quiesce_req_i ||
              (write_commit_c && (cfg_addr_i == 8'h0c) && (cfg_wdata_i == 32'd2))) begin
            candidate_error_q <= ERR_ABORTED; candidate_bytes_q <= 0;
          end else if ((result_error_i == 0) && (result_bytes_i != expected_result_bytes_c)) begin
            candidate_error_q <= ERR_PROTOCOL; candidate_bytes_q <= 0;
          end else begin
            candidate_error_q <= result_error_i;
            candidate_bytes_q <= (result_error_i == 0) ? result_bytes_i : 32'd0;
          end
          if ((result_error_i != 0) || (result_bytes_i != expected_result_bytes_c)) irq_status_q[1] <= 1;
        end else irq_status_q[1] <= 1;
      end
      if (external_fault_i) irq_status_q[1] <= 1;
      // A result is consumed before waiting for drain, allowing the producer to retire.
      if (publish_c) begin
        complete_seq_q <= seq_q; complete_id_q <= snapshot_id_q;
        if (fatal_q || external_fault_i) begin
          complete_error_q <= ERR_SOC_FAULT; complete_bytes_q <= 0;
        end else if (abort_q || quiesce_req_i ||
            (write_commit_c && (cfg_addr_i == 8'h0c) && (cfg_wdata_i == 32'd2))) begin
          complete_error_q <= ERR_ABORTED; complete_bytes_q <= 0;
        end else begin
          complete_error_q <= candidate_error_q; complete_bytes_q <= candidate_bytes_q;
        end
        complete_fault_q <= fatal_q ? fatal_addr_q :
                            (external_fault_i ? external_fault_addr_i : candidate_fault_q);
        completion_q <= 1; active_q <= 0;
        candidate_q <= 0; task_pending_q <= 0; dispatched_q <= 0;
        abort_q <= 0; abort_seen_q <= 0; irq_status_q[0] <= 1;
        if ((candidate_error_q != 0) || fatal_q || external_fault_i || abort_q || quiesce_req_i ||
            (write_commit_c && (cfg_addr_i == 8'h0c) && (cfg_wdata_i == 32'd2))) irq_status_q[1] <= 1;
      end
    end
  end
endmodule
// SOC_CHANGE END F023_B001 | annotated lines 3-387
