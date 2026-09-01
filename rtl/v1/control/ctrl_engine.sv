`timescale 1ns/1ps

module ctrl_engine (
  input  logic                       clk_i,
  input  logic                       rst_ni,

  input  logic                       cmd_valid_i,
  output logic                       cmd_ready_o,
  input  kws_npu_pkg::op_cmd_t       cmd_i,

  output logic                       rsp_valid_o,
  input  logic                       rsp_ready_i,
  output kws_npu_pkg::engine_rsp_t   rsp_o,
  output logic                       busy_o
);
  import kws_npu_pkg::*;

  logic rsp_valid_q;
  engine_rsp_t rsp_q;

  assign cmd_ready_o = !rsp_valid_q || rsp_ready_i;
  assign rsp_valid_o = rsp_valid_q;
  assign rsp_o = rsp_q;
  assign busy_o = rsp_valid_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rsp_valid_q <= 1'b0;
      rsp_q <= '0;
    end else begin
      if (rsp_valid_q && rsp_ready_i) begin
        rsp_valid_q <= 1'b0;
      end
      if (cmd_valid_i && cmd_ready_o) begin
        rsp_valid_q <= 1'b1;
        rsp_q.job_id <= cmd_i.job_id;
        rsp_q.op_tag <= cmd_i.op_tag;
        rsp_q.desc_index <= cmd_i.desc_index;
        rsp_q.produced_count <= 32'd0;
        if ((cmd_i.desc.engine == ENG_CTRL) &&
            (cmd_i.desc.opcode == OP_NOP) &&
            (cmd_i.expected_output_count == 0)) begin
          rsp_q.status <= NPU_ERR_NONE;
        end else begin
          rsp_q.status <= NPU_ERR_DISPATCH;
        end
      end
    end
  end

endmodule
