`timescale 1ns/1ps

// Owner-checked NFU/CIM result merge feeding the single shared post-op.
module engine_result_mux (
  input  logic                              owner_valid_i,
  input  kws_npu_pkg::npu_engine_e          owner_i,

  input  logic                              nfu_valid_i,
  output logic                              nfu_ready_o,
  input  kws_npu_pkg::eng_result_t          nfu_result_i,
  input  logic                              cim_valid_i,
  output logic                              cim_ready_o,
  input  kws_npu_pkg::eng_result_t          cim_result_i,

  output logic                              result_valid_o,
  input  logic                              result_ready_i,
  output kws_npu_pkg::eng_result_t          result_o,

  output logic                              err_valid_o,
  input  logic                              err_ready_i,
  output kws_npu_pkg::npu_error_event_t     err_o
);
  import kws_npu_pkg::*;

  logic owner_fault;
  logic conflict_fault;
  eng_result_t diagnostic_result;

  always_comb begin
    conflict_fault = nfu_valid_i && cim_valid_i;
    owner_fault = (!owner_valid_i && (nfu_valid_i || cim_valid_i)) ||
                  (nfu_valid_i && (owner_i != ENG_NFU)) ||
                  (cim_valid_i && (owner_i != ENG_CIM));
    diagnostic_result = nfu_valid_i ? nfu_result_i : cim_result_i;

    nfu_ready_o    = 1'b0;
    cim_ready_o    = 1'b0;
    result_valid_o = 1'b0;
    result_o       = '0;
    err_valid_o    = 1'b0;
    err_o          = '0;
    err_o.code             = NPU_ERR_INTERNAL;
    err_o.desc_index       = diagnostic_result.desc_index;
    err_o.controller_state = CTRL_RUN;
    err_o.detail           = 8'he4;
    err_o.address          = {59'd0, owner_valid_i, owner_i,
                              cim_valid_i, nfu_valid_i};

    if (owner_fault || conflict_fault) begin
      err_valid_o = nfu_valid_i || cim_valid_i;
      nfu_ready_o = nfu_valid_i && err_ready_i;
      cim_ready_o = cim_valid_i && err_ready_i;
    end else if (owner_valid_i && (owner_i == ENG_NFU)) begin
      result_valid_o = nfu_valid_i;
      result_o       = nfu_result_i;
      nfu_ready_o    = result_ready_i;
    end else if (owner_valid_i && (owner_i == ENG_CIM)) begin
      result_valid_o = cim_valid_i;
      result_o       = cim_result_i;
      cim_ready_o    = result_ready_i;
    end
  end

endmodule
