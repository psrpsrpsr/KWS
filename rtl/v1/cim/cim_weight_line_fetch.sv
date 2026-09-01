`timescale 1ns/1ps

// Gathers one M8 group of row-major W[oc][k] K64 lines from the 16-byte
// Weight SRAM port.
// Each OC line may straddle two physical rows when the full reduction length
// K is not a multiple of 16.  K=Cin for PWCONV/FC and Kh*Kw*Cin for CONV2D.
module cim_weight_line_fetch (
  input  logic                              clk_i,
  input  logic                              rst_ni,
  input  logic                              flush_i,
  input  logic                              line_req_valid_i,
  output logic                              line_req_ready_o,
  input  logic [12:0]                       line_base_i,
  input  logic [3:0]                        line_oc_group_i,
  input  logic [4:0]                        line_k_tile_i,
  input  logic [6:0]                        line_valid_count_i,
  input  logic [10:0]                       line_k_total_i,
  input  logic [5:0]                        line_cout_i,
  output logic                              line_rsp_valid_o,
  input  logic                              line_rsp_ready_i,
  output logic [kws_npu_pkg::CIM_M-1:0]
               [kws_npu_pkg::CIM_N-1:0][7:0] line_rsp_data_o,
  output logic                              line_rsp_error_o,

  output logic                              weight_req_valid_o,
  input  logic                              weight_req_ready_i,
  output logic [8:0]                        weight_req_row_o,
  input  logic                              weight_rsp_valid_i,
  output logic                              weight_rsp_ready_o,
  input  logic [127:0]                      weight_rsp_data_i,
  output logic                              busy_o
);
  import kws_npu_pkg::*;
  localparam int unsigned WEIGHT_BYTES = ACT_BANKS * WEIGHT_BANK_DEPTH * 4;

  typedef enum logic [2:0] {ST_IDLE, ST_REQ, ST_RSP, ST_NEXT_OC, ST_OUT} state_e;
  state_e state_q;
  logic [12:0] base_q;
  logic [10:0] k_total_q;
  logic [5:0] cout_q;
  logic [5:0] oc0_q;
  logic [4:0] ktile_q;
  logic [6:0] valid_count_q;
  logic [2:0] oc_lane_q;
  logic [6:0] filled_q;
  logic [CIM_M-1:0][CIM_N-1:0][7:0] data_q;
  logic error_q;

  logic [13:0] current_oc;
  logic [16:0] line_byte_base;
  logic [16:0] current_byte_addr;
  logic [4:0] row_offset;
  logic [6:0] remaining;
  logic [4:0] bytes_this_row;
  logic [7:0] filled_after;
  integer byte_lane;

  always_comb begin
    current_oc        = {8'd0, oc0_q} + oc_lane_q;
    line_byte_base    = {4'd0, base_q} + current_oc * k_total_q +
                        {6'd0, ktile_q, 6'b000000};
    current_byte_addr = line_byte_base + filled_q;
    row_offset        = {1'b0, current_byte_addr[3:0]};
    remaining         = valid_count_q - filled_q;
    bytes_this_row    = ((7'd16 - row_offset) < remaining) ?
                        (5'd16 - row_offset) : remaining[4:0];
    filled_after      = {1'b0, filled_q} + bytes_this_row;
  end

  assign line_req_ready_o  = rst_ni && !flush_i && (state_q == ST_IDLE);
  assign line_rsp_valid_o  = rst_ni && !flush_i && (state_q == ST_OUT);
  assign line_rsp_data_o   = data_q;
  assign line_rsp_error_o  = error_q;
  assign weight_req_valid_o = rst_ni && !flush_i && (state_q == ST_REQ);
  assign weight_req_row_o   = current_byte_addr[12:4];
  assign weight_rsp_ready_o = rst_ni && !flush_i && (state_q == ST_RSP);
  assign busy_o             = state_q != ST_IDLE;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    logic request_bad;
    if (!rst_ni) begin
      state_q      <= ST_IDLE;
      base_q       <= '0;
      k_total_q    <= '0;
      cout_q       <= '0;
      oc0_q        <= '0;
      ktile_q      <= '0;
      valid_count_q <= '0;
      oc_lane_q    <= '0;
      filled_q     <= '0;
      data_q       <= '0;
      error_q      <= 1'b0;
    end else if (flush_i) begin
      state_q <= ST_IDLE;
    end else begin
      unique case (state_q)
        ST_IDLE: begin
          if (line_req_valid_i && line_req_ready_o) begin
            base_q        <= line_base_i;
            k_total_q     <= line_k_total_i;
            cout_q        <= line_cout_i;
            oc0_q         <= {line_oc_group_i, 3'b000};
            ktile_q       <= line_k_tile_i;
            valid_count_q <= line_valid_count_i;
            oc_lane_q     <= '0;
            filled_q      <= '0;
            data_q        <= '0;
            request_bad = (line_valid_count_i == 0) ||
                          (line_valid_count_i > CIM_N) ||
                          (line_k_total_i == 0) || (line_cout_i == 0) ||
                          ((int'(line_k_tile_i) * CIM_N +
                            int'(line_valid_count_i)) >
                           int'(line_k_total_i)) ||
                          (int'({line_oc_group_i, 3'b000}) >=
                           int'(line_cout_i)) ||
                          (line_base_i[3:0] != 0) ||
                          ((int'(line_base_i) +
                            int'({line_oc_group_i, 3'b000}) *
                            int'(line_k_total_i) +
                            int'(line_k_tile_i) * CIM_N +
                            int'(line_valid_count_i)) > WEIGHT_BYTES);
            error_q <= request_bad;
            state_q <= request_bad ? ST_OUT : ST_REQ;
          end
        end
        ST_REQ: begin
          if (weight_req_valid_o && weight_req_ready_i) state_q <= ST_RSP;
        end
        ST_RSP: begin
          if (weight_rsp_valid_i && weight_rsp_ready_o) begin
            for (byte_lane = 0; byte_lane < 16; byte_lane = byte_lane + 1) begin
              if (byte_lane < bytes_this_row) begin
                data_q[oc_lane_q][filled_q + byte_lane] <=
                    weight_rsp_data_i[(row_offset + byte_lane)*8 +: 8];
              end
            end
            filled_q <= filled_after[6:0];
            if (filled_after >= valid_count_q) begin
              state_q <= ST_NEXT_OC;
            end else begin
              state_q <= ST_REQ;
            end
          end
        end
        ST_NEXT_OC: begin
          if ((oc_lane_q != CIM_M-1) &&
              ((oc0_q + oc_lane_q + 1'b1) < cout_q)) begin
            oc_lane_q <= oc_lane_q + 1'b1;
            filled_q  <= '0;
            // Validate the second OC line before allowing a physical request.
            if ((int'(base_q) +
                 (int'(oc0_q) + int'(oc_lane_q) + 1) * int'(k_total_q) +
                 int'(ktile_q) * CIM_N + int'(valid_count_q)) >
                WEIGHT_BYTES) begin
              error_q <= 1'b1;
              state_q <= ST_OUT;
            end else begin
              state_q <= ST_REQ;
            end
          end else begin
            state_q <= ST_OUT;
          end
        end
        ST_OUT: begin
          if (line_rsp_valid_o && line_rsp_ready_i) state_q <= ST_IDLE;
        end
        default: begin
          error_q <= 1'b1;
          state_q <= ST_OUT;
        end
      endcase
    end
  end

endmodule
