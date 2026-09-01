`timescale 1ns/1ps

module op_dispatcher (
  input  logic                          cmd_valid_i,
  output logic                          cmd_ready_o,
  input  kws_npu_pkg::op_cmd_t          cmd_i,

  output logic                          ctrl_cmd_valid_o,
  input  logic                          ctrl_cmd_ready_i,
  output kws_npu_pkg::op_cmd_t          ctrl_cmd_o,

  output logic                          nfu_cmd_valid_o,
  input  logic                          nfu_cmd_ready_i,
  output kws_npu_pkg::op_cmd_t          nfu_cmd_o,

  output logic                          cim_cmd_valid_o,
  input  logic                          cim_cmd_ready_i,
  output kws_npu_pkg::op_cmd_t          cim_cmd_o,

  output logic                          err_valid_o,
  input  logic                          err_ready_i,
  output kws_npu_pkg::npu_error_event_t err_o
);

  import kws_npu_pkg::*;

  localparam logic [7:0] DETAIL_BAD_OPCODE_ENGINE = 8'h01;

  logic legal_c;

  always_comb begin
    legal_c = opcode_is_known(cmd_i.desc.opcode) &&
              opcode_engine_legal(cmd_i.desc.opcode, cmd_i.desc.engine);

    cmd_ready_o       = 1'b0;
    ctrl_cmd_valid_o  = 1'b0;
    nfu_cmd_valid_o   = 1'b0;
    cim_cmd_valid_o   = 1'b0;
    err_valid_o       = 1'b0;

    ctrl_cmd_o = cmd_i;
    nfu_cmd_o  = cmd_i;
    cim_cmd_o  = cmd_i;

    err_o                  = '0;
    err_o.code             = NPU_ERR_DISPATCH;
    err_o.desc_index       = cmd_i.desc_index;
    err_o.controller_state = CTRL_DISPATCH;
    err_o.detail           = DETAIL_BAD_OPCODE_ENGINE;
    err_o.address          = 64'd0;

    if (cmd_valid_i) begin
      if (!legal_c) begin
        // Consuming the illegal command is tied to error acceptance. This
        // keeps the event lossless and applies ordinary ready/valid pressure.
        err_valid_o = 1'b1;
        cmd_ready_o = err_ready_i;
      end else begin
        unique case (cmd_i.desc.engine)
          ENG_CTRL: begin
            ctrl_cmd_valid_o = 1'b1;
            cmd_ready_o      = ctrl_cmd_ready_i;
          end
          ENG_NFU: begin
            nfu_cmd_valid_o = 1'b1;
            cmd_ready_o     = nfu_cmd_ready_i;
          end
          ENG_CIM: begin
            cim_cmd_valid_o = 1'b1;
            cmd_ready_o     = cim_cmd_ready_i;
          end
          default: begin
            // legal_c excludes this branch; retain a defensive lossless error
            // route so an X-optimistic integration cannot double-launch.
            err_valid_o = 1'b1;
            cmd_ready_o = err_ready_i;
          end
        endcase
      end
    end
  end

endmodule
