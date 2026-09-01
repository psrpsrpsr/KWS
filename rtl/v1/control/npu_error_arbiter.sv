`timescale 1ns/1ps

// Registered fixed-priority error merge.  Sources that lose arbitration stay
// backpressured, and the selected payload is registered before exposure so a
// newly arriving higher-priority source cannot change it during backpressure.
module npu_error_arbiter #(
  parameter int unsigned NUM_SOURCES = 4
) (
  input  logic                                    clk_i,
  input  logic                                    rst_ni,
  input  logic [NUM_SOURCES-1:0]                  src_valid_i,
  output logic [NUM_SOURCES-1:0]                  src_ready_o,
  input  kws_npu_pkg::npu_error_event_t           src_event_i [NUM_SOURCES-1:0],
  output logic                                    event_valid_o,
  input  logic                                    event_ready_i,
  output kws_npu_pkg::npu_error_event_t           event_o
);
  import kws_npu_pkg::*;

  logic                    event_valid_q;
  npu_error_event_t        event_q;
  logic                    accept_slot;
  logic                    selected_valid;
  logic [NUM_SOURCES-1:0]  selected_onehot;
  npu_error_event_t        selected_event;
  integer                  source;

  always_comb begin
    accept_slot     = !event_valid_q || event_ready_i;
    selected_valid  = 1'b0;
    selected_onehot = '0;
    selected_event  = '0;
    for (source = 0; source < NUM_SOURCES; source = source + 1) begin
      if (!selected_valid && src_valid_i[source]) begin
        selected_valid           = 1'b1;
        selected_onehot[source]  = 1'b1;
        selected_event           = src_event_i[source];
      end
    end
    src_ready_o = accept_slot ? selected_onehot : '0;
  end

  assign event_valid_o = event_valid_q;
  assign event_o       = event_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      event_valid_q <= 1'b0;
      event_q       <= '0;
    end else if (accept_slot) begin
      event_valid_q <= selected_valid;
      if (selected_valid) begin
        event_q <= selected_event;
      end
    end
  end

endmodule
