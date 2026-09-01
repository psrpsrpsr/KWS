`timescale 1ns/1ps

// Fetches descriptor param_base before launching a CIM command and extracts
// the common A24->A8 pre-quantization fields from P2.
module cim_cmd_param_fetch (
  input  logic                              clk_i,
  input  logic                              rst_ni,
  input  logic                              flush_i,
  input  logic                              cmd_valid_i,
  output logic                              cmd_ready_o,
  input  kws_npu_pkg::op_cmd_t              cmd_i,
  output logic                              launch_valid_o,
  input  logic                              launch_ready_i,
  output kws_npu_pkg::op_cmd_t              launch_cmd_o,
  output logic signed [15:0]                cim_pre_mult_o,
  output logic [5:0]                        cim_pre_shift_o,
  output kws_npu_pkg::npu_round_e           cim_pre_round_o,

  output logic                              param_req_valid_o,
  input  logic                              param_req_ready_i,
  output logic [8:0]                        param_req_row_o,
  input  logic                              param_rsp_valid_i,
  output logic                              param_rsp_ready_o,
  input  logic [511:0]                      param_rsp_data_i,
  output logic                              busy_o
);
  import kws_npu_pkg::*;
  typedef enum logic [1:0] {ST_IDLE, ST_REQ, ST_RSP, ST_OUT} state_e;
  state_e state_q;
  op_cmd_t cmd_q;
  logic [127:0] param_q;
  logic [127:0] selected_record;

  always_comb begin
    unique case (cmd_q.desc.param_base[1:0])
      2'd0: selected_record = param_rsp_data_i[127:0];
      2'd1: selected_record = param_rsp_data_i[255:128];
      2'd2: selected_record = param_rsp_data_i[383:256];
      2'd3: selected_record = param_rsp_data_i[511:384];
      default: selected_record = '0;
    endcase
  end

  assign cmd_ready_o       = rst_ni && !flush_i && (state_q == ST_IDLE);
  assign param_req_valid_o = rst_ni && !flush_i && (state_q == ST_REQ);
  assign param_req_row_o   = cmd_q.desc.param_base[10:2];
  assign param_rsp_ready_o = rst_ni && !flush_i && (state_q == ST_RSP);
  assign launch_valid_o    = rst_ni && !flush_i && (state_q == ST_OUT);
  assign launch_cmd_o      = cmd_q;
  assign cim_pre_mult_o    = $signed(param_q[79:64]);
  assign cim_pre_shift_o   = param_q[85:80];
  assign cim_pre_round_o   = npu_round_e'(param_q[87:86]);
  assign busy_o            = state_q != ST_IDLE;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q <= ST_IDLE;
      cmd_q   <= '0;
      param_q <= '0;
    end else if (flush_i) begin
      state_q <= ST_IDLE;
    end else begin
      unique case (state_q)
        ST_IDLE: if (cmd_valid_i && cmd_ready_o) begin
          cmd_q <= cmd_i;
          state_q <= ST_REQ;
        end
        ST_REQ: if (param_req_valid_o && param_req_ready_i)
          state_q <= ST_RSP;
        ST_RSP: if (param_rsp_valid_i && param_rsp_ready_o) begin
          param_q <= selected_record;
          state_q <= ST_OUT;
        end
        ST_OUT: if (launch_valid_o && launch_ready_i) state_q <= ST_IDLE;
        default: state_q <= ST_IDLE;
      endcase
    end
  end
endmodule
