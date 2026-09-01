`timescale 1ns/1ps

// Associates an engine result packet with its raw parameter records.
//
// Parameter lanes are usually four consecutive, row-aligned records and need
// one SRAM request.  The implementation also handles an unaligned group that
// spans rows by iterating over distinct rows, while retaining result metadata
// in one elastic holding register.
module postop_param_fetch (
  input  logic                              clk_i,
  input  logic                              rst_ni,
  input  logic                              flush_i,

  input  logic                              result_valid_i,
  output logic                              result_ready_o,
  input  kws_npu_pkg::eng_result_t          result_i,

  output logic                              param_req_valid_o,
  input  logic                              param_req_ready_i,
  output logic [8:0]                        param_req_row_o,
  input  logic                              param_rsp_valid_i,
  output logic                              param_rsp_ready_o,
  input  logic [511:0]                      param_rsp_data_i,

  output logic                              result_valid_o,
  input  logic                              result_ready_i,
  output kws_npu_pkg::eng_result_t          result_o,
  output logic [3:0][127:0]                 param_raw_o,
  output logic                              busy_o
);
  import kws_npu_pkg::*;

  typedef enum logic [1:0] {
    ST_IDLE,
    ST_PARAM_REQ,
    ST_PARAM_RSP,
    ST_OUTPUT
  } state_e;

  state_e                 state_q;
  eng_result_t            result_q;
  logic [3:0][127:0]      param_raw_q;
  logic [3:0]             pending_lane_q;
  logic [8:0]             request_row_q;

  logic [3:0] lanes_in_response_row;
  logic [3:0] pending_after_response;
  integer comb_lane;
  integer seq_lane;

  always_comb begin
    lanes_in_response_row = '0;
    for (comb_lane = 0; comb_lane < 4; comb_lane = comb_lane + 1) begin
      if (pending_lane_q[comb_lane] &&
          (result_q.param_index[comb_lane][10:2] == request_row_q)) begin
        lanes_in_response_row[comb_lane] = 1'b1;
      end
    end
    pending_after_response = pending_lane_q & ~lanes_in_response_row;
  end

  assign result_ready_o    = rst_ni && !flush_i && (state_q == ST_IDLE);
  assign param_req_valid_o = rst_ni && !flush_i &&
                             (state_q == ST_PARAM_REQ);
  assign param_req_row_o   = request_row_q;
  assign param_rsp_ready_o = rst_ni && !flush_i &&
                             (state_q == ST_PARAM_RSP);
  assign result_valid_o    = rst_ni && !flush_i && (state_q == ST_OUTPUT);
  assign result_o          = result_q;
  assign param_raw_o       = param_raw_q;
  assign busy_o            = state_q != ST_IDLE;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    logic found_next;
    if (!rst_ni) begin
      state_q          <= ST_IDLE;
      result_q         <= '0;
      param_raw_q      <= '0;
      pending_lane_q   <= '0;
      request_row_q    <= '0;
    end else if (flush_i) begin
      state_q        <= ST_IDLE;
      pending_lane_q <= '0;
    end else begin
      unique case (state_q)
        ST_IDLE: begin
          if (result_valid_i && result_ready_o) begin
            result_q       <= result_i;
            param_raw_q    <= '0;
            pending_lane_q <= result_i.lane_valid;
            found_next = 1'b0;
            for (seq_lane = 0; seq_lane < 4; seq_lane = seq_lane + 1) begin
              if (!found_next && result_i.lane_valid[seq_lane]) begin
                request_row_q <= result_i.param_index[seq_lane][10:2];
                found_next = 1'b1;
              end
            end
            state_q <= (result_i.lane_valid == 0) ? ST_OUTPUT : ST_PARAM_REQ;
          end
        end

        ST_PARAM_REQ: begin
          if (param_req_valid_o && param_req_ready_i) begin
            state_q <= ST_PARAM_RSP;
          end
        end

        ST_PARAM_RSP: begin
          if (param_rsp_valid_i && param_rsp_ready_o) begin
            for (seq_lane = 0; seq_lane < 4; seq_lane = seq_lane + 1) begin
              if (lanes_in_response_row[seq_lane]) begin
                unique case (result_q.param_index[seq_lane][1:0])
                  2'd0: param_raw_q[seq_lane] <= param_rsp_data_i[127:0];
                  2'd1: param_raw_q[seq_lane] <= param_rsp_data_i[255:128];
                  2'd2: param_raw_q[seq_lane] <= param_rsp_data_i[383:256];
                  2'd3: param_raw_q[seq_lane] <= param_rsp_data_i[511:384];
                  default: param_raw_q[seq_lane] <= '0;
                endcase
              end
            end
            pending_lane_q <= pending_after_response;
            if (pending_after_response == 0) begin
              state_q <= ST_OUTPUT;
            end else begin
              found_next = 1'b0;
              for (seq_lane = 0; seq_lane < 4; seq_lane = seq_lane + 1) begin
                if (!found_next && pending_after_response[seq_lane]) begin
                  request_row_q <= result_q.param_index[seq_lane][10:2];
                  found_next = 1'b1;
                end
              end
              state_q <= ST_PARAM_REQ;
            end
          end
        end

        ST_OUTPUT: begin
          if (result_valid_o && result_ready_i) begin
            state_q <= ST_IDLE;
          end
        end

        default: state_q <= ST_IDLE;
      endcase
    end
  end

endmodule
