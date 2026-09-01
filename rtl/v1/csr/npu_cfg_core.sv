`timescale 1ns/1ps

// Protocol-neutral architectural configuration core.
//
// Addresses 0x000-0x0ff are the job/status CSR block.  The descriptor store
// owns 0x100-0xdff and is reached through a second neutral request/response
// channel.  AXI-Lite/APB timing is intentionally absent from this module.
module npu_cfg_core #(
  parameter int unsigned ADDR_W = 12
) (
  input  logic                              clk_i,
  input  logic                              rst_ni,

  input  logic                              cfg_req_valid_i,
  output logic                              cfg_req_ready_o,
  input  logic                              cfg_req_write_i,
  input  logic [ADDR_W-1:0]                 cfg_req_addr_i,
  input  logic [31:0]                       cfg_req_wdata_i,
  input  logic [3:0]                        cfg_req_wstrb_i,
  output logic                              cfg_rsp_valid_o,
  input  logic                              cfg_rsp_ready_i,
  output logic [31:0]                       cfg_rsp_rdata_o,
  output logic                              cfg_rsp_error_o,

  output logic                              desc_cfg_req_valid_o,
  input  logic                              desc_cfg_req_ready_i,
  output logic                              desc_cfg_req_write_o,
  output logic [ADDR_W-1:0]                 desc_cfg_req_addr_o,
  output logic [31:0]                       desc_cfg_req_wdata_o,
  output logic [3:0]                        desc_cfg_req_wstrb_o,
  input  logic                              desc_cfg_rsp_valid_i,
  output logic                              desc_cfg_rsp_ready_o,
  input  logic [31:0]                       desc_cfg_rsp_rdata_i,
  input  logic                              desc_cfg_rsp_error_i,

  input  logic                              model_valid_i,
  input  logic [31:0]                       model_id_i,
  input  logic [7:0]                        model_profile_i,
  input  logic                              active_program_valid_i,
  input  logic                              active_program_compatible_i,
  input  logic                              active_desc_bank_i,
  input  logic [6:0]                        active_desc_count_i,
  input  logic [31:0]                       active_generation_i,
  input  logic [31:0]                       active_program_id_i,

  input  logic                              busy_i,
  input  logic                              aborting_i,
  input  logic                              fatal_i,
  input  logic                              completion_valid_i,
  input  logic                              completion_error_i,
  input  logic                              error_event_valid_i,
  input  kws_npu_pkg::npu_error_event_t     error_event_i,

  input  logic [31:0]                       total_cycles_i,
  input  logic [31:0]                       op_cycles_i,
  input  logic [31:0]                       stall_cycles_i,
  input  logic [6:0]                        desc_index_i,
  input  logic [31:0]                       dma_cycles_i,
  input  logic [31:0]                       nfu_cycles_i,
  input  logic [31:0]                       cim_cycles_i,
  input  logic [31:0]                       postop_cycles_i,
  input  logic [31:0]                       debug_status_i,

  output logic                              start_pulse_o,
  output logic                              abort_pulse_o,
  output logic                              status_clear_pulse_o,
  output kws_npu_pkg::job_cfg_t             job_cfg_o,
  output logic                              irq_o,
  output logic                              irq_enable_o,
  output logic                              irq_pending_o,
  output logic [1:0]                        debug_ctrl_o,
  output logic                              done_sticky_o,
  output logic                              error_sticky_o,
  output kws_npu_pkg::npu_error_event_t     error_event_sticky_o
);
  import kws_npu_pkg::*;

  localparam logic [7:0] REG_VERSION          = 8'h00;
  localparam logic [7:0] REG_CONTROL          = 8'h04;
  localparam logic [7:0] REG_STATUS           = 8'h08;
  localparam logic [7:0] REG_ERROR_STATUS     = 8'h0c;
  localparam logic [7:0] REG_IRQ_ENABLE       = 8'h10;
  localparam logic [7:0] REG_IRQ_STATUS       = 8'h14;
  localparam logic [7:0] REG_INPUT_ADDR_LO    = 8'h18;
  localparam logic [7:0] REG_INPUT_ADDR_HI    = 8'h1c;
  localparam logic [7:0] REG_OUTPUT_ADDR_LO   = 8'h20;
  localparam logic [7:0] REG_OUTPUT_ADDR_HI   = 8'h24;
  localparam logic [7:0] REG_JOB_ID           = 8'h28;
  localparam logic [7:0] REG_WATCHDOG_LIMIT   = 8'h2c;
  localparam logic [7:0] REG_DRAIN_LIMIT      = 8'h30;
  localparam logic [7:0] REG_MODEL_ID         = 8'h34;
  localparam logic [7:0] REG_MODEL_INFO       = 8'h38;
  localparam logic [7:0] REG_TOTAL_CYCLES     = 8'h3c;
  localparam logic [7:0] REG_OP_CYCLES        = 8'h40;
  localparam logic [7:0] REG_STALL_CYCLES     = 8'h44;
  localparam logic [7:0] REG_DESC_INDEX       = 8'h48;
  localparam logic [7:0] REG_DMA_CYCLES       = 8'h4c;
  localparam logic [7:0] REG_NFU_CYCLES       = 8'h50;
  localparam logic [7:0] REG_CIM_CYCLES       = 8'h54;
  localparam logic [7:0] REG_POSTOP_CYCLES    = 8'h58;
  localparam logic [7:0] REG_ERROR_ADDR_LO    = 8'h5c;
  localparam logic [7:0] REG_ERROR_ADDR_HI    = 8'h60;
  localparam logic [7:0] REG_DEBUG_CTRL       = 8'h64;
  localparam logic [7:0] REG_DEBUG_STATUS     = 8'h68;

  typedef enum logic [1:0] {
    CFG_IDLE,
    CFG_LOCAL_RSP,
    CFG_DESC_RSP
  } cfg_state_e;

  cfg_state_e state_q;
  logic [31:0] local_rsp_rdata_q;
  logic        local_rsp_error_q;

  logic [63:0] input_addr_shadow_q;
  logic [63:0] output_addr_shadow_q;
  logic [15:0] job_id_shadow_q;
  logic [31:0] watchdog_limit_shadow_q;
  logic [31:0] drain_limit_shadow_q;
  logic        irq_enable_q;
  logic        irq_pending_q;
  logic [1:0]  debug_ctrl_q;
  npu_error_event_t error_event_q;

  logic        request_is_desc_c;
  logic        local_addr_aligned_c;
  logic        local_addr_mapped_c;
  logic        local_addr_writable_c;
  logic        local_write_is_job_config_c;
  logic [31:0] strobed_wdata_c;
  logic        write_payload_legal_c;
  logic        start_requested_c;
  logic        start_eligible_c;
  logic        local_request_error_c;
  logic [31:0] local_read_data_c;
  logic        local_handshake;
  logic        start_accepted;
  logic        status_clear_accepted;
  logic        irq_w1c_accepted;

  initial begin
    if (ADDR_W < 12) begin
      $fatal(1, "npu_cfg_core requires at least a 4-KiB (12-bit) aperture");
    end
  end

  function automatic logic [31:0] merge_wstrb(
    input logic [31:0] old_value,
    input logic [31:0] new_value,
    input logic [3:0]  byte_enable
  );
    logic [31:0] merged;
    int unsigned byte_idx;
    begin
      merged = old_value;
      for (byte_idx = 0; byte_idx < 4; byte_idx++) begin
        if (byte_enable[byte_idx]) begin
          merged[byte_idx*8 +: 8] = new_value[byte_idx*8 +: 8];
        end
      end
      return merged;
    end
  endfunction

  function automatic logic address_is_mapped(input logic [7:0] address);
    begin
      unique case (address)
        REG_VERSION, REG_CONTROL, REG_STATUS, REG_ERROR_STATUS,
        REG_IRQ_ENABLE, REG_IRQ_STATUS, REG_INPUT_ADDR_LO,
        REG_INPUT_ADDR_HI, REG_OUTPUT_ADDR_LO, REG_OUTPUT_ADDR_HI,
        REG_JOB_ID, REG_WATCHDOG_LIMIT, REG_DRAIN_LIMIT, REG_MODEL_ID,
        REG_MODEL_INFO, REG_TOTAL_CYCLES, REG_OP_CYCLES, REG_STALL_CYCLES,
        REG_DESC_INDEX, REG_DMA_CYCLES, REG_NFU_CYCLES, REG_CIM_CYCLES,
        REG_POSTOP_CYCLES, REG_ERROR_ADDR_LO, REG_ERROR_ADDR_HI,
        REG_DEBUG_CTRL, REG_DEBUG_STATUS: return 1'b1;
        default: return 1'b0;
      endcase
    end
  endfunction

  function automatic logic address_is_writable(input logic [7:0] address);
    begin
      unique case (address)
        REG_CONTROL, REG_IRQ_ENABLE, REG_IRQ_STATUS, REG_INPUT_ADDR_LO,
        REG_INPUT_ADDR_HI, REG_OUTPUT_ADDR_LO, REG_OUTPUT_ADDR_HI,
        REG_JOB_ID, REG_WATCHDOG_LIMIT, REG_DRAIN_LIMIT,
        REG_DEBUG_CTRL: return 1'b1;
        default: return 1'b0;
      endcase
    end
  endfunction

  function automatic logic address_is_job_config(input logic [7:0] address);
    begin
      unique case (address)
        REG_INPUT_ADDR_LO, REG_INPUT_ADDR_HI, REG_OUTPUT_ADDR_LO,
        REG_OUTPUT_ADDR_HI, REG_JOB_ID, REG_WATCHDOG_LIMIT,
        REG_DRAIN_LIMIT: return 1'b1;
        default: return 1'b0;
      endcase
    end
  endfunction

  always_comb begin
    local_read_data_c = '0;
    unique case (cfg_req_addr_i[7:0])
      REG_VERSION:        local_read_data_c = NPU_VERSION;
      REG_CONTROL:        local_read_data_c = 32'b0;
      REG_STATUS: begin
        local_read_data_c[0] = busy_i;
        local_read_data_c[1] = done_sticky_o;
        local_read_data_c[2] = error_sticky_o;
        local_read_data_c[3] = fatal_i;
        local_read_data_c[4] = model_valid_i;
        local_read_data_c[5] = aborting_i;
        local_read_data_c[6] = irq_pending_q;
        local_read_data_c[7] = active_program_compatible_i;
        local_read_data_c[8] = active_program_valid_i;
      end
      REG_ERROR_STATUS: begin
        local_read_data_c[7:0]   = error_event_q.code;
        local_read_data_c[15:8]  = {1'b0, error_event_q.desc_index};
        local_read_data_c[23:16] = error_event_q.controller_state;
        local_read_data_c[31:24] = error_event_q.detail;
      end
      REG_IRQ_ENABLE:     local_read_data_c[0] = irq_enable_q;
      REG_IRQ_STATUS:     local_read_data_c[0] = irq_pending_q;
      REG_INPUT_ADDR_LO:  local_read_data_c = input_addr_shadow_q[31:0];
      REG_INPUT_ADDR_HI:  local_read_data_c = input_addr_shadow_q[63:32];
      REG_OUTPUT_ADDR_LO: local_read_data_c = output_addr_shadow_q[31:0];
      REG_OUTPUT_ADDR_HI: local_read_data_c = output_addr_shadow_q[63:32];
      REG_JOB_ID:         local_read_data_c[15:0] = job_id_shadow_q;
      REG_WATCHDOG_LIMIT: local_read_data_c = watchdog_limit_shadow_q;
      REG_DRAIN_LIMIT:    local_read_data_c = drain_limit_shadow_q;
      REG_MODEL_ID:       local_read_data_c = model_id_i;
      REG_MODEL_INFO: begin
        local_read_data_c[7:0]   = {1'b0, active_desc_count_i};
        local_read_data_c[11:8]  = NFU_CLUSTERS;
        local_read_data_c[15:12] = NFU_LANES;
        local_read_data_c[23:16] = model_profile_i;
      end
      REG_TOTAL_CYCLES:   local_read_data_c = total_cycles_i;
      REG_OP_CYCLES:      local_read_data_c = op_cycles_i;
      REG_STALL_CYCLES:   local_read_data_c = stall_cycles_i;
      REG_DESC_INDEX:     local_read_data_c[6:0] = desc_index_i;
      REG_DMA_CYCLES:     local_read_data_c = dma_cycles_i;
      REG_NFU_CYCLES:     local_read_data_c = nfu_cycles_i;
      REG_CIM_CYCLES:     local_read_data_c = cim_cycles_i;
      REG_POSTOP_CYCLES:  local_read_data_c = postop_cycles_i;
      REG_ERROR_ADDR_LO:  local_read_data_c = error_event_q.address[31:0];
      REG_ERROR_ADDR_HI:  local_read_data_c = error_event_q.address[63:32];
      REG_DEBUG_CTRL:     local_read_data_c[1:0] = debug_ctrl_q;
      REG_DEBUG_STATUS:   local_read_data_c = debug_status_i;
      default:            local_read_data_c = 32'b0;
    endcase
  end

  assign request_is_desc_c = (cfg_req_addr_i >= ADDR_W'(12'h100)) &&
                             (cfg_req_addr_i <= ADDR_W'(12'hdff));
  assign local_addr_aligned_c = cfg_req_addr_i[1:0] == 2'b00;
  assign local_addr_mapped_c = (cfg_req_addr_i[ADDR_W-1:8] == '0) &&
                               address_is_mapped(cfg_req_addr_i[7:0]);
  assign local_addr_writable_c = address_is_writable(cfg_req_addr_i[7:0]);
  assign local_write_is_job_config_c =
      address_is_job_config(cfg_req_addr_i[7:0]);
  assign strobed_wdata_c = cfg_req_wdata_i & {
                             {8{cfg_req_wstrb_i[3]}},
                             {8{cfg_req_wstrb_i[2]}},
                             {8{cfg_req_wstrb_i[1]}},
                             {8{cfg_req_wstrb_i[0]}}
                           };
  assign start_requested_c = cfg_req_write_i &&
                             (cfg_req_addr_i[7:0] == REG_CONTROL) &&
                             strobed_wdata_c[0];
  assign start_eligible_c = !busy_i && !aborting_i && !fatal_i &&
                            model_valid_i && active_program_compatible_i &&
                            (active_desc_count_i != 0) &&
                            (input_addr_shadow_q != 64'b0) &&
                            (output_addr_shadow_q != 64'b0) &&
                            (input_addr_shadow_q[2:0] == 3'b000) &&
                            (output_addr_shadow_q[2:0] == 3'b000);

  always_comb begin
    write_payload_legal_c = 1'b1;
    unique case (cfg_req_addr_i[7:0])
      REG_CONTROL: begin
        write_payload_legal_c = (strobed_wdata_c[31:3] == 0) &&
                                ((strobed_wdata_c[2:0] == 3'b000) ||
                                 (strobed_wdata_c[2:0] == 3'b001) ||
                                 (strobed_wdata_c[2:0] == 3'b010) ||
                                 (strobed_wdata_c[2:0] == 3'b100));
      end
      REG_IRQ_ENABLE,
      REG_IRQ_STATUS: write_payload_legal_c = strobed_wdata_c[31:1] == 0;
      REG_DEBUG_CTRL: write_payload_legal_c = strobed_wdata_c[31:2] == 0;
      default:        write_payload_legal_c = 1'b1;
    endcase
  end

  assign local_request_error_c = !local_addr_aligned_c ||
                                 !local_addr_mapped_c ||
                                 (cfg_req_write_i && !local_addr_writable_c) ||
                                 (cfg_req_write_i && !write_payload_legal_c) ||
                                 (cfg_req_write_i &&
                                  local_write_is_job_config_c && busy_i) ||
                                 (start_requested_c && !start_eligible_c);

  assign cfg_req_ready_o = (state_q == CFG_IDLE) &&
                           (request_is_desc_c ? desc_cfg_req_ready_i : 1'b1);
  assign local_handshake = cfg_req_valid_i && cfg_req_ready_o &&
                           !request_is_desc_c;

  assign desc_cfg_req_valid_o = (state_q == CFG_IDLE) && cfg_req_valid_i &&
                                request_is_desc_c;
  assign desc_cfg_req_write_o = cfg_req_write_i;
  assign desc_cfg_req_addr_o  = cfg_req_addr_i;
  assign desc_cfg_req_wdata_o = cfg_req_wdata_i;
  assign desc_cfg_req_wstrb_o = cfg_req_wstrb_i;
  assign desc_cfg_rsp_ready_o = (state_q == CFG_DESC_RSP) && cfg_rsp_ready_i;

  always_comb begin
    cfg_rsp_valid_o = 1'b0;
    cfg_rsp_rdata_o = 32'b0;
    cfg_rsp_error_o = 1'b0;
    unique case (state_q)
      CFG_LOCAL_RSP: begin
        cfg_rsp_valid_o = 1'b1;
        cfg_rsp_rdata_o = local_rsp_rdata_q;
        cfg_rsp_error_o = local_rsp_error_q;
      end
      CFG_DESC_RSP: begin
        cfg_rsp_valid_o = desc_cfg_rsp_valid_i;
        cfg_rsp_rdata_o = desc_cfg_rsp_rdata_i;
        cfg_rsp_error_o = desc_cfg_rsp_error_i;
      end
      default: begin
      end
    endcase
  end

  assign start_accepted = local_handshake && cfg_req_write_i &&
                          start_requested_c && !local_request_error_c;
  assign status_clear_accepted = local_handshake && cfg_req_write_i &&
                                 !local_request_error_c &&
                                 (cfg_req_addr_i[7:0] == REG_CONTROL) &&
                                 cfg_req_wstrb_i[0] && cfg_req_wdata_i[2] &&
                                 !busy_i;
  assign irq_w1c_accepted = local_handshake && cfg_req_write_i &&
                            !local_request_error_c &&
                            (cfg_req_addr_i[7:0] == REG_IRQ_STATUS) &&
                            cfg_req_wstrb_i[0] && cfg_req_wdata_i[0];

  assign irq_o                = irq_enable_q && irq_pending_q;
  assign irq_enable_o         = irq_enable_q;
  assign irq_pending_o        = irq_pending_q;
  assign debug_ctrl_o         = debug_ctrl_q;
  assign error_event_sticky_o = error_event_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    logic [31:0] merged_value;
    if (!rst_ni) begin
      state_q                    <= CFG_IDLE;
      local_rsp_rdata_q          <= '0;
      local_rsp_error_q          <= 1'b0;
      input_addr_shadow_q        <= '0;
      output_addr_shadow_q       <= '0;
      job_id_shadow_q            <= '0;
      watchdog_limit_shadow_q    <= WATCHDOG_RESET_VALUE;
      drain_limit_shadow_q       <= DRAIN_RESET_VALUE;
      irq_enable_q               <= 1'b0;
      irq_pending_q              <= 1'b0;
      debug_ctrl_q               <= '0;
      done_sticky_o              <= 1'b0;
      error_sticky_o             <= 1'b0;
      error_event_q              <= '0;
      start_pulse_o              <= 1'b0;
      abort_pulse_o              <= 1'b0;
      status_clear_pulse_o       <= 1'b0;
      job_cfg_o                  <= '0;
    end else begin
      start_pulse_o        <= 1'b0;
      abort_pulse_o        <= 1'b0;
      status_clear_pulse_o <= 1'b0;

      unique case (state_q)
        CFG_IDLE: begin
          if (cfg_req_valid_i && cfg_req_ready_o) begin
            if (request_is_desc_c) begin
              state_q <= CFG_DESC_RSP;
            end else begin
              local_rsp_rdata_q <= (cfg_req_write_i || local_request_error_c) ?
                                    32'b0 : local_read_data_c;
              local_rsp_error_q <= local_request_error_c;
              state_q           <= CFG_LOCAL_RSP;
            end
          end
        end
        CFG_LOCAL_RSP: begin
          if (cfg_rsp_valid_o && cfg_rsp_ready_i) begin
            state_q <= CFG_IDLE;
          end
        end
        CFG_DESC_RSP: begin
          if (desc_cfg_rsp_valid_i && desc_cfg_rsp_ready_o) begin
            state_q <= CFG_IDLE;
          end
        end
        default: state_q <= CFG_IDLE;
      endcase

      if (local_handshake && cfg_req_write_i && !local_request_error_c) begin
        unique case (cfg_req_addr_i[7:0])
          REG_CONTROL: begin
            if (cfg_req_wstrb_i[0] && cfg_req_wdata_i[1] &&
                busy_i && !aborting_i) begin
              abort_pulse_o <= 1'b1;
            end
            if (status_clear_accepted) begin
              status_clear_pulse_o <= 1'b1;
              done_sticky_o        <= 1'b0;
              error_sticky_o       <= 1'b0;
              error_event_q        <= '0;
            end
            if (start_accepted) begin
              start_pulse_o                   <= 1'b1;
              job_cfg_o.job_id                <= job_id_shadow_q;
              job_cfg_o.input_addr            <= input_addr_shadow_q;
              job_cfg_o.output_addr           <= output_addr_shadow_q;
              job_cfg_o.watchdog_limit        <= watchdog_limit_shadow_q;
              job_cfg_o.drain_limit           <= drain_limit_shadow_q;
              job_cfg_o.desc_bank             <= active_desc_bank_i;
              job_cfg_o.desc_count            <= active_desc_count_i;
              job_cfg_o.program_generation    <= active_generation_i;
              job_cfg_o.program_id            <= active_program_id_i;
              done_sticky_o                   <= 1'b0;
              error_sticky_o                  <= 1'b0;
              error_event_q                   <= '0;
            end
          end
          REG_IRQ_ENABLE: begin
            merged_value = merge_wstrb({31'b0, irq_enable_q},
                                       cfg_req_wdata_i, cfg_req_wstrb_i);
            irq_enable_q <= merged_value[0];
          end
          REG_IRQ_STATUS: begin
            // W1C side effect is applied below so completion can win.
          end
          REG_INPUT_ADDR_LO:
            input_addr_shadow_q[31:0] <=
                merge_wstrb(input_addr_shadow_q[31:0], cfg_req_wdata_i,
                            cfg_req_wstrb_i);
          REG_INPUT_ADDR_HI:
            input_addr_shadow_q[63:32] <=
                merge_wstrb(input_addr_shadow_q[63:32], cfg_req_wdata_i,
                            cfg_req_wstrb_i);
          REG_OUTPUT_ADDR_LO:
            output_addr_shadow_q[31:0] <=
                merge_wstrb(output_addr_shadow_q[31:0], cfg_req_wdata_i,
                            cfg_req_wstrb_i);
          REG_OUTPUT_ADDR_HI:
            output_addr_shadow_q[63:32] <=
                merge_wstrb(output_addr_shadow_q[63:32], cfg_req_wdata_i,
                            cfg_req_wstrb_i);
          REG_JOB_ID: begin
            merged_value = merge_wstrb({16'b0, job_id_shadow_q},
                                       cfg_req_wdata_i, cfg_req_wstrb_i);
            job_id_shadow_q <= merged_value[15:0];
          end
          REG_WATCHDOG_LIMIT:
            watchdog_limit_shadow_q <=
                merge_wstrb(watchdog_limit_shadow_q, cfg_req_wdata_i,
                            cfg_req_wstrb_i);
          REG_DRAIN_LIMIT:
            drain_limit_shadow_q <=
                merge_wstrb(drain_limit_shadow_q, cfg_req_wdata_i,
                            cfg_req_wstrb_i);
          REG_DEBUG_CTRL: begin
            merged_value = merge_wstrb({30'b0, debug_ctrl_q},
                                       cfg_req_wdata_i, cfg_req_wstrb_i);
            debug_ctrl_q <= merged_value[1:0];
          end
          default: begin
          end
        endcase
      end

      if (irq_w1c_accepted || start_accepted) begin
        irq_pending_q <= 1'b0;
      end

      // Completion wins over START/status clear/IRQ W1C.
      if (completion_valid_i) begin
        irq_pending_q  <= 1'b1;
        done_sticky_o  <= !completion_error_i;
        error_sticky_o <= completion_error_i;
      end

      if (error_event_valid_i && (error_event_i.code != NPU_ERR_NONE)) begin
        if ((error_event_q.code == NPU_ERR_NONE) || start_accepted ||
            status_clear_accepted) begin
          error_event_q <= error_event_i;
        end else if ((error_event_i.code == NPU_ERR_DRAIN_TIMEOUT) &&
                     (error_event_i.controller_state == CTRL_FATAL)) begin
          error_event_q.detail <= error_event_i.detail;
        end
      end
    end
  end

endmodule
