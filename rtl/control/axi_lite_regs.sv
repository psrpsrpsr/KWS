`timescale 1ns/1ps

module axi_lite_regs #(
  parameter int unsigned ADDR_WIDTH = 8
) (
  input  logic                                  clk_i,
  input  logic                                  rst_ni,

  input  logic [ADDR_WIDTH-1:0]                 s_axil_awaddr_i,
  input  logic                                  s_axil_awvalid_i,
  output logic                                  s_axil_awready_o,
  input  logic [31:0]                           s_axil_wdata_i,
  input  logic [3:0]                            s_axil_wstrb_i,
  input  logic                                  s_axil_wvalid_i,
  output logic                                  s_axil_wready_o,
  output logic [1:0]                            s_axil_bresp_o,
  output logic                                  s_axil_bvalid_o,
  input  logic                                  s_axil_bready_i,

  input  logic [ADDR_WIDTH-1:0]                 s_axil_araddr_i,
  input  logic                                  s_axil_arvalid_i,
  output logic                                  s_axil_arready_o,
  output logic [31:0]                           s_axil_rdata_o,
  output logic [1:0]                            s_axil_rresp_o,
  output logic                                  s_axil_rvalid_o,
  input  logic                                  s_axil_rready_i,

  output logic                                  desc_valid_o,
  input  logic                                  desc_ready_i,
  output npu_types_pkg::npu_descriptor_t        desc_o,

  input  logic                                  engine_busy_i,
  input  logic                                  completion_valid_i,
  input  logic                                  completion_error_i,
  input  npu_types_pkg::npu_error_e             completion_error_code_i,

  output logic                                  irq_o,
  output logic                                  done_sticky_o,
  output logic                                  error_sticky_o
);
  import npu_types_pkg::*;

  localparam logic [7:0] REG_VERSION       = 8'h00;
  localparam logic [7:0] REG_CONTROL       = 8'h04;
  localparam logic [7:0] REG_STATUS        = 8'h08;
  localparam logic [7:0] REG_IRQ_STATUS    = 8'h0c;
  localparam logic [7:0] REG_INPUT_LO      = 8'h10;
  localparam logic [7:0] REG_INPUT_HI      = 8'h14;
  localparam logic [7:0] REG_WEIGHT_LO     = 8'h18;
  localparam logic [7:0] REG_WEIGHT_HI     = 8'h1c;
  localparam logic [7:0] REG_OUTPUT_LO     = 8'h20;
  localparam logic [7:0] REG_OUTPUT_HI     = 8'h24;
  localparam logic [7:0] REG_ELEMENT_COUNT = 8'h28;
  localparam logic [7:0] REG_QUANT_MULT    = 8'h2c;
  localparam logic [7:0] REG_PARAMS        = 8'h30;
  localparam logic [7:0] REG_ERROR_CODE    = 8'h34;

  npu_descriptor_t shadow_desc_q;
  npu_descriptor_t submit_desc_q;
  npu_error_e error_code_q;

  logic irq_enable_q;
  logic irq_pending_q;
  logic aw_pending_q;
  logic w_pending_q;
  logic [ADDR_WIDTH-1:0] awaddr_q;
  logic [31:0] wdata_q;
  logic [3:0] wstrb_q;
  logic [7:0] awaddr_decode;
  logic [7:0] araddr_decode;

  initial begin
    if (ADDR_WIDTH != 8) begin
      $fatal(1, "axi_lite_regs v0.1 requires ADDR_WIDTH=8");
    end
  end

  function automatic logic [31:0] merge_wstrb(
    input logic [31:0] old_value,
    input logic [31:0] new_value,
    input logic [3:0]  byte_enable
  );
    logic [31:0] merged;
    integer byte_idx;
    begin
      merged = old_value;
      for (byte_idx = 0; byte_idx < 4; byte_idx = byte_idx + 1) begin
        if (byte_enable[byte_idx]) begin
          merged[byte_idx*8 +: 8] = new_value[byte_idx*8 +: 8];
        end
      end
      merge_wstrb = merged;
    end
  endfunction

  function automatic logic address_is_readable(input logic [7:0] address);
    begin
      unique case (address)
        REG_VERSION, REG_CONTROL, REG_STATUS, REG_IRQ_STATUS,
        REG_INPUT_LO, REG_INPUT_HI, REG_WEIGHT_LO, REG_WEIGHT_HI,
        REG_OUTPUT_LO, REG_OUTPUT_HI, REG_ELEMENT_COUNT, REG_QUANT_MULT,
        REG_PARAMS, REG_ERROR_CODE: address_is_readable = 1'b1;
        default: address_is_readable = 1'b0;
      endcase
    end
  endfunction

  function automatic logic [31:0] register_read(input logic [7:0] address);
    logic [31:0] value;
    begin
      value = '0;
      unique case (address)
        REG_VERSION:       value = NPU_VERSION;
        REG_CONTROL:       value[1] = irq_enable_q;
        REG_STATUS: begin
          value[0] = engine_busy_i;
          value[1] = done_sticky_o;
          value[2] = error_sticky_o;
          value[3] = !desc_ready_i;
        end
        REG_IRQ_STATUS:    value[0] = irq_pending_q;
        REG_INPUT_LO:      value = shadow_desc_q.input_addr[31:0];
        REG_INPUT_HI:      value = shadow_desc_q.input_addr[63:32];
        REG_WEIGHT_LO:     value = shadow_desc_q.weight_addr[31:0];
        REG_WEIGHT_HI:     value = shadow_desc_q.weight_addr[63:32];
        REG_OUTPUT_LO:     value = shadow_desc_q.output_addr[31:0];
        REG_OUTPUT_HI:     value = shadow_desc_q.output_addr[63:32];
        REG_ELEMENT_COUNT: value[15:0] = shadow_desc_q.element_count;
        REG_QUANT_MULT:    value[15:0] = shadow_desc_q.quant_multiplier;
        REG_PARAMS: begin
          value[4:0]   = shadow_desc_q.quant_shift;
          value[15:8]  = shadow_desc_q.output_zero_point;
          value[17:16] = shadow_desc_q.opcode;
          value[31:24] = shadow_desc_q.tag;
        end
        REG_ERROR_CODE:    value[7:0] = error_code_q;
        default:           value = '0;
      endcase
      register_read = value;
    end
  endfunction

  assign desc_o              = submit_desc_q;
  assign irq_o               = irq_enable_q && irq_pending_q;
  assign s_axil_awready_o    = !aw_pending_q && !s_axil_bvalid_o;
  assign s_axil_wready_o     = !w_pending_q && !s_axil_bvalid_o;
  assign s_axil_arready_o    = !s_axil_rvalid_o;
  assign awaddr_decode       = awaddr_q;
  assign araddr_decode       = s_axil_araddr_i;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      shadow_desc_q                  <= '0;
      shadow_desc_q.element_count    <= 16'd1;
      shadow_desc_q.quant_multiplier <= 16'sd1;
      shadow_desc_q.opcode           <= MACRO_OP_DOT;
      submit_desc_q                  <= '0;
      desc_valid_o                   <= 1'b0;
      irq_enable_q                   <= 1'b0;
      irq_pending_q                  <= 1'b0;
      done_sticky_o                  <= 1'b0;
      error_sticky_o                 <= 1'b0;
      error_code_q                   <= NPU_ERR_NONE;
      aw_pending_q                   <= 1'b0;
      w_pending_q                    <= 1'b0;
      awaddr_q                       <= '0;
      wdata_q                        <= '0;
      wstrb_q                        <= '0;
      s_axil_bvalid_o                <= 1'b0;
      s_axil_bresp_o                 <= 2'b00;
      s_axil_rvalid_o                <= 1'b0;
      s_axil_rdata_o                 <= '0;
      s_axil_rresp_o                 <= 2'b00;
    end else begin
      if (desc_valid_o && desc_ready_i) begin
        desc_valid_o <= 1'b0;
      end

      if (s_axil_awvalid_i && s_axil_awready_o) begin
        awaddr_q     <= s_axil_awaddr_i;
        aw_pending_q <= 1'b1;
      end
      if (s_axil_wvalid_i && s_axil_wready_o) begin
        wdata_q     <= s_axil_wdata_i;
        wstrb_q     <= s_axil_wstrb_i;
        w_pending_q <= 1'b1;
      end

      if (s_axil_bvalid_o && s_axil_bready_i) begin
        s_axil_bvalid_o <= 1'b0;
      end

      if (aw_pending_q && w_pending_q && !s_axil_bvalid_o) begin
        aw_pending_q    <= 1'b0;
        w_pending_q     <= 1'b0;
        s_axil_bvalid_o <= 1'b1;
        s_axil_bresp_o  <= 2'b00;

        unique case (awaddr_decode)
          REG_CONTROL: begin
            if (wstrb_q[0]) begin
              // A rejected START is side-effect free, even when software also
              // sets a CLEAR bit in the same write. This lets software rely on
              // SLVERR without losing the preceding completion status.
              if (wdata_q[0] &&
                  (engine_busy_i || desc_valid_o || !desc_ready_i)) begin
                s_axil_bresp_o <= 2'b10;
              end else begin
                irq_enable_q <= wdata_q[1];

                if (wdata_q[2]) begin
                  irq_pending_q <= 1'b0;
                end
                if (wdata_q[3]) begin
                  done_sticky_o  <= 1'b0;
                  error_sticky_o <= 1'b0;
                  error_code_q   <= NPU_ERR_NONE;
                end

                if (wdata_q[0]) begin
                  submit_desc_q  <= shadow_desc_q;
                  desc_valid_o   <= 1'b1;
                  done_sticky_o  <= 1'b0;
                  error_sticky_o <= 1'b0;
                  error_code_q   <= NPU_ERR_NONE;
                  irq_pending_q  <= 1'b0;
                end
              end
            end
          end

          REG_INPUT_LO:
            shadow_desc_q.input_addr[31:0] <=
              merge_wstrb(shadow_desc_q.input_addr[31:0], wdata_q, wstrb_q);
          REG_INPUT_HI:
            shadow_desc_q.input_addr[63:32] <=
              merge_wstrb(shadow_desc_q.input_addr[63:32], wdata_q, wstrb_q);
          REG_WEIGHT_LO:
            shadow_desc_q.weight_addr[31:0] <=
              merge_wstrb(shadow_desc_q.weight_addr[31:0], wdata_q, wstrb_q);
          REG_WEIGHT_HI:
            shadow_desc_q.weight_addr[63:32] <=
              merge_wstrb(shadow_desc_q.weight_addr[63:32], wdata_q, wstrb_q);
          REG_OUTPUT_LO:
            shadow_desc_q.output_addr[31:0] <=
              merge_wstrb(shadow_desc_q.output_addr[31:0], wdata_q, wstrb_q);
          REG_OUTPUT_HI:
            shadow_desc_q.output_addr[63:32] <=
              merge_wstrb(shadow_desc_q.output_addr[63:32], wdata_q, wstrb_q);

          REG_ELEMENT_COUNT: begin
            if (wstrb_q[0]) shadow_desc_q.element_count[7:0]  <= wdata_q[7:0];
            if (wstrb_q[1]) shadow_desc_q.element_count[15:8] <= wdata_q[15:8];
          end
          REG_QUANT_MULT: begin
            if (wstrb_q[0]) shadow_desc_q.quant_multiplier[7:0]  <= wdata_q[7:0];
            if (wstrb_q[1]) shadow_desc_q.quant_multiplier[15:8] <= wdata_q[15:8];
          end
          REG_PARAMS: begin
            if (wstrb_q[0]) shadow_desc_q.quant_shift       <= wdata_q[4:0];
            if (wstrb_q[1]) shadow_desc_q.output_zero_point <= wdata_q[15:8];
            if (wstrb_q[2]) shadow_desc_q.opcode            <= macro_opcode_e'(wdata_q[17:16]);
            if (wstrb_q[3]) shadow_desc_q.tag               <= wdata_q[31:24];
          end

          // Read-only or unmapped locations reject writes with SLVERR.
          default: s_axil_bresp_o <= 2'b10;
        endcase
      end

      if (s_axil_rvalid_o && s_axil_rready_i) begin
        s_axil_rvalid_o <= 1'b0;
      end
      if (s_axil_arvalid_i && s_axil_arready_o) begin
        s_axil_rvalid_o <= 1'b1;
        s_axil_rdata_o  <= register_read(araddr_decode);
        if (address_is_readable(araddr_decode)) begin
          s_axil_rresp_o <= 2'b00;
        end else begin
          s_axil_rresp_o <= 2'b10;
        end
      end

      // Completion has priority over software clear when both occur together.
      if (completion_valid_i) begin
        irq_pending_q  <= 1'b1;
        done_sticky_o  <= !completion_error_i;
        error_sticky_o <= completion_error_i;
        if (completion_error_i) begin
          error_code_q <= completion_error_code_i;
        end else begin
          error_code_q <= NPU_ERR_NONE;
        end
      end
    end
  end

endmodule
