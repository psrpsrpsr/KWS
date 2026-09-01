`timescale 1ns/1ps

module npu_reset_sync (
  input  logic clk_i,
  input  logic rst_ni,
  output logic core_rst_ni_o
);
  (* ASYNC_REG = "TRUE" *) logic [1:0] release_sync_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      release_sync_q <= 2'b00;
    end else begin
      release_sync_q <= {release_sync_q[0], 1'b1};
    end
  end

  assign core_rst_ni_o = release_sync_q[1];

endmodule
