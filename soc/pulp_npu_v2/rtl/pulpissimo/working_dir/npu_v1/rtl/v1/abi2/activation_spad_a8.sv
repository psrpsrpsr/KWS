`timescale 1ns/1ps

// Standalone ABI-2 packed-A8 activation scratchpad.
//
// Each lane is permanently mapped to one of the four physical banks.  Port
// addresses are logical A8-entry indices within that bank; address[1:0]
// selects a byte in a 32-bit physical word and address[12:2] selects the row.
// ACT A/B contain 8192 logical entries (2048 words) per bank, while F1 P0/P1
// contain 512 logical entries (128 words) per bank.
module activation_spad_a8 (
  input  logic                                      clk_i,
  input  logic                                      rst_ni,
  input  logic                                      flush_i,

  // role=0: logical SRC=A, DST=B; role=1: SRC=B, DST=A.  F1 is fixed.
  input  logic                                      src_role_is_b_i,

  input  logic                                      rd_req_valid_i,
  output logic                                      rd_req_ready_o,
  input  kws_npu_abi2_pkg::abi2_buffer_e            rd_buffer_i,
  input  logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0]
                                                     rd_lane_valid_i,
  input  logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][12:0]
                                                     rd_addr_i,

  output logic                                      rd_rsp_valid_o,
  input  logic                                      rd_rsp_ready_i,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0]
                                                     rd_rsp_lane_valid_o,
  output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][7:0]
                                                     rd_rsp_data_o,
  output logic                                      rd_rsp_bounds_error_o,

  // A write is atomic across selected banks.  One illegal active lane rejects
  // the entire transaction, so no physical byte is modified.
  input  logic                                      wr_valid_i,
  output logic                                      wr_ready_o,
  input  kws_npu_abi2_pkg::abi2_buffer_e            wr_buffer_i,
  input  logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0]
                                                     wr_lane_valid_i,
  input  logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][12:0]
                                                     wr_addr_i,
  input  logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][7:0]
                                                     wr_data_i,
  output logic                                      wr_commit_o,
  output logic                                      wr_bounds_error_o,

  // One-cycle pulse for any accepted read or write bounds violation.
  output logic                                      bounds_error_o
);
  import kws_npu_abi2_pkg::*;

  localparam int unsigned ACT_PHYSICAL_ROWS =
      ACTIVATION_ENTRIES_PER_BANK / SPAD_WORD_BYTES;
  localparam int unsigned F1_PHYSICAL_ROWS =
      F1_ENTRIES_PER_BANK / SPAD_WORD_BYTES;

  // Contents intentionally have no reset or initialization.  Each bank/buffer
  // pair is owned by one reset-free synchronous process so ASIC SRAM inference
  // and FPGA byte-write-enable inference remain possible.
  (* ram_style = "block" *)
  logic [31:0] act_a_mem [0:SPAD_BANK_COUNT-1][0:ACT_PHYSICAL_ROWS-1];
  (* ram_style = "block" *)
  logic [31:0] act_b_mem [0:SPAD_BANK_COUNT-1][0:ACT_PHYSICAL_ROWS-1];
  (* ram_style = "block" *)
  logic [31:0] f1_p0_mem [0:SPAD_BANK_COUNT-1][0:F1_PHYSICAL_ROWS-1];
  (* ram_style = "block" *)
  logic [31:0] f1_p1_mem [0:SPAD_BANK_COUNT-1][0:F1_PHYSICAL_ROWS-1];

  logic [SPAD_BANK_COUNT-1:0][31:0] act_a_rd_word_q;
  logic [SPAD_BANK_COUNT-1:0][31:0] act_b_rd_word_q;
  logic [SPAD_BANK_COUNT-1:0][31:0] f1_p0_rd_word_q;
  logic [SPAD_BANK_COUNT-1:0][31:0] f1_p1_rd_word_q;

  logic                             rd_rsp_valid_q;
  logic [SPAD_BANK_COUNT-1:0]       rd_rsp_lane_valid_q;
  logic [SPAD_BANK_COUNT-1:0]       rd_rsp_lane_in_bounds_q;
  logic [SPAD_BANK_COUNT-1:0][1:0]  rd_rsp_byte_select_q;
  logic                             rd_rsp_bounds_error_q;
  abi2_buffer_e                     rd_rsp_physical_buffer_q;

  logic                             rd_req_bounds_error;
  logic                             wr_req_bounds_error;

  function automatic abi2_buffer_e physical_buffer(
    input abi2_buffer_e buffer,
    input logic         src_role_is_b
  );
    case (buffer)
      ABI2_BUFFER_ACT_SRC:
        return src_role_is_b ? ABI2_BUFFER_ACT_DST : ABI2_BUFFER_ACT_SRC;
      ABI2_BUFFER_ACT_DST:
        return src_role_is_b ? ABI2_BUFFER_ACT_SRC : ABI2_BUFFER_ACT_DST;
      ABI2_BUFFER_F1_P0: return ABI2_BUFFER_F1_P0;
      ABI2_BUFFER_F1_P1: return ABI2_BUFFER_F1_P1;
      default:           return ABI2_BUFFER_ACT_SRC;
    endcase
  endfunction

  function automatic logic [7:0] select_byte(
    input logic [31:0] word,
    input logic [1:0]  byte_select
  );
    case (byte_select)
      2'd0:    return word[7:0];
      2'd1:    return word[15:8];
      2'd2:    return word[23:16];
      default: return word[31:24];
    endcase
  endfunction

  always_comb begin : p_read_bounds
    rd_req_bounds_error = 1'b0;
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      if (rd_lane_valid_i[lane] &&
          !a8_entry_valid(rd_buffer_i, rd_addr_i[lane])) begin
        rd_req_bounds_error = 1'b1;
      end
    end
  end

  always_comb begin : p_write_bounds
    wr_req_bounds_error = 1'b0;
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      if (wr_lane_valid_i[lane] &&
          !a8_entry_valid(wr_buffer_i, wr_addr_i[lane])) begin
        wr_req_bounds_error = 1'b1;
      end
    end
  end

  assign rd_req_ready_o        = rst_ni && !flush_i &&
                                 (!rd_rsp_valid_q || rd_rsp_ready_i);
  assign rd_rsp_valid_o        = rd_rsp_valid_q;
  assign rd_rsp_lane_valid_o   = rd_rsp_lane_valid_q;
  assign rd_rsp_bounds_error_o = rd_rsp_bounds_error_q;
  assign wr_ready_o            = rst_ni && !flush_i;

  // The physical word and byte selector are both captured at request time.
  // Consequently response data remains stable if role/address inputs change
  // while the consumer applies backpressure.
  always_comb begin : p_read_data_mux
    logic [31:0] selected_word;
    rd_rsp_data_o = '0;
    for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
      selected_word = '0;
      case (rd_rsp_physical_buffer_q)
        ABI2_BUFFER_ACT_SRC: selected_word = act_a_rd_word_q[lane];
        ABI2_BUFFER_ACT_DST: selected_word = act_b_rd_word_q[lane];
        ABI2_BUFFER_F1_P0:   selected_word = f1_p0_rd_word_q[lane];
        ABI2_BUFFER_F1_P1:   selected_word = f1_p1_rd_word_q[lane];
        default:             selected_word = '0;
      endcase
      if (rd_rsp_lane_in_bounds_q[lane]) begin
        rd_rsp_data_o[lane] =
            select_byte(selected_word, rd_rsp_byte_select_q[lane]);
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin : p_control
    if (!rst_ni) begin
      rd_rsp_valid_q           <= 1'b0;
      rd_rsp_lane_valid_q      <= '0;
      rd_rsp_lane_in_bounds_q  <= '0;
      rd_rsp_byte_select_q     <= '0;
      rd_rsp_bounds_error_q    <= 1'b0;
      rd_rsp_physical_buffer_q <= ABI2_BUFFER_ACT_SRC;
      wr_commit_o              <= 1'b0;
      wr_bounds_error_o        <= 1'b0;
      bounds_error_o           <= 1'b0;
    end else if (flush_i) begin
      rd_rsp_valid_q           <= 1'b0;
      rd_rsp_lane_valid_q      <= '0;
      rd_rsp_lane_in_bounds_q  <= '0;
      rd_rsp_byte_select_q     <= '0;
      rd_rsp_bounds_error_q    <= 1'b0;
      rd_rsp_physical_buffer_q <= ABI2_BUFFER_ACT_SRC;
      wr_commit_o              <= 1'b0;
      wr_bounds_error_o        <= 1'b0;
      bounds_error_o           <= 1'b0;
    end else begin
      wr_commit_o       <= 1'b0;
      wr_bounds_error_o <= 1'b0;
      bounds_error_o    <= 1'b0;

      if (rd_rsp_valid_q && rd_rsp_ready_i) begin
        rd_rsp_valid_q <= 1'b0;
      end

      if (rd_req_valid_i && rd_req_ready_o) begin
        rd_rsp_valid_q           <= 1'b1;
        rd_rsp_lane_valid_q      <= rd_lane_valid_i;
        rd_rsp_bounds_error_q    <= rd_req_bounds_error;
        rd_rsp_physical_buffer_q <=
            physical_buffer(rd_buffer_i, src_role_is_b_i);
        for (integer lane = 0; lane < SPAD_BANK_COUNT; lane = lane + 1) begin
          rd_rsp_lane_in_bounds_q[lane] <=
              rd_lane_valid_i[lane] &&
              a8_entry_valid(rd_buffer_i, rd_addr_i[lane]);
          rd_rsp_byte_select_q[lane] <= a8_byte_select(rd_addr_i[lane]);
        end
        if (rd_req_bounds_error) begin
          bounds_error_o <= 1'b1;
        end
      end

      if (wr_valid_i && wr_ready_o) begin
        if (wr_req_bounds_error) begin
          wr_bounds_error_o <= 1'b1;
          bounds_error_o    <= 1'b1;
        end else if (|wr_lane_valid_i) begin
          wr_commit_o <= 1'b1;
        end
      end
    end
  end

  // Nonblocking read and byte-write assignments in the same process define
  // READ_FIRST collision behavior: a same-edge read observes the old byte.
  generate
    for (genvar bank = 0; bank < SPAD_BANK_COUNT; bank = bank + 1) begin : g_bank
      wire rd_lane_accept = rd_req_valid_i && rd_req_ready_o &&
                            rd_lane_valid_i[bank] &&
                            a8_entry_valid(rd_buffer_i, rd_addr_i[bank]);
      wire wr_lane_accept = wr_valid_i && wr_ready_o &&
                            !wr_req_bounds_error && wr_lane_valid_i[bank];

      always_ff @(posedge clk_i) begin : p_act_a_ram
        if (rd_lane_accept &&
            (physical_buffer(rd_buffer_i, src_role_is_b_i) ==
             ABI2_BUFFER_ACT_SRC)) begin
          act_a_rd_word_q[bank] <= act_a_mem[bank][a8_row(rd_addr_i[bank])];
        end
        if (wr_lane_accept &&
            (physical_buffer(wr_buffer_i, src_role_is_b_i) ==
             ABI2_BUFFER_ACT_SRC)) begin
          case (a8_byte_select(wr_addr_i[bank]))
            2'd0: act_a_mem[bank][a8_row(wr_addr_i[bank])][7:0]
                    <= wr_data_i[bank];
            2'd1: act_a_mem[bank][a8_row(wr_addr_i[bank])][15:8]
                    <= wr_data_i[bank];
            2'd2: act_a_mem[bank][a8_row(wr_addr_i[bank])][23:16]
                    <= wr_data_i[bank];
            2'd3: act_a_mem[bank][a8_row(wr_addr_i[bank])][31:24]
                    <= wr_data_i[bank];
          endcase
        end
      end

      always_ff @(posedge clk_i) begin : p_act_b_ram
        if (rd_lane_accept &&
            (physical_buffer(rd_buffer_i, src_role_is_b_i) ==
             ABI2_BUFFER_ACT_DST)) begin
          act_b_rd_word_q[bank] <= act_b_mem[bank][a8_row(rd_addr_i[bank])];
        end
        if (wr_lane_accept &&
            (physical_buffer(wr_buffer_i, src_role_is_b_i) ==
             ABI2_BUFFER_ACT_DST)) begin
          case (a8_byte_select(wr_addr_i[bank]))
            2'd0: act_b_mem[bank][a8_row(wr_addr_i[bank])][7:0]
                    <= wr_data_i[bank];
            2'd1: act_b_mem[bank][a8_row(wr_addr_i[bank])][15:8]
                    <= wr_data_i[bank];
            2'd2: act_b_mem[bank][a8_row(wr_addr_i[bank])][23:16]
                    <= wr_data_i[bank];
            2'd3: act_b_mem[bank][a8_row(wr_addr_i[bank])][31:24]
                    <= wr_data_i[bank];
          endcase
        end
      end

      always_ff @(posedge clk_i) begin : p_f1_p0_ram
        if (rd_lane_accept &&
            (physical_buffer(rd_buffer_i, src_role_is_b_i) ==
             ABI2_BUFFER_F1_P0)) begin
          f1_p0_rd_word_q[bank] <= f1_p0_mem[bank][a8_row(rd_addr_i[bank])];
        end
        if (wr_lane_accept &&
            (physical_buffer(wr_buffer_i, src_role_is_b_i) ==
             ABI2_BUFFER_F1_P0)) begin
          case (a8_byte_select(wr_addr_i[bank]))
            2'd0: f1_p0_mem[bank][a8_row(wr_addr_i[bank])][7:0]
                    <= wr_data_i[bank];
            2'd1: f1_p0_mem[bank][a8_row(wr_addr_i[bank])][15:8]
                    <= wr_data_i[bank];
            2'd2: f1_p0_mem[bank][a8_row(wr_addr_i[bank])][23:16]
                    <= wr_data_i[bank];
            2'd3: f1_p0_mem[bank][a8_row(wr_addr_i[bank])][31:24]
                    <= wr_data_i[bank];
          endcase
        end
      end

      always_ff @(posedge clk_i) begin : p_f1_p1_ram
        if (rd_lane_accept &&
            (physical_buffer(rd_buffer_i, src_role_is_b_i) ==
             ABI2_BUFFER_F1_P1)) begin
          f1_p1_rd_word_q[bank] <= f1_p1_mem[bank][a8_row(rd_addr_i[bank])];
        end
        if (wr_lane_accept &&
            (physical_buffer(wr_buffer_i, src_role_is_b_i) ==
             ABI2_BUFFER_F1_P1)) begin
          case (a8_byte_select(wr_addr_i[bank]))
            2'd0: f1_p1_mem[bank][a8_row(wr_addr_i[bank])][7:0]
                    <= wr_data_i[bank];
            2'd1: f1_p1_mem[bank][a8_row(wr_addr_i[bank])][15:8]
                    <= wr_data_i[bank];
            2'd2: f1_p1_mem[bank][a8_row(wr_addr_i[bank])][23:16]
                    <= wr_data_i[bank];
            2'd3: f1_p1_mem[bank][a8_row(wr_addr_i[bank])][31:24]
                    <= wr_data_i[bank];
          endcase
        end
      end
    end
  endgenerate

endmodule
