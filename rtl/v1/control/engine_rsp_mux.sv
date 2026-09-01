`timescale 1ns/1ps

// Owner-checked engine completion merge.  There is no priority arbitration:
// any response from a non-owner, or more than one valid response, is a lossless
// protocol error and no response is forwarded to the sequencer.
module engine_rsp_mux (
  input  logic                              owner_valid_i,
  input  kws_npu_pkg::npu_engine_e          owner_i,

  input  logic                              ctrl_valid_i,
  output logic                              ctrl_ready_o,
  input  kws_npu_pkg::engine_rsp_t          ctrl_rsp_i,
  input  logic                              nfu_valid_i,
  output logic                              nfu_ready_o,
  input  kws_npu_pkg::engine_rsp_t          nfu_rsp_i,
  input  logic                              cim_valid_i,
  output logic                              cim_ready_o,
  input  kws_npu_pkg::engine_rsp_t          cim_rsp_i,

  output logic                              rsp_valid_o,
  input  logic                              rsp_ready_i,
  output kws_npu_pkg::engine_rsp_t          rsp_o,

  output logic                              err_valid_o,
  input  logic                              err_ready_i,
  output kws_npu_pkg::npu_error_event_t     err_o
);
  import kws_npu_pkg::*;

  logic [2:0] valid_vector;
  logic       owner_fault;
  logic       multiple_fault;
  engine_rsp_t diagnostic_rsp;

  always_comb begin
    valid_vector  = {cim_valid_i, nfu_valid_i, ctrl_valid_i};
    multiple_fault = (valid_vector != 3'b000) &&
                     ((valid_vector & (valid_vector - 1'b1)) != 3'b000);
    owner_fault = (!owner_valid_i && (|valid_vector)) ||
                  (ctrl_valid_i && (owner_i != ENG_CTRL)) ||
                  (nfu_valid_i  && (owner_i != ENG_NFU)) ||
                  (cim_valid_i  && (owner_i != ENG_CIM));

    diagnostic_rsp = ctrl_valid_i ? ctrl_rsp_i :
                     nfu_valid_i  ? nfu_rsp_i  : cim_rsp_i;

    ctrl_ready_o = 1'b0;
    nfu_ready_o  = 1'b0;
    cim_ready_o  = 1'b0;
    rsp_valid_o  = 1'b0;
    rsp_o        = '0;
    err_valid_o  = 1'b0;
    err_o        = '0;
    err_o.code             = NPU_ERR_INTERNAL;
    err_o.desc_index       = diagnostic_rsp.desc_index;
    err_o.controller_state = CTRL_RUN;
    err_o.detail           = 8'he3;
    err_o.address          = {56'd0, owner_valid_i, owner_i,
                              2'b00, valid_vector};

    if (owner_fault || multiple_fault) begin
      err_valid_o  = |valid_vector;
      ctrl_ready_o = ctrl_valid_i && err_ready_i;
      nfu_ready_o  = nfu_valid_i && err_ready_i;
      cim_ready_o  = cim_valid_i && err_ready_i;
    end else if (owner_valid_i) begin
      unique case (owner_i)
        ENG_CTRL: begin
          rsp_valid_o  = ctrl_valid_i;
          rsp_o        = ctrl_rsp_i;
          ctrl_ready_o = rsp_ready_i;
        end
        ENG_NFU: begin
          rsp_valid_o = nfu_valid_i;
          rsp_o       = nfu_rsp_i;
          nfu_ready_o = rsp_ready_i;
        end
        ENG_CIM: begin
          rsp_valid_o = cim_valid_i;
          rsp_o       = cim_rsp_i;
          cim_ready_o = rsp_ready_i;
        end
        default: begin
        end
      endcase
    end
  end

endmodule
