`timescale 1ns/1ps

// AXI4 master bridge for the ABI2 core's fixed input/output streams.
//
// The production profile reads 4,040 packed A8 bytes and writes exactly two
// full-width beats (12 logits plus four zero bytes).  Bursts are limited to 16
// beats, never cross 4 KiB, and at most one AXI transaction is outstanding.
// The result channel is held until software acknowledges the architectural
// completion; a successful result is not raised before the final AXI B beat.
module abi2_axi_dma #(
  parameter int unsigned INPUT_BYTES_P     = 4040,
  parameter int unsigned OUTPUT_BYTES_P    = 16,
  parameter int unsigned MAX_BURST_BEATS_P = 16
) (
  input  logic                                      clk_i,
  input  logic                                      rst_ni,
  input  logic                                      flush_i,

  input  logic                                      job_valid_i,
  output logic                                      job_ready_o,
  input  logic [63:0]                               job_input_addr_i,
  input  logic [63:0]                               job_output_addr_i,
  input  logic                                      abort_i,

  // A failing core completion can arrive before the input phase (for example,
  // after preflight).  It cancels an unissued DMA or drains an issued read.
  input  logic                                      core_completion_valid_i,
  input  logic                                      core_completion_success_i,

  output logic                                      input_valid_o,
  input  logic                                      input_ready_i,
  output logic [63:0]                               input_data_o,
  output logic [7:0]                                input_keep_o,
  output logic                                      input_last_o,

  input  logic                                      output_valid_i,
  output logic                                      output_ready_o,
  input  logic [63:0]                               output_data_i,
  input  logic [7:0]                                output_keep_i,
  input  logic                                      output_last_i,

  output logic                                      result_valid_o,
  input  logic                                      result_ready_i,
  output abi2_runtime_pkg::abi2_runtime_error_t     result_error_o,
  output logic [63:0]                               result_error_address_o,
  output logic                                      transport_abort_o,
  output logic                                      busy_o,
  output logic                                      axi_outstanding_o,

  output logic [0:0]                                m_axi_arid,
  output logic [63:0]                               m_axi_araddr,
  output logic [7:0]                                m_axi_arlen,
  output logic [2:0]                                m_axi_arsize,
  output logic [1:0]                                m_axi_arburst,
  output logic                                      m_axi_arlock,
  output logic [3:0]                                m_axi_arcache,
  output logic [2:0]                                m_axi_arprot,
  output logic [3:0]                                m_axi_arqos,
  output logic                                      m_axi_arvalid,
  input  logic                                      m_axi_arready,
  input  logic [0:0]                                m_axi_rid,
  input  logic [63:0]                               m_axi_rdata,
  input  logic [1:0]                                m_axi_rresp,
  input  logic                                      m_axi_rlast,
  input  logic                                      m_axi_rvalid,
  output logic                                      m_axi_rready,

  output logic [0:0]                                m_axi_awid,
  output logic [63:0]                               m_axi_awaddr,
  output logic [7:0]                                m_axi_awlen,
  output logic [2:0]                                m_axi_awsize,
  output logic [1:0]                                m_axi_awburst,
  output logic                                      m_axi_awlock,
  output logic [3:0]                                m_axi_awcache,
  output logic [2:0]                                m_axi_awprot,
  output logic [3:0]                                m_axi_awqos,
  output logic                                      m_axi_awvalid,
  input  logic                                      m_axi_awready,
  output logic [63:0]                               m_axi_wdata,
  output logic [7:0]                                m_axi_wstrb,
  output logic                                      m_axi_wlast,
  output logic                                      m_axi_wvalid,
  input  logic                                      m_axi_wready,
  input  logic [0:0]                                m_axi_bid,
  input  logic [1:0]                                m_axi_bresp,
  input  logic                                      m_axi_bvalid,
  output logic                                      m_axi_bready
);
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;

  localparam logic [1:0] AXI_RESP_OKAY = 2'b00;
  localparam int unsigned INPUT_BEATS  = INPUT_BYTES_P / 8;
  localparam int unsigned OUTPUT_BEATS = OUTPUT_BYTES_P / 8;

  localparam logic [7:0] DETAIL_READ_RID       = 8'h11;
  localparam logic [7:0] DETAIL_READ_RLAST     = 8'h12;
  localparam logic [7:0] DETAIL_READ_RRESP     = 8'h13;
  localparam logic [7:0] DETAIL_WRITE_KEEP     = 8'h21;
  localparam logic [7:0] DETAIL_WRITE_LAST     = 8'h22;
  localparam logic [7:0] DETAIL_WRITE_PADDING  = 8'h23;
  localparam logic [7:0] DETAIL_WRITE_BID      = 8'h24;
  localparam logic [7:0] DETAIL_WRITE_BRESP    = 8'h25;

  typedef enum logic [3:0] {
    ST_IDLE,
    ST_WAIT_INPUT,
    ST_READ_ADDR,
    ST_READ_DATA,
    ST_TERMINATE_INPUT,
    ST_DRAIN_READ,
    ST_WAIT_OUTPUT,
    ST_WRITE_ADDR,
    ST_WRITE_DATA,
    ST_WRITE_RESP,
    ST_DROP_OUTPUT,
    ST_RESULT,
    ST_DRAIN_WRITE
  } state_e;

  state_e state_q;
  logic [63:0] read_addr_q;
  logic [31:0] read_remaining_q;
  logic [4:0]  read_burst_beats_q;
  logic [4:0]  read_burst_index_q;
  logic [63:0] write_addr_q;
  logic [7:0]  write_remaining_q;
  logic [4:0]  write_burst_beats_q;
  logic [4:0]  write_burst_index_q;
  logic        w_hold_valid_q;
  logic [63:0] w_hold_data_q;
  logic [7:0]  w_hold_strb_q;
  logic        cancel_q;
  logic        drain_after_terminate_q;
  logic        poison_result_reported_q;
  logic        write_response_pending_q;
  logic        write_frame_done_q;
  abi2_runtime_error_t result_error_q;
  logic [63:0] result_error_address_q;

  logic read_expected_burst_last;
  logic read_expected_command_last;
  logic read_id_fault;
  logic read_last_fault;
  logic read_resp_fault;
  logic read_fault;
  logic write_expected_command_last;
  logic write_keep_fault;
  logic write_last_fault;
  logic write_padding_fault;
  logic write_stream_fault;
  logic b_id_fault;
  logic b_resp_fault;
  logic core_failed;

  wire job_fire = job_valid_i && job_ready_o;
  wire ar_fire  = m_axi_arvalid && m_axi_arready;
  wire r_fire   = m_axi_rvalid && m_axi_rready;
  wire aw_fire  = m_axi_awvalid && m_axi_awready;
  wire w_fire   = m_axi_wvalid && m_axi_wready;
  wire b_fire   = m_axi_bvalid && m_axi_bready;
  wire output_fire = output_valid_i && output_ready_o;

  function automatic logic [4:0] select_burst_beats(
    input logic [63:0] address,
    input logic [31:0] remaining_beats
  );
    logic [9:0]  beats_to_boundary;
    logic [31:0] selected;
    begin
      beats_to_boundary = 10'd512 - {1'b0, address[11:3]};
      selected = (remaining_beats < MAX_BURST_BEATS_P) ?
                 remaining_beats : MAX_BURST_BEATS_P;
      if (beats_to_boundary < selected)
        selected = beats_to_boundary;
      select_burst_beats = selected[4:0];
    end
  endfunction

  assign core_failed = core_completion_valid_i &&
                       !core_completion_success_i;
  assign job_ready_o = rst_ni && !flush_i && (state_q == ST_IDLE);
  assign busy_o = rst_ni && !flush_i && (state_q != ST_IDLE);
  assign result_valid_o = rst_ni && !flush_i &&
      ((state_q == ST_RESULT) ||
       ((state_q == ST_DRAIN_READ) && !poison_result_reported_q) ||
       ((state_q == ST_DRAIN_WRITE) && write_frame_done_q &&
        !poison_result_reported_q));
  assign result_error_o = result_error_q;
  assign result_error_address_o = result_error_address_q;
  assign transport_abort_o = rst_ni && !flush_i && (state_q != ST_IDLE) &&
      (result_error_q.error_class != ABI2_RUNTIME_ERROR_NONE);

  assign axi_outstanding_o = rst_ni && !flush_i &&
      ((state_q == ST_READ_DATA) ||
       (state_q == ST_DRAIN_READ) ||
       ((state_q == ST_TERMINATE_INPUT) && drain_after_terminate_q) ||
       (state_q == ST_WRITE_DATA) ||
       (state_q == ST_WRITE_RESP) ||
       ((state_q == ST_DRAIN_WRITE) && write_response_pending_q));

  assign read_expected_burst_last =
      read_burst_index_q == (read_burst_beats_q - 1'b1);
  assign read_expected_command_last =
      read_expected_burst_last &&
      (read_remaining_q == read_burst_beats_q);
  assign read_id_fault   = m_axi_rid != 1'b0;
  assign read_last_fault = m_axi_rlast != read_expected_burst_last;
  assign read_resp_fault = m_axi_rresp != AXI_RESP_OKAY;
  assign read_fault = read_id_fault || read_last_fault || read_resp_fault;

  // A cancelled partial input frame still needs an in-band LAST.  The core's
  // input loader enters a drain state on soft abort and cannot become
  // quiescent until it observes that boundary.
  assign input_valid_o = rst_ni && !flush_i &&
      (((state_q == ST_READ_DATA) && m_axi_rvalid && !cancel_q &&
        !abort_i && !core_failed && !read_fault) ||
       (state_q == ST_TERMINATE_INPUT));
  assign input_data_o = (state_q == ST_TERMINATE_INPUT) ? 64'b0 :
                                                               m_axi_rdata;
  assign input_keep_o = (state_q == ST_TERMINATE_INPUT) ? 8'b0 : 8'hff;
  assign input_last_o = (state_q == ST_TERMINATE_INPUT) ? 1'b1 :
                                                read_expected_command_last;

  // Once cancellation or a bad R beat is observed, consume the remainder of
  // the accepted burst locally.  Correct data is backpressured by the core.
  assign m_axi_rready = rst_ni && !flush_i &&
      (((state_q == ST_READ_DATA) &&
        ((cancel_q || abort_i || core_failed || read_fault) ?
         1'b1 : input_ready_i)) ||
       (state_q == ST_DRAIN_READ));

  assign write_expected_command_last =
      (write_remaining_q == (write_burst_index_q + 1'b1));
  assign write_keep_fault = output_keep_i != 8'hff;
  assign write_last_fault =
      output_last_i != write_expected_command_last;
  assign write_padding_fault = write_expected_command_last &&
                               (output_data_i[63:32] != 32'b0);
  assign write_stream_fault = write_keep_fault || write_last_fault ||
                              write_padding_fault;

  // AW is issued only after the core presents the first beat, avoiding an
  // address transaction that remains outstanding throughout compute.
  assign output_ready_o = rst_ni && !flush_i &&
      (((state_q == ST_WRITE_DATA) && !w_hold_valid_q && !cancel_q &&
        !abort_i && !core_failed) || (state_q == ST_DROP_OUTPUT) ||
       ((state_q == ST_DRAIN_WRITE) && !write_frame_done_q));

  assign m_axi_wvalid = rst_ni && !flush_i && (state_q == ST_WRITE_DATA) &&
                         w_hold_valid_q;
  assign m_axi_wdata = w_hold_data_q;
  assign m_axi_wstrb = w_hold_strb_q;
  assign m_axi_wlast = m_axi_wvalid &&
      (write_burst_index_q == (write_burst_beats_q - 1'b1));

  assign m_axi_arid    = 1'b0;
  assign m_axi_araddr  = read_addr_q;
  assign m_axi_arlen   = {3'b0, (read_burst_beats_q - 1'b1)};
  assign m_axi_arsize  = 3'd3;
  assign m_axi_arburst = 2'b01;
  assign m_axi_arlock  = 1'b0;
  assign m_axi_arcache = 4'b0011;
  assign m_axi_arprot  = 3'b000;
  assign m_axi_arqos   = 4'b0000;
  assign m_axi_arvalid = rst_ni && !flush_i &&
                         (state_q == ST_READ_ADDR);

  assign m_axi_awid    = 1'b0;
  assign m_axi_awaddr  = write_addr_q;
  assign m_axi_awlen   = {3'b0, (write_burst_beats_q - 1'b1)};
  assign m_axi_awsize  = 3'd3;
  assign m_axi_awburst = 2'b01;
  assign m_axi_awlock  = 1'b0;
  assign m_axi_awcache = 4'b0011;
  assign m_axi_awprot  = 3'b000;
  assign m_axi_awqos   = 4'b0000;
  assign m_axi_awvalid = rst_ni && !flush_i &&
                         (state_q == ST_WRITE_ADDR);
  assign m_axi_bready  = rst_ni && !flush_i &&
      ((state_q == ST_WRITE_RESP) ||
       ((state_q == ST_DRAIN_WRITE) && write_response_pending_q));

  assign b_id_fault   = m_axi_bid != 1'b0;
  assign b_resp_fault = m_axi_bresp != AXI_RESP_OKAY;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q                  <= ST_IDLE;
      read_addr_q              <= 64'b0;
      read_remaining_q         <= 32'b0;
      read_burst_beats_q       <= 5'b0;
      read_burst_index_q       <= 5'b0;
      write_addr_q             <= 64'b0;
      write_remaining_q        <= 8'b0;
      write_burst_beats_q      <= 5'b0;
      write_burst_index_q      <= 5'b0;
      w_hold_valid_q           <= 1'b0;
      w_hold_data_q            <= 64'b0;
      w_hold_strb_q            <= 8'b0;
      cancel_q                 <= 1'b0;
      drain_after_terminate_q  <= 1'b0;
      poison_result_reported_q <= 1'b0;
      write_response_pending_q <= 1'b0;
      write_frame_done_q       <= 1'b0;
      result_error_q           <= '0;
      result_error_address_q   <= 64'b0;
    end else if (flush_i) begin
      // Hard flush belongs to the same recovery domain as the AXI fabric.
      // Software must use abort_i when an independently running fabric cannot
      // be synchronously cancelled.
      state_q                  <= ST_IDLE;
      read_addr_q              <= 64'b0;
      read_remaining_q         <= 32'b0;
      read_burst_beats_q       <= 5'b0;
      read_burst_index_q       <= 5'b0;
      write_addr_q             <= 64'b0;
      write_remaining_q        <= 8'b0;
      write_burst_beats_q      <= 5'b0;
      write_burst_index_q      <= 5'b0;
      w_hold_valid_q           <= 1'b0;
      w_hold_data_q            <= 64'b0;
      w_hold_strb_q            <= 8'b0;
      cancel_q                 <= 1'b0;
      drain_after_terminate_q  <= 1'b0;
      poison_result_reported_q <= 1'b0;
      write_response_pending_q <= 1'b0;
      write_frame_done_q       <= 1'b0;
      result_error_q           <= '0;
      result_error_address_q   <= 64'b0;
    end else begin
      unique case (state_q)
        ST_IDLE: begin
          if (job_fire) begin
            read_addr_q            <= job_input_addr_i;
            read_remaining_q       <= INPUT_BEATS;
            read_burst_beats_q     <= select_burst_beats(
                job_input_addr_i, INPUT_BEATS);
            read_burst_index_q     <= 5'b0;
            write_addr_q           <= job_output_addr_i;
            write_remaining_q      <= OUTPUT_BEATS;
            write_burst_beats_q    <= select_burst_beats(
                job_output_addr_i, OUTPUT_BEATS);
            write_burst_index_q    <= 5'b0;
            w_hold_valid_q         <= 1'b0;
            w_hold_data_q          <= 64'b0;
            w_hold_strb_q          <= 8'b0;
            cancel_q               <= 1'b0;
            drain_after_terminate_q <= 1'b0;
            poison_result_reported_q <= 1'b0;
            write_response_pending_q <= 1'b0;
            write_frame_done_q <= 1'b0;
            result_error_q         <= '0;
            result_error_address_q <= 64'b0;
            state_q                <= ST_WAIT_INPUT;
          end
        end

        ST_WAIT_INPUT: begin
          if (abort_i || core_failed) begin
            cancel_q <= 1'b1;
            // input_ready_i is only asserted after the loader has accepted
            // its command.  In that case close the just-opened frame.
            state_q  <= input_ready_i ? ST_TERMINATE_INPUT : ST_RESULT;
          end else if (input_ready_i) begin
            // Core readiness marks the post-preflight input phase.
            state_q <= ST_READ_ADDR;
          end
        end

        ST_READ_ADDR: begin
          // Once ARVALID has been presented, hold it through handshake even
          // if cancellation arrives.  The accepted burst is then drained.
          if (abort_i || core_failed)
            cancel_q <= 1'b1;
          if (ar_fire) begin
            read_burst_index_q <= 5'b0;
            state_q            <= ST_READ_DATA;
          end
        end

        ST_READ_DATA: begin
          if (abort_i || core_failed)
            cancel_q <= 1'b1;

          if (r_fire) begin
            if (read_fault &&
                (result_error_q.error_class == ABI2_RUNTIME_ERROR_NONE)) begin
              result_error_q.error_class <= ABI2_RUNTIME_ERROR_PROTOCOL;
              result_error_q.detail <= read_id_fault ? DETAIL_READ_RID :
                                       (read_last_fault ? DETAIL_READ_RLAST :
                                                          DETAIL_READ_RRESP);
              result_error_q.descriptor_index <= '0;
              result_error_address_q <= read_addr_q +
                  ({{59{1'b0}}, read_burst_index_q} << 3);
              cancel_q <= 1'b1;
            end

            if (cancel_q || abort_i || core_failed || read_fault) begin
              if (read_id_fault) begin
                // A foreign RID is not progress or a terminal boundary for
                // our outstanding AR. Stop core input without advancing the
                // burst index; retain ownership until matching LAST / flush.
                drain_after_terminate_q <= 1'b1;
                state_q <= ST_TERMINATE_INPUT;
              end else if (read_expected_burst_last && !m_axi_rlast) begin
                // AxLEN+1 beats have arrived but the slave has not closed the
                // transaction.  Quiesce the core, then retain AXI ownership
                // until a late RLAST or common-domain hard flush arrives.
                drain_after_terminate_q <= 1'b1;
                state_q <= ST_TERMINATE_INPUT;
              end else if (m_axi_rlast) begin
                state_q <= ST_TERMINATE_INPUT;
              end else begin
                read_burst_index_q <= read_burst_index_q + 1'b1;
              end
            end else if (read_expected_burst_last) begin
              if (read_remaining_q == read_burst_beats_q) begin
                state_q <= ST_WAIT_OUTPUT;
              end else begin
                read_addr_q <= read_addr_q +
                    ({{59{1'b0}}, read_burst_beats_q} << 3);
                read_remaining_q <= read_remaining_q - read_burst_beats_q;
                read_burst_beats_q <= select_burst_beats(
                    read_addr_q +
                        ({{59{1'b0}}, read_burst_beats_q} << 3),
                    read_remaining_q - read_burst_beats_q);
                read_burst_index_q <= 5'b0;
                state_q <= ST_READ_ADDR;
              end
            end else begin
              read_burst_index_q <= read_burst_index_q + 1'b1;
            end
          end
        end

        ST_TERMINATE_INPUT: begin
          // The transport fault itself soft-aborts the core.  Once the core
          // has published its completion, child_flush has already discarded
          // the input-loader frame, so input_ready_i can legally remain low
          // forever.  In that case there is no receiver left for the empty
          // LAST and the held core completion is the safe termination proof.
          if ((input_valid_o && input_ready_i) || core_completion_valid_i)
            state_q <= drain_after_terminate_q ? ST_DRAIN_READ : ST_RESULT;
        end

        ST_DRAIN_READ: begin
          // Publish the fault once so software can diagnose/reset the fabric,
          // but never return job_ready while the malformed read remains open.
          if (result_valid_o && result_ready_i)
            poison_result_reported_q <= 1'b1;

          // D10: only the owned ID can close a poisoned read. Discard
          // mismatched-ID beats without replacing the latched first error.
          if (r_fire && m_axi_rlast && !read_id_fault) begin
            drain_after_terminate_q <= 1'b0;
            if (poison_result_reported_q ||
                (result_valid_o && result_ready_i)) begin
              poison_result_reported_q <= 1'b0;
              cancel_q <= 1'b0;
              result_error_q <= '0;
              result_error_address_q <= 64'b0;
              state_q <= ST_IDLE;
            end else begin
              state_q <= ST_RESULT;
            end
          end
        end

        ST_WAIT_OUTPUT: begin
          if (core_failed) begin
            cancel_q <= 1'b1;
            state_q  <= ST_RESULT;
          end else if (abort_i) begin
            cancel_q <= 1'b1;
            // The core guarantees that an output-phase abort still closes
            // the two-beat frame.  Keep READY available even if beat zero is
            // not visible in this cycle.
            state_q  <= ST_DROP_OUTPUT;
          end else if (output_valid_i) begin
            state_q <= ST_WRITE_ADDR;
          end
        end

        ST_WRITE_ADDR: begin
          // AW is held until accepted.  A late cancel is remembered and the
          // resulting write burst is completed with zero-strobe padding.
          if (abort_i || core_failed)
            cancel_q <= 1'b1;
          if (aw_fire) begin
            write_burst_index_q <= 5'b0;
            w_hold_valid_q <= 1'b0;
            state_q <= ST_WRITE_DATA;
          end
        end

        ST_WRITE_DATA: begin
          if (abort_i || core_failed)
            cancel_q <= 1'b1;

          // Register every W payload before asserting WVALID.  This keeps
          // WDATA/WSTRB/WLAST stable if cancellation arrives under WREADY
          // backpressure.
          if (!w_hold_valid_q) begin
            if (cancel_q || abort_i || core_failed) begin
              w_hold_valid_q <= 1'b1;
              w_hold_data_q  <= 64'b0;
              w_hold_strb_q  <= 8'b0;
            end else if (output_fire) begin
              w_hold_valid_q <= 1'b1;
              // A malformed core beat is consumed to preserve stream
              // ownership but must not corrupt the architectural output.
              w_hold_data_q  <= write_stream_fault ? 64'b0 : output_data_i;
              w_hold_strb_q  <= write_stream_fault ? 8'b0 : output_keep_i;
              if (write_stream_fault &&
                  (result_error_q.error_class ==
                   ABI2_RUNTIME_ERROR_NONE)) begin
                result_error_q.error_class <= ABI2_RUNTIME_ERROR_PROTOCOL;
                result_error_q.detail <= write_keep_fault ?
                    DETAIL_WRITE_KEEP : (write_last_fault ?
                    DETAIL_WRITE_LAST : DETAIL_WRITE_PADDING);
                result_error_q.descriptor_index <= '0;
                result_error_address_q <= write_addr_q +
                    ({{59{1'b0}}, write_burst_index_q} << 3);
                cancel_q <= 1'b1;
              end
            end
          end

          if (w_fire) begin
            w_hold_valid_q <= 1'b0;
            if (write_burst_index_q == (write_burst_beats_q - 1'b1)) begin
              state_q <= ST_WRITE_RESP;
            end else begin
              write_burst_index_q <= write_burst_index_q + 1'b1;
            end
          end
        end

        ST_WRITE_RESP: begin
          if (abort_i || core_failed)
            cancel_q <= 1'b1;

          if (b_fire) begin
            if ((b_id_fault || b_resp_fault) &&
                (result_error_q.error_class == ABI2_RUNTIME_ERROR_NONE)) begin
              result_error_q.error_class <= ABI2_RUNTIME_ERROR_PROTOCOL;
              result_error_q.detail <= b_id_fault ? DETAIL_WRITE_BID :
                                                     DETAIL_WRITE_BRESP;
              result_error_q.descriptor_index <= '0;
              result_error_address_q <= write_addr_q;
              cancel_q <= 1'b1;
            end

            if (b_id_fault) begin
              // D12: a foreign B is not completion of our accepted AW.
              // Core closure, matching response and result consumption are
              // independent; retain ownership until all required work ends.
              cancel_q <= 1'b1;
              write_response_pending_q <= 1'b1;
              write_frame_done_q <= core_completion_valid_i;
              poison_result_reported_q <= 1'b0;
              state_q <= ST_DRAIN_WRITE;
            end else if (write_remaining_q == write_burst_beats_q) begin
              if (cancel_q || abort_i || core_failed || b_id_fault ||
                  b_resp_fault)
                state_q <= core_completion_valid_i ? ST_RESULT :
                                                        ST_DROP_OUTPUT;
              else
                state_q <= ST_RESULT;
            end else begin
              write_addr_q <= write_addr_q +
                  ({{59{1'b0}}, write_burst_beats_q} << 3);
              write_remaining_q <=
                  write_remaining_q - write_burst_beats_q;
              write_burst_beats_q <= select_burst_beats(
                  write_addr_q +
                      ({{59{1'b0}}, write_burst_beats_q} << 3),
                  write_remaining_q - write_burst_beats_q);
              write_burst_index_q <= 5'b0;
              if (cancel_q || abort_i || core_failed || b_id_fault ||
                  b_resp_fault)
                state_q <= ST_DROP_OUTPUT;
              else
                state_q <= ST_WRITE_ADDR;
            end
          end
        end

        ST_DRAIN_WRITE: begin
          if ((output_fire && output_last_i) || core_completion_valid_i)
            write_frame_done_q <= 1'b1;
          if (b_fire && !b_id_fault)
            write_response_pending_q <= 1'b0;
          if (result_valid_o && result_ready_i)
            poison_result_reported_q <= 1'b1;

          // Repeated foreign IDs are discarded without overwriting first
          // error. Matching BRESP only closes the failed transaction; it
          // never upgrades the old result or starts another split burst.
          if ((!write_response_pending_q || (b_fire && !b_id_fault)) &&
              write_frame_done_q &&
              (poison_result_reported_q || (result_valid_o && result_ready_i))) begin
            write_frame_done_q <= 1'b0;
            poison_result_reported_q <= 1'b0;
            cancel_q <= 1'b0;
            result_error_q <= '0;
            result_error_address_q <= 64'b0;
            state_q <= ST_IDLE;
          end
        end

        ST_DROP_OUTPUT: begin
          if ((output_valid_i && output_ready_o && output_last_i) ||
              core_completion_valid_i)
            state_q <= ST_RESULT;
        end

        ST_RESULT: begin
          if (result_valid_o && result_ready_i) begin
            cancel_q               <= 1'b0;
            result_error_q         <= '0;
            result_error_address_q <= 64'b0;
            drain_after_terminate_q <= 1'b0;
            poison_result_reported_q <= 1'b0;
            state_q <= ST_IDLE;
          end
        end

        default: begin
          result_error_q.error_class <= ABI2_RUNTIME_ERROR_INTERNAL;
          result_error_q.detail <= 8'hff;
          result_error_q.descriptor_index <= '0;
          result_error_address_q <= 64'b0;
          cancel_q <= 1'b1;
          state_q <= ST_RESULT;
        end
      endcase
    end
  end

endmodule
