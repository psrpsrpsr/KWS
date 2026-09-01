`timescale 1ns/1ps

module activation_spad (
  input  logic                          clk_i,
  input  logic                          rst_ni,

  // Logical ACT_SRC/ACT_DST are resolved through the sequencer role bit.
  // role=0: SRC=A, DST=B; role=1: SRC=B, DST=A.  F1 buffers are fixed.
  input  logic                          src_role_is_b_i,

  // One read transaction addresses at most one row in each physical bank.
  // Lane n is permanently mapped to bank n.
  input  logic                          rd_req_valid_i,
  output logic                          rd_req_ready_o,
  input  kws_npu_pkg::npu_buffer_e      rd_buffer_i,
  input  logic [3:0]                    rd_lane_valid_i,
  input  logic [3:0][12:0]              rd_addr_i,

  output logic                          rd_rsp_valid_o,
  input  logic                          rd_rsp_ready_i,
  output logic [3:0]                    rd_rsp_lane_valid_o,
  output logic [3:0][23:0]              rd_rsp_data_o,
  output logic                          rd_rsp_bounds_error_o,

  // A write transaction is atomic across all selected banks.  If any active
  // lane is out of range, no lane is written and bounds_error_o pulses.
  input  logic                          wr_valid_i,
  output logic                          wr_ready_o,
  input  kws_npu_pkg::npu_buffer_e      wr_buffer_i,
  input  logic [3:0]                    wr_lane_valid_i,
  input  logic [3:0][12:0]              wr_addr_i,
  input  logic [3:0][23:0]              wr_data_i,
  output logic                          wr_commit_o,
  output logic                          wr_bounds_error_o,

  output logic                          bounds_error_o
);
  import kws_npu_pkg::*;

  // Contents intentionally have no reset.  A producer must completely define
  // a tensor before a consumer is allowed to read it.  Keep the arrays in this
  // scope because the memory unit tests use these stable physical names for
  // initialization/inspection.  Each bank/array pair is accessed by one
  // reset-free synchronous process below so Vivado can infer simple dual-port
  // READ_FIRST block RAM instead of resettable flip-flops or distributed RAM.
  (* ram_style = "block" *)
  act24_t act_a_mem [0:ACT_BANKS-1][0:ACT_BANK_DEPTH-1];
  (* ram_style = "block" *)
  act24_t act_b_mem [0:ACT_BANKS-1][0:ACT_BANK_DEPTH-1];
  (* ram_style = "block" *)
  act24_t f1_p0_mem [0:ACT_BANKS-1][0:F1_BANK_DEPTH-1];
  (* ram_style = "block" *)
  act24_t f1_p1_mem [0:ACT_BANKS-1][0:F1_BANK_DEPTH-1];

  logic [3:0]       rd_rsp_lane_valid_q;
  logic [3:0]       rd_rsp_lane_in_bounds_q;
  logic             rd_rsp_valid_q;
  logic             rd_rsp_bounds_error_q;
  npu_buffer_e      rd_rsp_physical_buffer_q;

  logic [3:0][23:0] act_a_rd_data_q;
  logic [3:0][23:0] act_b_rd_data_q;
  logic [3:0][23:0] f1_p0_rd_data_q;
  logic [3:0][23:0] f1_p1_rd_data_q;

  logic             rd_req_bounds_error;
  logic             wr_req_bounds_error;

  function automatic logic row_in_bounds(
    input npu_buffer_e buffer,
    input logic [12:0] row
  );
    case (buffer)
      BUF_ACT_SRC,
      BUF_ACT_DST: return row < ACT_BANK_DEPTH;
      BUF_F1_P0,
      BUF_F1_P1:   return row < F1_BANK_DEPTH;
      default:     return 1'b0;
    endcase
  endfunction

  // Resolve a logical ACT_SRC/ACT_DST selector exactly once at request time.
  // Reusing the architectural buffer encodings for physical A/B keeps the
  // registered response selector compact; BUF_ACT_SRC means physical A and
  // BUF_ACT_DST means physical B after this function returns.
  function automatic npu_buffer_e physical_buffer(
    input npu_buffer_e buffer,
    input logic        src_role_is_b
  );
    case (buffer)
      BUF_ACT_SRC: return src_role_is_b ? BUF_ACT_DST : BUF_ACT_SRC;
      BUF_ACT_DST: return src_role_is_b ? BUF_ACT_SRC : BUF_ACT_DST;
      BUF_F1_P0:   return BUF_F1_P0;
      BUF_F1_P1:   return BUF_F1_P1;
      default:     return BUF_ACT_SRC;
    endcase
  endfunction

  always_comb begin : p_read_bounds
    integer lane;
    rd_req_bounds_error = 1'b0;
    for (lane = 0; lane < ACT_BANKS; lane = lane + 1) begin
      if (rd_lane_valid_i[lane] &&
          !row_in_bounds(rd_buffer_i, rd_addr_i[lane])) begin
        rd_req_bounds_error = 1'b1;
      end
    end
  end

  always_comb begin : p_write_bounds
    integer lane;
    wr_req_bounds_error = 1'b0;
    for (lane = 0; lane < ACT_BANKS; lane = lane + 1) begin
      if (wr_lane_valid_i[lane] &&
          !row_in_bounds(wr_buffer_i, wr_addr_i[lane])) begin
        wr_req_bounds_error = 1'b1;
      end
    end
  end

  assign rd_req_ready_o          = rst_ni &&
                                   (!rd_rsp_valid_q || rd_rsp_ready_i);
  assign rd_rsp_valid_o          = rd_rsp_valid_q;
  assign rd_rsp_lane_valid_o     = rd_rsp_lane_valid_q;
  assign rd_rsp_bounds_error_o   = rd_rsp_bounds_error_q;
  assign wr_ready_o              = rst_ni;

  // The BRAM output registers only update for accepted, locally legal lanes.
  // rd_rsp_lane_in_bounds_q therefore selects meaningful data and forces zero
  // for disabled or out-of-range lanes without adding reset logic to the RAM
  // processes.  Backpressure freezes both the selector and every RAM output.
  always_comb begin : p_read_data_mux
    integer lane;
    rd_rsp_data_o = '0;
    for (lane = 0; lane < ACT_BANKS; lane = lane + 1) begin
      if (rd_rsp_lane_in_bounds_q[lane]) begin
        case (rd_rsp_physical_buffer_q)
          BUF_ACT_SRC: rd_rsp_data_o[lane] = act_a_rd_data_q[lane];
          BUF_ACT_DST: rd_rsp_data_o[lane] = act_b_rd_data_q[lane];
          BUF_F1_P0:   rd_rsp_data_o[lane] = f1_p0_rd_data_q[lane];
          BUF_F1_P1:   rd_rsp_data_o[lane] = f1_p1_rd_data_q[lane];
          default:     rd_rsp_data_o[lane] = '0;
        endcase
      end
    end
  end

  // Transaction state is separate from the bank RAM processes below.  This
  // keeps every physical bank's read/write inference local and deterministic.
  always_ff @(posedge clk_i or negedge rst_ni) begin : p_spad_control
    if (!rst_ni) begin
      rd_rsp_valid_q        <= 1'b0;
      rd_rsp_lane_valid_q   <= '0;
      rd_rsp_lane_in_bounds_q <= '0;
      rd_rsp_bounds_error_q <= 1'b0;
      rd_rsp_physical_buffer_q <= BUF_ACT_SRC;
      wr_commit_o           <= 1'b0;
      wr_bounds_error_o     <= 1'b0;
      bounds_error_o        <= 1'b0;
    end else begin
      wr_commit_o    <= 1'b0;
      wr_bounds_error_o <= 1'b0;
      bounds_error_o <= 1'b0;

      if (rd_rsp_valid_q && rd_rsp_ready_i) begin
        rd_rsp_valid_q <= 1'b0;
      end

      if (rd_req_valid_i && rd_req_ready_o) begin
        rd_rsp_valid_q        <= 1'b1;
        rd_rsp_lane_valid_q   <= rd_lane_valid_i;
        rd_rsp_bounds_error_q <= rd_req_bounds_error;
        rd_rsp_physical_buffer_q <=
            physical_buffer(rd_buffer_i, src_role_is_b_i);
        for (integer lane = 0; lane < ACT_BANKS; lane = lane + 1) begin
          rd_rsp_lane_in_bounds_q[lane] <=
              rd_lane_valid_i[lane] &&
              row_in_bounds(rd_buffer_i, rd_addr_i[lane]);
        end
        if (rd_req_bounds_error) begin
          bounds_error_o <= 1'b1;
        end
      end

      if (wr_valid_i && wr_ready_o) begin
        if (wr_req_bounds_error) begin
          // Atomic rejection: deliberately perform no bank write.
          wr_bounds_error_o <= 1'b1;
          bounds_error_o <= 1'b1;
        end else begin
          if (|wr_lane_valid_i) begin
            wr_commit_o <= 1'b1;
          end
        end
      end
    end
  end

  // One reset-free process per bank and physical buffer maps to sixteen
  // independent 1R1W memories.  A same-edge read/write to one address returns
  // the pre-write value because both accesses use nonblocking assignments
  // (READ_FIRST).  Reset is intentionally absent from every RAM process.
  generate
    for (genvar bank = 0; bank < ACT_BANKS; bank = bank + 1) begin : g_bank
      wire rd_lane_accept = rd_req_valid_i && rd_req_ready_o &&
                            rd_lane_valid_i[bank] &&
                            row_in_bounds(rd_buffer_i, rd_addr_i[bank]);
      wire wr_lane_accept = wr_valid_i && wr_ready_o &&
                            !wr_req_bounds_error && wr_lane_valid_i[bank];

      always_ff @(posedge clk_i) begin : p_act_a_ram
        if (rd_lane_accept &&
            (physical_buffer(rd_buffer_i, src_role_is_b_i) == BUF_ACT_SRC)) begin
          act_a_rd_data_q[bank] <= act_a_mem[bank][rd_addr_i[bank]];
        end
        if (wr_lane_accept &&
            (physical_buffer(wr_buffer_i, src_role_is_b_i) == BUF_ACT_SRC)) begin
          act_a_mem[bank][wr_addr_i[bank]] <= wr_data_i[bank];
        end
      end

      always_ff @(posedge clk_i) begin : p_act_b_ram
        if (rd_lane_accept &&
            (physical_buffer(rd_buffer_i, src_role_is_b_i) == BUF_ACT_DST)) begin
          act_b_rd_data_q[bank] <= act_b_mem[bank][rd_addr_i[bank]];
        end
        if (wr_lane_accept &&
            (physical_buffer(wr_buffer_i, src_role_is_b_i) == BUF_ACT_DST)) begin
          act_b_mem[bank][wr_addr_i[bank]] <= wr_data_i[bank];
        end
      end

      always_ff @(posedge clk_i) begin : p_f1_p0_ram
        if (rd_lane_accept &&
            (physical_buffer(rd_buffer_i, src_role_is_b_i) == BUF_F1_P0)) begin
          f1_p0_rd_data_q[bank] <= f1_p0_mem[bank][rd_addr_i[bank]];
        end
        if (wr_lane_accept &&
            (physical_buffer(wr_buffer_i, src_role_is_b_i) == BUF_F1_P0)) begin
          f1_p0_mem[bank][wr_addr_i[bank]] <= wr_data_i[bank];
        end
      end

      always_ff @(posedge clk_i) begin : p_f1_p1_ram
        if (rd_lane_accept &&
            (physical_buffer(rd_buffer_i, src_role_is_b_i) == BUF_F1_P1)) begin
          f1_p1_rd_data_q[bank] <= f1_p1_mem[bank][rd_addr_i[bank]];
        end
        if (wr_lane_accept &&
            (physical_buffer(wr_buffer_i, src_role_is_b_i) == BUF_F1_P1)) begin
          f1_p1_mem[bank][wr_addr_i[bank]] <= wr_data_i[bank];
        end
      end
    end
  endgenerate

endmodule
