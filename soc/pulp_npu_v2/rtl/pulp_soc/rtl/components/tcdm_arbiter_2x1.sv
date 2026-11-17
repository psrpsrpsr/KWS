// Copyright 2013-2024 ETH Zurich and University of Bologna.
// Copyright and related rights are licensed under the Solderpad Hardware
// License, Version 0.51 (the "License"); you may not use this file except in
// compliance with the License.  You may obtain a copy of the License at
// http://solderpad.org/licenses/SHL-0.51. Unless required by applicable law
// or agreed to in writing, software, hardware and materials distributed under
// this License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR
// CONDITIONS OF ANY KIND, either express or implied. See the License for the
// specific language governing permissions and limitations under the License.

// mux two tcdm ports to one

module tcdm_arbiter_2x1 #(
  parameter bit CANCEL_UNGRANTED_PORT1 = 1'b0
)
(
  input logic                   clk_i,
  input logic                   rst_ni,

  XBAR_TCDM_BUS.Slave           tcdm_bus_1_i,
  XBAR_TCDM_BUS.Slave           tcdm_bus_0_i,
  XBAR_TCDM_BUS.Master          tcdm_bus_o
);

  logic select_port1;
  logic request_enabled;
  logic return_port0;
  logic return_port1;
  logic response_port0;
  logic response_port1;
  logic cancel_port1;

  enum logic[2:0] {IDLE, WAIT_GNT_0, WAIT_GNT_1, WAIT_VALID_0, WAIT_VALID_1 } offset_fsm_cs, offset_fsm_ns;

  // Request selection must not depend on downstream grant/response activity.
  // The old combined block pulsed req low before restoring it on every grant
  // change. Cascaded arbiters plus a request-qualified grant could therefore
  // keep retriggering one another without advancing simulation time.
  always_comb
  begin
    select_port1 = 1'b0;
    request_enabled = 1'b0;
    return_port0 = 1'b0;
    return_port1 = 1'b0;
    response_port0 = 1'b0;
    response_port1 = 1'b0;
    cancel_port1 = 1'b0;
    case (offset_fsm_cs)
      IDLE: begin
        if (tcdm_bus_0_i.req) begin
          request_enabled = 1'b1;
          return_port0 = 1'b1;
        end else if (tcdm_bus_1_i.req) begin
          select_port1 = 1'b1;
          request_enabled = 1'b1;
          return_port1 = 1'b1;
        end
      end
      WAIT_GNT_0, WAIT_VALID_0: begin
        request_enabled = 1'b1;
        return_port0 = 1'b1;
        response_port0 = 1'b1;
      end
      WAIT_GNT_1, WAIT_VALID_1: begin
        select_port1 = 1'b1;
        request_enabled = 1'b1;
        return_port1 = 1'b1;
        response_port1 = 1'b1;
      end
      default: ;
    endcase
    // Preserve procedural-if handling of an unknown withdrawn request.
    if (CANCEL_UNGRANTED_PORT1 && (offset_fsm_cs == WAIT_GNT_1) && !tcdm_bus_1_i.req)
      cancel_port1 = 1'b1;
  end

  assign tcdm_bus_o.req = request_enabled ? (select_port1 ? tcdm_bus_1_i.req : tcdm_bus_0_i.req) : 1'b0;
  assign tcdm_bus_o.add = select_port1 ? tcdm_bus_1_i.add : tcdm_bus_0_i.add;
  assign tcdm_bus_o.wen = select_port1 ? tcdm_bus_1_i.wen : tcdm_bus_0_i.wen;
  assign tcdm_bus_o.wdata = select_port1 ? tcdm_bus_1_i.wdata : tcdm_bus_0_i.wdata;
  assign tcdm_bus_o.be = select_port1 ? tcdm_bus_1_i.be : tcdm_bus_0_i.be;
  assign tcdm_bus_0_i.gnt = return_port0 ? tcdm_bus_o.gnt : 1'b0;
  assign tcdm_bus_1_i.gnt = (return_port1 && !cancel_port1) ? tcdm_bus_o.gnt : 1'b0;
  assign tcdm_bus_0_i.r_valid = response_port0 ? tcdm_bus_o.r_valid : 1'b0;
  assign tcdm_bus_1_i.r_valid = response_port1 ? tcdm_bus_o.r_valid : 1'b0;
  assign tcdm_bus_0_i.r_opc = return_port0 ? tcdm_bus_o.r_opc : 1'b0;
  assign tcdm_bus_1_i.r_opc = return_port1 ? tcdm_bus_o.r_opc : 1'b0;
  assign tcdm_bus_0_i.r_rdata = tcdm_bus_o.r_rdata;
  assign tcdm_bus_1_i.r_rdata = tcdm_bus_o.r_rdata;

  // Return-path activity changes only state decisions, never request outputs.
  always_comb begin
    offset_fsm_ns = offset_fsm_cs;
    unique case (offset_fsm_cs)
      IDLE: begin
        if (tcdm_bus_0_i.req)
          offset_fsm_ns = tcdm_bus_o.gnt ? WAIT_VALID_0 : WAIT_GNT_0;
        else if (tcdm_bus_1_i.req)
          offset_fsm_ns = tcdm_bus_o.gnt ? WAIT_VALID_1 : WAIT_GNT_1;
      end
      WAIT_GNT_0: offset_fsm_ns = tcdm_bus_o.gnt ? WAIT_VALID_0 : WAIT_GNT_0;
      WAIT_VALID_0: offset_fsm_ns = tcdm_bus_o.r_valid ? IDLE : WAIT_VALID_0;
      WAIT_GNT_1: begin
        offset_fsm_ns = tcdm_bus_o.gnt ? WAIT_VALID_1 : WAIT_GNT_1;
        if (cancel_port1) offset_fsm_ns = IDLE;
      end
      WAIT_VALID_1: offset_fsm_ns = tcdm_bus_o.r_valid ? IDLE : WAIT_VALID_1;
      default: offset_fsm_ns = IDLE;
    endcase
  end

  always_ff @(posedge clk_i or negedge rst_ni)
  begin : RR_SEL_resp_GEN
    if(~rst_ni)
    begin
      offset_fsm_cs <= IDLE;
    end
    else
    begin
      offset_fsm_cs <= offset_fsm_ns;
    end
  end

endmodule // TCDM_BUS_2x1_ARB
