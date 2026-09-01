`timescale 1ns/1ps

// Two-client owner-checked router for a registered model-SRAM read port.
module model_read_router #(
  parameter int unsigned ADDR_W = 7,
  parameter int unsigned DATA_W = 512
) (
  input  logic                              clk_i,
  input  logic                              rst_ni,
  input  logic                              flush_i,
  input  logic                              selected_client_i,
  input  logic [6:0]                        active_desc_index_i,
  input  kws_npu_pkg::npu_ctrl_state_e      controller_state_i,

  input  logic                              client0_req_valid_i,
  output logic                              client0_req_ready_o,
  input  logic [ADDR_W-1:0]                 client0_req_addr_i,
  output logic                              client0_rsp_valid_o,
  input  logic                              client0_rsp_ready_i,
  output logic [DATA_W-1:0]                 client0_rsp_data_o,

  input  logic                              client1_req_valid_i,
  output logic                              client1_req_ready_o,
  input  logic [ADDR_W-1:0]                 client1_req_addr_i,
  output logic                              client1_rsp_valid_o,
  input  logic                              client1_rsp_ready_i,
  output logic [DATA_W-1:0]                 client1_rsp_data_o,

  output logic                              mem_req_valid_o,
  input  logic                              mem_req_ready_i,
  output logic [ADDR_W-1:0]                 mem_req_addr_o,
  input  logic                              mem_rsp_valid_i,
  output logic                              mem_rsp_ready_o,
  input  logic [DATA_W-1:0]                 mem_rsp_data_i,

  output logic                              error_valid_o,
  input  logic                              error_ready_i,
  output kws_npu_pkg::npu_error_event_t     error_o,
  output logic                              busy_o
);
  import kws_npu_pkg::*;
  logic outstanding_q;
  logic response_client_q;
  logic request_fault;
  logic response_fault;
  logic selected_valid;
  logic [ADDR_W-1:0] selected_addr;
  logic error_valid_q;
  npu_error_event_t error_q;

  always_comb begin
    selected_valid = selected_client_i ? client1_req_valid_i :
                                         client0_req_valid_i;
    selected_addr  = selected_client_i ? client1_req_addr_i :
                                         client0_req_addr_i;
    request_fault = !flush_i &&
        ((client0_req_valid_i && client1_req_valid_i) ||
         (client0_req_valid_i && selected_client_i) ||
         (client1_req_valid_i && !selected_client_i));
    response_fault = mem_rsp_valid_i && !outstanding_q;

    mem_req_valid_o = rst_ni && !flush_i && !outstanding_q &&
                      !error_valid_q && !request_fault && selected_valid;
    mem_req_addr_o  = selected_addr;
    client0_req_ready_o = mem_req_ready_i && mem_req_valid_o &&
                          !selected_client_i;
    client1_req_ready_o = mem_req_ready_i && mem_req_valid_o &&
                          selected_client_i;

    client0_rsp_valid_o = !flush_i && mem_rsp_valid_i && outstanding_q &&
                          !response_client_q;
    client1_rsp_valid_o = !flush_i && mem_rsp_valid_i && outstanding_q &&
                          response_client_q;
    client0_rsp_data_o = mem_rsp_data_i;
    client1_rsp_data_o = mem_rsp_data_i;
    if (flush_i || !outstanding_q) begin
      // During abort cleanup a response is consumed locally.  The client has
      // already discarded its transaction state, so forwarding would create
      // a stale response and waiting for client ready would deadlock drain.
      mem_rsp_ready_o = 1'b1;
    end else begin
      mem_rsp_ready_o = response_client_q ? client1_rsp_ready_i :
                                            client0_rsp_ready_i;
    end
  end

  assign error_valid_o = error_valid_q;
  assign error_o       = error_q;
  assign busy_o        = outstanding_q || error_valid_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      outstanding_q   <= 1'b0;
      response_client_q <= 1'b0;
      error_valid_q   <= 1'b0;
      error_q         <= '0;
    end else begin
      if (error_valid_q && error_ready_i) error_valid_q <= 1'b0;
      if (mem_req_valid_o && mem_req_ready_i) begin
        outstanding_q     <= 1'b1;
        response_client_q <= selected_client_i;
      end
      if (mem_rsp_valid_i && mem_rsp_ready_o) outstanding_q <= 1'b0;

      if ((request_fault || response_fault) &&
          (!error_valid_q || error_ready_i)) begin
        error_valid_q             <= 1'b1;
        error_q.code              <= NPU_ERR_INTERNAL;
        error_q.desc_index        <= active_desc_index_i;
        error_q.controller_state  <= controller_state_i;
        error_q.detail            <= {6'd0, response_fault, request_fault};
        error_q.address           <= {59'd0, outstanding_q,
                                      selected_client_i,
                                      client1_req_valid_i,
                                      client0_req_valid_i,
                                      mem_rsp_valid_i};
      end
    end
  end

endmodule
