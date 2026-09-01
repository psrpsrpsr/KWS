`timescale 1ns/1ps

module activation_spad_router (
  input  logic                              clk_i,
  input  logic                              rst_ni,
  input  logic                              flush_i,
  input  logic                              src_role_is_b_i,
  output logic                              spad_src_role_is_b_o,

  // Read owner encoding: 0=NONE, 1=OUTPUT_WRITER, 2=NFU, 3=CIM.
  input  logic [1:0]                        read_owner_i,
  // Write owner encoding: 0=NONE, 1=INPUT_LOADER, 2=POSTOP, 3=ILLEGAL.
  input  logic [1:0]                        write_owner_i,
  input  logic [6:0]                        active_desc_index_i,
  input  kws_npu_pkg::npu_ctrl_state_e      controller_state_i,

  // output_writer read request/response.
  input  logic                              output_rd_valid_i,
  output logic                              output_rd_ready_o,
  input  kws_npu_pkg::npu_buffer_e          output_rd_buffer_i,
  input  logic [3:0]                        output_rd_lane_valid_i,
  input  logic [3:0][12:0]                  output_rd_addr_i,
  output logic                              output_rsp_valid_o,
  input  logic                              output_rsp_ready_i,
  output logic [3:0]                        output_rsp_lane_valid_o,
  output logic [3:0][23:0]                  output_rsp_data_o,
  output logic                              output_rsp_bounds_error_o,

  // NFU read request/response.
  input  logic                              nfu_rd_valid_i,
  output logic                              nfu_rd_ready_o,
  input  kws_npu_pkg::npu_buffer_e          nfu_rd_buffer_i,
  input  logic [3:0]                        nfu_rd_lane_valid_i,
  input  logic [3:0][12:0]                  nfu_rd_addr_i,
  output logic                              nfu_rsp_valid_o,
  input  logic                              nfu_rsp_ready_i,
  output logic [3:0]                        nfu_rsp_lane_valid_o,
  output logic [3:0][23:0]                  nfu_rsp_data_o,
  output logic                              nfu_rsp_bounds_error_o,

  // CIM read request/response.
  input  logic                              cim_rd_valid_i,
  output logic                              cim_rd_ready_o,
  input  kws_npu_pkg::npu_buffer_e          cim_rd_buffer_i,
  input  logic [3:0]                        cim_rd_lane_valid_i,
  input  logic [3:0][12:0]                  cim_rd_addr_i,
  output logic                              cim_rsp_valid_o,
  input  logic                              cim_rsp_ready_i,
  output logic [3:0]                        cim_rsp_lane_valid_o,
  output logic [3:0][23:0]                  cim_rsp_data_o,
  output logic                              cim_rsp_bounds_error_o,

  // input_loader atomic four-bank write request/outcome.
  input  logic                              input_wr_valid_i,
  output logic                              input_wr_ready_o,
  input  kws_npu_pkg::npu_buffer_e          input_wr_buffer_i,
  input  logic [3:0]                        input_wr_lane_valid_i,
  input  logic [3:0][12:0]                  input_wr_addr_i,
  input  logic [3:0][23:0]                  input_wr_data_i,
  output logic                              input_wr_commit_o,
  output logic                              input_wr_bounds_error_o,

  // shared post-op commit atomic four-bank write request/outcome.
  input  logic                              postop_wr_valid_i,
  output logic                              postop_wr_ready_o,
  input  kws_npu_pkg::npu_buffer_e          postop_wr_buffer_i,
  input  logic [3:0]                        postop_wr_lane_valid_i,
  input  logic [3:0][12:0]                  postop_wr_addr_i,
  input  logic [3:0][23:0]                  postop_wr_data_i,
  output logic                              postop_wr_commit_o,
  output logic                              postop_wr_bounds_error_o,

  // The unique activation_spad port.  Role is passed through unchanged.
  output logic                              spad_rd_req_valid_o,
  input  logic                              spad_rd_req_ready_i,
  output kws_npu_pkg::npu_buffer_e          spad_rd_buffer_o,
  output logic [3:0]                        spad_rd_lane_valid_o,
  output logic [3:0][12:0]                  spad_rd_addr_o,
  input  logic                              spad_rd_rsp_valid_i,
  output logic                              spad_rd_rsp_ready_o,
  input  logic [3:0]                        spad_rd_rsp_lane_valid_i,
  input  logic [3:0][23:0]                  spad_rd_rsp_data_i,
  input  logic                              spad_rd_rsp_bounds_error_i,

  output logic                              spad_wr_valid_o,
  input  logic                              spad_wr_ready_i,
  output kws_npu_pkg::npu_buffer_e          spad_wr_buffer_o,
  output logic [3:0]                        spad_wr_lane_valid_o,
  output logic [3:0][12:0]                  spad_wr_addr_o,
  output logic [3:0][23:0]                  spad_wr_data_o,
  input  logic                              spad_wr_commit_i,
  input  logic                              spad_wr_bounds_error_i,

  // One held ready/valid event per faulting cycle. detail is a bit mask, so
  // simultaneous violations are reported together rather than prioritized.
  output logic                              error_event_valid_o,
  input  logic                              error_event_ready_i,
  output kws_npu_pkg::npu_error_event_t     error_event_o,
  output logic                              busy_o
);
  import kws_npu_pkg::*;

  localparam logic [1:0] RD_OWNER_NONE   = 2'd0;
  localparam logic [1:0] RD_OWNER_OUTPUT = 2'd1;
  localparam logic [1:0] RD_OWNER_NFU    = 2'd2;
  localparam logic [1:0] RD_OWNER_CIM    = 2'd3;

  localparam logic [1:0] WR_OWNER_NONE   = 2'd0;
  localparam logic [1:0] WR_OWNER_INPUT  = 2'd1;
  localparam logic [1:0] WR_OWNER_POSTOP = 2'd2;

  // Error detail bit allocation.
  localparam int unsigned ERR_RD_MULTI         = 0;
  localparam int unsigned ERR_RD_NONOWNER      = 1;
  localparam int unsigned ERR_WR_MULTI         = 2;
  localparam int unsigned ERR_WR_NONOWNER      = 3;
  localparam int unsigned ERR_RD_RSP_NO_OWNER  = 4;
  localparam int unsigned ERR_WR_RSP_NO_OWNER  = 5;
  localparam int unsigned ERR_WR_RSP_CONFLICT  = 6;

  logic [2:0] rd_valid_vector;
  logic [1:0] wr_valid_vector;
  logic [2:0] rd_selected_mask;
  logic [1:0] wr_selected_mask;
  logic       rd_multiple;
  logic       wr_multiple;
  logic       rd_nonowner;
  logic       wr_nonowner;
  logic       rd_request_fault;
  logic       wr_request_fault;
  logic       rd_rsp_no_owner;
  logic       wr_rsp_no_owner;
  logic       wr_rsp_conflict;
  logic [7:0] fault_detail;
  logic       fault_now;
  logic [63:0] fault_diagnostic;

  logic       rd_req_pending_q;
  logic [1:0] rd_req_owner_q;
  npu_buffer_e rd_req_buffer_q;
  logic [3:0] rd_req_lane_valid_q;
  logic [3:0][12:0] rd_req_addr_q;
  logic       rd_outstanding_q;
  logic [1:0] rd_rsp_owner_q;

  logic       wr_req_pending_q;
  logic [1:0] wr_req_owner_q;
  npu_buffer_e wr_req_buffer_q;
  logic [3:0] wr_req_lane_valid_q;
  logic [3:0][12:0] wr_req_addr_q;
  logic [3:0][23:0] wr_req_data_q;
  logic       wr_outstanding_q;
  logic [1:0] wr_rsp_owner_q;

  npu_buffer_e selected_rd_buffer;
  logic [3:0] selected_rd_lane_valid;
  logic [3:0][12:0] selected_rd_addr;
  npu_buffer_e selected_wr_buffer;
  logic [3:0] selected_wr_lane_valid;
  logic [3:0][12:0] selected_wr_addr;
  logic [3:0][23:0] selected_wr_data;

  logic capture_allowed;
  logic selected_rd_valid;
  logic selected_wr_valid;
  logic selected_rd_fire;
  logic selected_wr_fire;
  logic spad_rd_req_fire;
  logic spad_rd_rsp_fire;
  logic spad_wr_fire;

  assign spad_src_role_is_b_o = src_role_is_b_i;
  assign busy_o = rd_req_pending_q || rd_outstanding_q ||
                  wr_req_pending_q || wr_outstanding_q ||
                  error_event_valid_o;

  always_comb begin
    rd_valid_vector = {cim_rd_valid_i, nfu_rd_valid_i, output_rd_valid_i};
    wr_valid_vector = {postop_wr_valid_i, input_wr_valid_i};

    rd_selected_mask = 3'b000;
    selected_rd_valid = 1'b0;
    selected_rd_buffer = BUF_ACT_SRC;
    selected_rd_lane_valid = 4'b0;
    selected_rd_addr = '0;
    unique case (read_owner_i)
      RD_OWNER_OUTPUT: begin
        rd_selected_mask = 3'b001;
        selected_rd_valid = output_rd_valid_i;
        selected_rd_buffer = output_rd_buffer_i;
        selected_rd_lane_valid = output_rd_lane_valid_i;
        selected_rd_addr = output_rd_addr_i;
      end
      RD_OWNER_NFU: begin
        rd_selected_mask = 3'b010;
        selected_rd_valid = nfu_rd_valid_i;
        selected_rd_buffer = nfu_rd_buffer_i;
        selected_rd_lane_valid = nfu_rd_lane_valid_i;
        selected_rd_addr = nfu_rd_addr_i;
      end
      RD_OWNER_CIM: begin
        rd_selected_mask = 3'b100;
        selected_rd_valid = cim_rd_valid_i;
        selected_rd_buffer = cim_rd_buffer_i;
        selected_rd_lane_valid = cim_rd_lane_valid_i;
        selected_rd_addr = cim_rd_addr_i;
      end
      default: begin
      end
    endcase

    wr_selected_mask = 2'b00;
    selected_wr_valid = 1'b0;
    selected_wr_buffer = BUF_ACT_SRC;
    selected_wr_lane_valid = 4'b0;
    selected_wr_addr = '0;
    selected_wr_data = '0;
    unique case (write_owner_i)
      WR_OWNER_INPUT: begin
        wr_selected_mask = 2'b01;
        selected_wr_valid = input_wr_valid_i;
        selected_wr_buffer = input_wr_buffer_i;
        selected_wr_lane_valid = input_wr_lane_valid_i;
        selected_wr_addr = input_wr_addr_i;
        selected_wr_data = input_wr_data_i;
      end
      WR_OWNER_POSTOP: begin
        wr_selected_mask = 2'b10;
        selected_wr_valid = postop_wr_valid_i;
        selected_wr_buffer = postop_wr_buffer_i;
        selected_wr_lane_valid = postop_wr_lane_valid_i;
        selected_wr_addr = postop_wr_addr_i;
        selected_wr_data = postop_wr_data_i;
      end
      default: begin
      end
    endcase
  end

  assign rd_multiple = (rd_valid_vector[0] && rd_valid_vector[1]) ||
                       (rd_valid_vector[0] && rd_valid_vector[2]) ||
                       (rd_valid_vector[1] && rd_valid_vector[2]);
  assign wr_multiple = &wr_valid_vector;
  assign rd_nonowner = |(rd_valid_vector & ~rd_selected_mask);
  assign wr_nonowner = |(wr_valid_vector & ~wr_selected_mask);
  assign rd_request_fault = !flush_i && (rd_multiple || rd_nonowner);
  assign wr_request_fault = !flush_i && (wr_multiple || wr_nonowner);

  assign rd_rsp_no_owner = spad_rd_rsp_valid_i && !rd_outstanding_q;
  assign wr_rsp_no_owner = (spad_wr_commit_i || spad_wr_bounds_error_i) &&
                           !wr_outstanding_q;
  assign wr_rsp_conflict = spad_wr_commit_i && spad_wr_bounds_error_i;

  always_comb begin
    fault_detail = 8'b0;
    fault_detail[ERR_RD_MULTI]        = rd_request_fault && rd_multiple;
    fault_detail[ERR_RD_NONOWNER]     = rd_request_fault && rd_nonowner;
    fault_detail[ERR_WR_MULTI]        = wr_request_fault && wr_multiple;
    fault_detail[ERR_WR_NONOWNER]     = wr_request_fault && wr_nonowner;
    fault_detail[ERR_RD_RSP_NO_OWNER] = rd_rsp_no_owner;
    fault_detail[ERR_WR_RSP_NO_OWNER] = wr_rsp_no_owner;
    fault_detail[ERR_WR_RSP_CONFLICT] = wr_rsp_conflict;
  end
  assign fault_now = |fault_detail;

  // Preserve every simultaneous requester/owner/outstanding condition in the
  // diagnostic address; detail reports the violation categories.
  always_comb begin
    fault_diagnostic = 64'b0;
    fault_diagnostic[2:0]   = rd_valid_vector;
    fault_diagnostic[4:3]   = wr_valid_vector;
    fault_diagnostic[6:5]   = read_owner_i;
    fault_diagnostic[8:7]   = write_owner_i;
    fault_diagnostic[9]     = rd_req_pending_q;
    fault_diagnostic[10]    = rd_outstanding_q;
    fault_diagnostic[11]    = wr_req_pending_q;
    fault_diagnostic[12]    = wr_outstanding_q;
  end

  // If either direction has a malformed request in this cycle, no new source
  // request is accepted.  Previously accepted pending/in-flight work drains.
  assign capture_allowed = rst_ni && !flush_i &&
                           !error_event_valid_o &&
                           !rd_request_fault && !wr_request_fault &&
                           !rd_rsp_no_owner && !wr_rsp_no_owner &&
                           !wr_rsp_conflict;

  assign output_rd_ready_o = capture_allowed && !rd_req_pending_q &&
                             !rd_outstanding_q &&
                             (read_owner_i == RD_OWNER_OUTPUT);
  assign nfu_rd_ready_o    = capture_allowed && !rd_req_pending_q &&
                             !rd_outstanding_q &&
                             (read_owner_i == RD_OWNER_NFU);
  assign cim_rd_ready_o    = capture_allowed && !rd_req_pending_q &&
                             !rd_outstanding_q &&
                             (read_owner_i == RD_OWNER_CIM);
  assign selected_rd_fire  = selected_rd_valid &&
                             ((read_owner_i == RD_OWNER_OUTPUT &&
                               output_rd_ready_o) ||
                              (read_owner_i == RD_OWNER_NFU &&
                               nfu_rd_ready_o) ||
                              (read_owner_i == RD_OWNER_CIM &&
                               cim_rd_ready_o));

  assign input_wr_ready_o = capture_allowed && !wr_req_pending_q &&
                            !wr_outstanding_q &&
                            (write_owner_i == WR_OWNER_INPUT);
  assign postop_wr_ready_o = capture_allowed && !wr_req_pending_q &&
                             !wr_outstanding_q &&
                             (write_owner_i == WR_OWNER_POSTOP);
  assign selected_wr_fire = selected_wr_valid &&
                            ((write_owner_i == WR_OWNER_INPUT &&
                              input_wr_ready_o) ||
                             (write_owner_i == WR_OWNER_POSTOP &&
                              postop_wr_ready_o));

  assign spad_rd_req_valid_o  = rst_ni && rd_req_pending_q;
  assign spad_rd_buffer_o     = rd_req_buffer_q;
  assign spad_rd_lane_valid_o = rd_req_lane_valid_q;
  assign spad_rd_addr_o       = rd_req_addr_q;
  assign spad_rd_req_fire     = spad_rd_req_valid_o &&
                                spad_rd_req_ready_i;

  assign spad_wr_valid_o      = rst_ni && wr_req_pending_q;
  assign spad_wr_buffer_o     = wr_req_buffer_q;
  assign spad_wr_lane_valid_o = wr_req_lane_valid_q;
  assign spad_wr_addr_o       = wr_req_addr_q;
  assign spad_wr_data_o       = wr_req_data_q;
  assign spad_wr_fire         = spad_wr_valid_o && spad_wr_ready_i;

  // Response owner is the owner captured with the downstream request, never
  // the live owner control input.
  assign output_rsp_valid_o = spad_rd_rsp_valid_i && rd_outstanding_q &&
                              (rd_rsp_owner_q == RD_OWNER_OUTPUT);
  assign nfu_rsp_valid_o    = spad_rd_rsp_valid_i && rd_outstanding_q &&
                              (rd_rsp_owner_q == RD_OWNER_NFU);
  assign cim_rsp_valid_o    = spad_rd_rsp_valid_i && rd_outstanding_q &&
                              (rd_rsp_owner_q == RD_OWNER_CIM);

  assign output_rsp_lane_valid_o   = spad_rd_rsp_lane_valid_i;
  assign output_rsp_data_o         = spad_rd_rsp_data_i;
  assign output_rsp_bounds_error_o = spad_rd_rsp_bounds_error_i;
  assign nfu_rsp_lane_valid_o      = spad_rd_rsp_lane_valid_i;
  assign nfu_rsp_data_o            = spad_rd_rsp_data_i;
  assign nfu_rsp_bounds_error_o    = spad_rd_rsp_bounds_error_i;
  assign cim_rsp_lane_valid_o      = spad_rd_rsp_lane_valid_i;
  assign cim_rsp_data_o            = spad_rd_rsp_data_i;
  assign cim_rsp_bounds_error_o    = spad_rd_rsp_bounds_error_i;

  always_comb begin
    if (!rst_ni) begin
      spad_rd_rsp_ready_o = 1'b0;
    end else if (flush_i || !rd_outstanding_q) begin
      // Consume and report a stray response so it cannot deadlock the SPAD.
      spad_rd_rsp_ready_o = 1'b1;
    end else begin
      unique case (rd_rsp_owner_q)
        RD_OWNER_OUTPUT: spad_rd_rsp_ready_o = output_rsp_ready_i;
        RD_OWNER_NFU:    spad_rd_rsp_ready_o = nfu_rsp_ready_i;
        RD_OWNER_CIM:    spad_rd_rsp_ready_o = cim_rsp_ready_i;
        default:         spad_rd_rsp_ready_o = 1'b0;
      endcase
    end
  end
  assign spad_rd_rsp_fire = spad_rd_rsp_valid_i && spad_rd_rsp_ready_o;

  assign input_wr_commit_o = spad_wr_commit_i && wr_outstanding_q &&
                             !wr_rsp_conflict &&
                             (wr_rsp_owner_q == WR_OWNER_INPUT);
  assign input_wr_bounds_error_o = spad_wr_bounds_error_i &&
                                   wr_outstanding_q && !wr_rsp_conflict &&
                                   (wr_rsp_owner_q == WR_OWNER_INPUT);
  assign postop_wr_commit_o = spad_wr_commit_i && wr_outstanding_q &&
                              !wr_rsp_conflict &&
                              (wr_rsp_owner_q == WR_OWNER_POSTOP);
  assign postop_wr_bounds_error_o = spad_wr_bounds_error_i &&
                                    wr_outstanding_q && !wr_rsp_conflict &&
                                    (wr_rsp_owner_q == WR_OWNER_POSTOP);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rd_req_pending_q       <= 1'b0;
      rd_req_owner_q         <= RD_OWNER_NONE;
      rd_req_buffer_q        <= BUF_ACT_SRC;
      rd_req_lane_valid_q    <= 4'b0;
      rd_req_addr_q          <= '0;
      rd_outstanding_q       <= 1'b0;
      rd_rsp_owner_q         <= RD_OWNER_NONE;
      wr_req_pending_q       <= 1'b0;
      wr_req_owner_q         <= WR_OWNER_NONE;
      wr_req_buffer_q        <= BUF_ACT_SRC;
      wr_req_lane_valid_q    <= 4'b0;
      wr_req_addr_q          <= '0;
      wr_req_data_q          <= '0;
      wr_outstanding_q       <= 1'b0;
      wr_rsp_owner_q         <= WR_OWNER_NONE;
      error_event_valid_o    <= 1'b0;
      error_event_o          <= '0;
    end else begin
      if (error_event_valid_o && error_event_ready_i) begin
        error_event_valid_o <= 1'b0;
      end

      if (selected_rd_fire) begin
        rd_req_pending_q    <= 1'b1;
        rd_req_owner_q      <= read_owner_i;
        rd_req_buffer_q     <= selected_rd_buffer;
        rd_req_lane_valid_q <= selected_rd_lane_valid;
        rd_req_addr_q       <= selected_rd_addr;
      end
      if (spad_rd_req_fire) begin
        rd_req_pending_q <= 1'b0;
        rd_outstanding_q <= 1'b1;
        rd_rsp_owner_q   <= rd_req_owner_q;
      end
      if (spad_rd_rsp_fire) begin
        rd_outstanding_q <= 1'b0;
        rd_rsp_owner_q   <= RD_OWNER_NONE;
      end

      if (selected_wr_fire) begin
        wr_req_pending_q    <= 1'b1;
        wr_req_owner_q      <= write_owner_i;
        wr_req_buffer_q     <= selected_wr_buffer;
        wr_req_lane_valid_q <= selected_wr_lane_valid;
        wr_req_addr_q       <= selected_wr_addr;
        wr_req_data_q       <= selected_wr_data;
      end
      if (spad_wr_fire) begin
        wr_req_pending_q <= 1'b0;
        wr_outstanding_q <= 1'b1;
        wr_rsp_owner_q   <= wr_req_owner_q;
      end
      if (spad_wr_commit_i || spad_wr_bounds_error_i) begin
        wr_outstanding_q <= 1'b0;
        wr_rsp_owner_q   <= WR_OWNER_NONE;
      end

      if (fault_now && (!error_event_valid_o || error_event_ready_i)) begin
        error_event_valid_o          <= 1'b1;
        error_event_o.code           <= NPU_ERR_INTERNAL;
        error_event_o.desc_index     <= active_desc_index_i;
        error_event_o.controller_state <= controller_state_i;
        error_event_o.detail         <= fault_detail;
        error_event_o.address        <= fault_diagnostic;
      end
    end
  end

endmodule
