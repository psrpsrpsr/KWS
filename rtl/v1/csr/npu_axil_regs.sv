`timescale 1ns/1ps

module npu_axil_regs #(
  parameter int unsigned AXIL_ADDR_W = 8
) (
  input  logic                              clk_i,
  input  logic                              rst_ni,

  input  logic [AXIL_ADDR_W-1:0]            s_axil_awaddr,
  input  logic [2:0]                        s_axil_awprot,
  input  logic                              s_axil_awvalid,
  output logic                              s_axil_awready,
  input  logic [31:0]                       s_axil_wdata,
  input  logic [3:0]                        s_axil_wstrb,
  input  logic                              s_axil_wvalid,
  output logic                              s_axil_wready,
  output logic [1:0]                        s_axil_bresp,
  output logic                              s_axil_bvalid,
  input  logic                              s_axil_bready,

  input  logic [AXIL_ADDR_W-1:0]            s_axil_araddr,
  input  logic [2:0]                        s_axil_arprot,
  input  logic                              s_axil_arvalid,
  output logic                              s_axil_arready,
  output logic [31:0]                       s_axil_rdata,
  output logic [1:0]                        s_axil_rresp,
  output logic                              s_axil_rvalid,
  input  logic                              s_axil_rready,

  input  logic                              model_valid_i,
  input  logic [31:0]                       model_id_i,
  input  logic [7:0]                        model_profile_i,
  input  logic [7:0]                        desc_count_i,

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
  output kws_npu_pkg::job_cfg_t              job_cfg_o,
  output logic                              irq_o,
  output logic                              irq_enable_o,
  output logic                              irq_pending_o,
  output logic [1:0]                        debug_ctrl_o,
  output logic                              done_sticky_o,
  output logic                              error_sticky_o,
  output kws_npu_pkg::npu_error_event_t     error_event_sticky_o
);
  import kws_npu_pkg::*;

  localparam logic [1:0] AXI_RESP_OKAY   = 2'b00;
  localparam logic [1:0] AXI_RESP_SLVERR = 2'b10;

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

  logic [63:0] input_addr_shadow_q;
  logic [63:0] output_addr_shadow_q;
  logic [15:0] job_id_shadow_q;
  logic [31:0] watchdog_limit_shadow_q;
  logic [31:0] drain_limit_shadow_q;
  logic        irq_enable_q;
  logic        irq_pending_q;
  logic [1:0]  debug_ctrl_q;
  npu_error_event_t error_event_q;

  logic                         aw_pending_q;
  logic [AXIL_ADDR_W-1:0]       awaddr_q;
  logic [2:0]                   awprot_q;
  logic                         w_pending_q;
  logic [31:0]                  wdata_q;
  logic [3:0]                   wstrb_q;
  logic [2:0]                   arprot_q;

  logic                         write_fire;
  logic                         write_addr_aligned;
  logic                         write_addr_mapped;
  logic                         write_addr_writable;
  logic                         write_is_job_config;
  logic                         start_requested;
  logic                         start_eligible;
  logic [31:0]                  strobed_wdata;
  logic                         write_payload_legal;
  logic                         write_rejected;
  logic                         write_accepted;
  logic                         start_accepted;
  logic                         status_clear_accepted;
  logic                         irq_w1c_accepted;

  initial begin
    if (AXIL_ADDR_W != 8) begin
      $fatal(1, "npu_axil_regs v1.0 requires AXIL_ADDR_W=8");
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

  function automatic logic [31:0] register_read(input logic [7:0] address);
    logic [31:0] value;
    begin
      value = '0;
      unique case (address)
        REG_VERSION:        value = NPU_VERSION;
        REG_CONTROL:        value = 32'b0;
        REG_STATUS: begin
          value[0] = busy_i;
          value[1] = done_sticky_o;
          value[2] = error_sticky_o;
          value[3] = fatal_i;
          value[4] = model_valid_i;
          value[5] = aborting_i;
          value[6] = irq_pending_q;
        end
        REG_ERROR_STATUS: begin
          value[7:0]   = error_event_q.code;
          value[15:8]  = {1'b0, error_event_q.desc_index};
          value[23:16] = error_event_q.controller_state;
          value[31:24] = error_event_q.detail;
        end
        REG_IRQ_ENABLE:     value[0] = irq_enable_q;
        REG_IRQ_STATUS:     value[0] = irq_pending_q;
        REG_INPUT_ADDR_LO:  value = input_addr_shadow_q[31:0];
        REG_INPUT_ADDR_HI:  value = input_addr_shadow_q[63:32];
        REG_OUTPUT_ADDR_LO: value = output_addr_shadow_q[31:0];
        REG_OUTPUT_ADDR_HI: value = output_addr_shadow_q[63:32];
        REG_JOB_ID:         value[15:0] = job_id_shadow_q;
        REG_WATCHDOG_LIMIT: value = watchdog_limit_shadow_q;
        REG_DRAIN_LIMIT:    value = drain_limit_shadow_q;
        REG_MODEL_ID:       value = model_id_i;
        REG_MODEL_INFO: begin
          value[7:0]   = desc_count_i;
          value[11:8]  = NFU_CLUSTERS;
          value[15:12] = NFU_LANES;
          value[23:16] = model_profile_i;
        end
        REG_TOTAL_CYCLES:   value = total_cycles_i;
        REG_OP_CYCLES:      value = op_cycles_i;
        REG_STALL_CYCLES:   value = stall_cycles_i;
        REG_DESC_INDEX:     value[6:0] = desc_index_i;
        REG_DMA_CYCLES:     value = dma_cycles_i;
        REG_NFU_CYCLES:     value = nfu_cycles_i;
        REG_CIM_CYCLES:     value = cim_cycles_i;
        REG_POSTOP_CYCLES:  value = postop_cycles_i;
        REG_ERROR_ADDR_LO:  value = error_event_q.address[31:0];
        REG_ERROR_ADDR_HI:  value = error_event_q.address[63:32];
        REG_DEBUG_CTRL:     value[1:0] = debug_ctrl_q;
        REG_DEBUG_STATUS:   value = debug_status_i;
        default:            value = 32'b0;
      endcase
      return value;
    end
  endfunction

  assign s_axil_awready = !aw_pending_q && !s_axil_bvalid;
  assign s_axil_wready  = !w_pending_q  && !s_axil_bvalid;
  assign s_axil_arready = !s_axil_rvalid;

  assign write_fire            = aw_pending_q && w_pending_q && !s_axil_bvalid;
  assign write_addr_aligned     = (awaddr_q[1:0] == 2'b00);
  assign write_addr_mapped      = address_is_mapped(awaddr_q[7:0]);
  assign write_addr_writable    = address_is_writable(awaddr_q[7:0]);
  assign write_is_job_config    = address_is_job_config(awaddr_q[7:0]);
  assign strobed_wdata           = wdata_q & {
                                    {8{wstrb_q[3]}}, {8{wstrb_q[2]}},
                                    {8{wstrb_q[1]}}, {8{wstrb_q[0]}}
                                  };
  assign start_requested        = (awaddr_q[7:0] == REG_CONTROL) &&
                                  strobed_wdata[0];
  assign start_eligible         = !busy_i && !aborting_i && !fatal_i &&
                                  model_valid_i &&
                                  (input_addr_shadow_q != 64'b0) &&
                                  (output_addr_shadow_q != 64'b0) &&
                                  (input_addr_shadow_q[2:0] == 3'b000) &&
                                  (output_addr_shadow_q[2:0] == 3'b000);
  always_comb begin
    write_payload_legal = 1'b1;
    unique case (awaddr_q[7:0])
      REG_CONTROL: begin
        write_payload_legal = (strobed_wdata[31:3] == 0) &&
                              ((strobed_wdata[2:0] == 3'b000) ||
                               (strobed_wdata[2:0] == 3'b001) ||
                               (strobed_wdata[2:0] == 3'b010) ||
                               (strobed_wdata[2:0] == 3'b100));
      end
      REG_IRQ_ENABLE,
      REG_IRQ_STATUS: write_payload_legal = strobed_wdata[31:1] == 0;
      REG_DEBUG_CTRL: write_payload_legal = strobed_wdata[31:2] == 0;
      default:        write_payload_legal = 1'b1;
    endcase
  end

  assign write_rejected         = !write_addr_aligned || !write_addr_mapped ||
                                  !write_addr_writable ||
                                  !write_payload_legal ||
                                  (write_is_job_config && busy_i) ||
                                  (start_requested && !start_eligible);
  assign write_accepted         = write_fire && !write_rejected;
  assign start_accepted         = write_accepted && start_requested;
  assign status_clear_accepted  = write_accepted &&
                                  (awaddr_q[7:0] == REG_CONTROL) &&
                                  wstrb_q[0] && wdata_q[2] && !busy_i;
  assign irq_w1c_accepted       = write_accepted &&
                                  (awaddr_q[7:0] == REG_IRQ_STATUS) &&
                                  wstrb_q[0] && wdata_q[0];

  assign irq_o                  = irq_enable_q && irq_pending_q;
  assign irq_enable_o           = irq_enable_q;
  assign irq_pending_o          = irq_pending_q;
  assign debug_ctrl_o           = debug_ctrl_q;
  assign error_event_sticky_o   = error_event_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    logic [31:0] merged_value;
    if (!rst_ni) begin
      input_addr_shadow_q      <= 64'b0;
      output_addr_shadow_q     <= 64'b0;
      job_id_shadow_q         <= 16'b0;
      watchdog_limit_shadow_q <= WATCHDOG_RESET_VALUE;
      drain_limit_shadow_q    <= DRAIN_RESET_VALUE;
      job_cfg_o               <= '0;
      irq_enable_q            <= 1'b0;
      irq_pending_q           <= 1'b0;
      debug_ctrl_q            <= 2'b0;
      done_sticky_o           <= 1'b0;
      error_sticky_o          <= 1'b0;
      error_event_q           <= '0;
      start_pulse_o           <= 1'b0;
      abort_pulse_o           <= 1'b0;
      status_clear_pulse_o    <= 1'b0;

      aw_pending_q            <= 1'b0;
      awaddr_q                <= '0;
      awprot_q                <= 3'b0;
      w_pending_q             <= 1'b0;
      wdata_q                 <= 32'b0;
      wstrb_q                 <= 4'b0;
      arprot_q                <= 3'b0;
      s_axil_bresp            <= AXI_RESP_OKAY;
      s_axil_bvalid           <= 1'b0;
      s_axil_rdata            <= 32'b0;
      s_axil_rresp            <= AXI_RESP_OKAY;
      s_axil_rvalid           <= 1'b0;
    end else begin
      start_pulse_o        <= 1'b0;
      abort_pulse_o        <= 1'b0;
      status_clear_pulse_o <= 1'b0;

      if (s_axil_awvalid && s_axil_awready) begin
        aw_pending_q <= 1'b1;
        awaddr_q     <= s_axil_awaddr;
        awprot_q     <= s_axil_awprot;
      end
      if (s_axil_wvalid && s_axil_wready) begin
        w_pending_q <= 1'b1;
        wdata_q     <= s_axil_wdata;
        wstrb_q     <= s_axil_wstrb;
      end

      if (s_axil_bvalid && s_axil_bready) begin
        s_axil_bvalid <= 1'b0;
      end

      if (write_fire) begin
        aw_pending_q  <= 1'b0;
        w_pending_q   <= 1'b0;
        s_axil_bvalid <= 1'b1;
        s_axil_bresp  <= write_rejected ? AXI_RESP_SLVERR : AXI_RESP_OKAY;

        if (!write_rejected) begin
          unique case (awaddr_q[7:0])
            REG_CONTROL: begin
              if (wstrb_q[0] && wdata_q[1] && busy_i && !aborting_i) begin
                abort_pulse_o <= 1'b1;
              end
              if (status_clear_accepted) begin
                status_clear_pulse_o <= 1'b1;
                done_sticky_o        <= 1'b0;
                error_sticky_o       <= 1'b0;
                error_event_q        <= '0;
              end
              if (start_accepted) begin
                start_pulse_o          <= 1'b1;
                job_cfg_o.job_id       <= job_id_shadow_q;
                job_cfg_o.input_addr   <= input_addr_shadow_q;
                job_cfg_o.output_addr  <= output_addr_shadow_q;
                job_cfg_o.watchdog_limit <= watchdog_limit_shadow_q;
                job_cfg_o.drain_limit    <= drain_limit_shadow_q;
                done_sticky_o          <= 1'b0;
                error_sticky_o         <= 1'b0;
                error_event_q          <= '0;
              end
            end

            REG_IRQ_ENABLE: begin
              merged_value = merge_wstrb({31'b0, irq_enable_q},
                                          wdata_q, wstrb_q);
              irq_enable_q <= merged_value[0];
            end
            REG_IRQ_STATUS: begin
              // RW1C side effect is applied below so completion can override it.
            end
            REG_INPUT_ADDR_LO:
              input_addr_shadow_q[31:0] <=
                  merge_wstrb(input_addr_shadow_q[31:0], wdata_q, wstrb_q);
            REG_INPUT_ADDR_HI:
              input_addr_shadow_q[63:32] <=
                  merge_wstrb(input_addr_shadow_q[63:32], wdata_q, wstrb_q);
            REG_OUTPUT_ADDR_LO:
              output_addr_shadow_q[31:0] <=
                  merge_wstrb(output_addr_shadow_q[31:0], wdata_q, wstrb_q);
            REG_OUTPUT_ADDR_HI:
              output_addr_shadow_q[63:32] <=
                  merge_wstrb(output_addr_shadow_q[63:32], wdata_q, wstrb_q);
            REG_JOB_ID: begin
              merged_value = merge_wstrb({16'b0, job_id_shadow_q},
                                          wdata_q, wstrb_q);
              job_id_shadow_q <= merged_value[15:0];
            end
            REG_WATCHDOG_LIMIT:
              watchdog_limit_shadow_q <=
                  merge_wstrb(watchdog_limit_shadow_q, wdata_q, wstrb_q);
            REG_DRAIN_LIMIT:
              drain_limit_shadow_q <=
                  merge_wstrb(drain_limit_shadow_q, wdata_q, wstrb_q);
            REG_DEBUG_CTRL: begin
              merged_value = merge_wstrb({30'b0, debug_ctrl_q},
                                          wdata_q, wstrb_q);
              debug_ctrl_q <= merged_value[1:0];
            end
            default: begin
              // Rejected before reaching this case.
            end
          endcase
        end
      end

      if (irq_w1c_accepted || start_accepted) begin
        irq_pending_q <= 1'b0;
      end

      if (s_axil_rvalid && s_axil_rready) begin
        s_axil_rvalid <= 1'b0;
      end
      if (s_axil_arvalid && s_axil_arready) begin
        arprot_q      <= s_axil_arprot;
        s_axil_rvalid <= 1'b1;
        if ((s_axil_araddr[1:0] == 2'b00) &&
            address_is_mapped(s_axil_araddr[7:0])) begin
          s_axil_rdata <= register_read(s_axil_araddr[7:0]);
          s_axil_rresp <= AXI_RESP_OKAY;
        end else begin
          s_axil_rdata <= 32'b0;
          s_axil_rresp <= AXI_RESP_SLVERR;
        end
      end

      // Completion wins over START, STATUS_CLEAR and IRQ_STATUS.W1C.
      if (completion_valid_i) begin
        irq_pending_q  <= 1'b1;
        done_sticky_o  <= !completion_error_i;
        error_sticky_o <= completion_error_i;
      end

      // Capture the first error context.  A fatal drain escalation may update
      // only detail, preserving the architectural first-error code/address.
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
