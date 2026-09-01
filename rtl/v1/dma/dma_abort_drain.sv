`timescale 1ns/1ps

module dma_abort_drain #(
  parameter int unsigned WRITE_BYTES = kws_npu_pkg::OUTPUT_BYTES
) (
  input  logic        clk_i,
  input  logic        rst_ni,
  input  logic        abort_i,
  input  logic        read_discard_i,
  input  logic        write_fault_i,
  input  logic        read_active_i,
  input  logic        write_active_i,

  // DMA read stream input and original input_loader stream output.
  input  logic        dma_read_valid_i,
  output logic        dma_read_ready_o,
  input  logic [63:0] dma_read_data_i,
  input  logic        dma_read_last_i,
  output logic        loader_read_valid_o,
  input  logic        loader_read_ready_i,
  output logic [63:0] loader_read_data_o,
  output logic        loader_read_last_o,

  // Original output_writer stream input and DMA write stream output.
  input  logic        writer_write_valid_i,
  output logic        writer_write_ready_o,
  input  logic [63:0] writer_write_data_i,
  input  logic [7:0]  writer_write_strb_i,
  input  logic        writer_write_last_i,
  output logic        dma_write_valid_o,
  input  logic        dma_write_ready_i,
  output logic [63:0] dma_write_data_o,
  output logic [7:0]  dma_write_strb_o,
  output logic        dma_write_last_o,

  output logic        read_discard_active_o,
  output logic        read_drain_done_o,
  output logic        write_pad_active_o,
  output logic        write_pad_done_o,
  output logic        write_last_error_o,
  output logic [2:0]  write_beats_sent_o
);
  localparam int unsigned WRITE_BEATS = WRITE_BYTES / 8;

  logic read_discard_q;
  logic abort_prev_q;
  logic read_discard_prev_q;
  logic read_discard_trigger;
  logic read_discard_effective;

  logic write_active_prev_q;
  logic write_pad_q;
  logic write_pad_used_q;
  logic write_complete_q;
  logic [2:0] write_beats_sent_q;
  logic write_hold_valid_q;
  logic [63:0] write_hold_data_q;
  logic [7:0] write_hold_strb_q;
  logic write_hold_last_q;
  logic write_fault_trigger;
  logic writer_write_fire;
  logic dma_write_fire;

  initial begin
    if ((WRITE_BYTES == 0) || ((WRITE_BYTES % 8) != 0) ||
        (WRITE_BEATS > 7)) begin
      $fatal(1, "dma_abort_drain requires 1..7 full-width write beats");
    end
  end

  assign read_discard_trigger = read_active_i &&
      ((abort_i && !abort_prev_q) ||
       (read_discard_i && !read_discard_prev_q));
  assign read_discard_effective = read_discard_q ||
                                  read_discard_trigger;
  assign read_discard_active_o = read_discard_effective;

  assign loader_read_valid_o = rst_ni && read_active_i &&
                               !read_discard_effective &&
                               dma_read_valid_i;
  assign loader_read_data_o  = dma_read_data_i;
  assign loader_read_last_o  = dma_read_last_i;
  // Once drain starts it owns the stream through last, even if the sequencer
  // has already dropped read_active_i while leaving the DMA command alive.
  assign dma_read_ready_o = rst_ni &&
      (read_discard_effective ||
       (read_active_i && loader_read_ready_i));

  assign write_fault_trigger = write_active_i && write_active_prev_q &&
                               !write_complete_q &&
                               (write_fault_i || abort_i);

  // An input beat is accepted only into an empty holding register.  The
  // current beat can therefore never change when the DMA applies backpressure.
  assign writer_write_ready_o = rst_ni && write_active_i &&
                                write_active_prev_q &&
                                !write_complete_q && !write_pad_q &&
                                !write_fault_trigger &&
                                !write_hold_valid_q;
  assign writer_write_fire = writer_write_valid_i && writer_write_ready_o;

  // Padding is a command-completion obligation and therefore survives an
  // early drop of write_active_i after the fault has been captured.
  assign dma_write_valid_o = rst_ni &&
                             (write_active_i || write_pad_q) &&
                             write_hold_valid_q;
  assign dma_write_data_o  = write_hold_data_q;
  assign dma_write_strb_o  = write_hold_strb_q;
  assign dma_write_last_o  = write_hold_last_q;
  assign dma_write_fire    = dma_write_valid_o && dma_write_ready_i;

  assign write_pad_active_o = write_pad_q;
  assign write_beats_sent_o = write_beats_sent_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      read_discard_q      <= 1'b0;
      abort_prev_q        <= 1'b0;
      read_discard_prev_q <= 1'b0;
      read_drain_done_o   <= 1'b0;
    end else begin
      abort_prev_q        <= abort_i;
      read_discard_prev_q <= read_discard_i;
      read_drain_done_o   <= 1'b0;

      if (read_discard_trigger) begin
        read_discard_q <= 1'b1;
      end
      if (dma_read_valid_i && dma_read_ready_o &&
          read_discard_effective && dma_read_last_i) begin
        read_discard_q    <= 1'b0;
        read_drain_done_o <= 1'b1;
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      write_active_prev_q  <= 1'b0;
      write_pad_q          <= 1'b0;
      write_pad_used_q     <= 1'b0;
      write_complete_q     <= 1'b0;
      write_beats_sent_q   <= 3'b0;
      write_hold_valid_q   <= 1'b0;
      write_hold_data_q    <= 64'b0;
      write_hold_strb_q    <= 8'b0;
      write_hold_last_q    <= 1'b0;
      write_pad_done_o     <= 1'b0;
      write_last_error_o   <= 1'b0;
    end else begin
      write_active_prev_q <= write_active_i;
      write_pad_done_o    <= 1'b0;
      write_last_error_o  <= 1'b0;

      if (write_active_i && !write_active_prev_q) begin
        // A rising write_active starts a fresh fixed-size output command.
        write_pad_q        <= write_fault_i || abort_i;
        write_pad_used_q   <= write_fault_i || abort_i;
        write_complete_q   <= 1'b0;
        write_beats_sent_q <= 3'b0;
        write_hold_valid_q <= 1'b0;
        write_hold_data_q  <= 64'b0;
        write_hold_strb_q  <= 8'b0;
        write_hold_last_q  <= 1'b0;
      end else if (!write_active_i && !write_pad_q) begin
        // An idle, non-draining phase has no stream ownership.
        write_pad_q        <= 1'b0;
        write_pad_used_q   <= 1'b0;
        write_complete_q   <= 1'b0;
        write_beats_sent_q <= 3'b0;
        write_hold_valid_q <= 1'b0;
        write_hold_data_q  <= 64'b0;
        write_hold_strb_q  <= 8'b0;
        write_hold_last_q  <= 1'b0;
      end else begin
        if (write_fault_trigger) begin
          write_pad_q      <= 1'b1;
          write_pad_used_q <= 1'b1;
        end

        if (writer_write_fire) begin
          write_hold_valid_q <= 1'b1;
          write_hold_data_q  <= writer_write_data_i;
          write_hold_strb_q  <= writer_write_strb_i;
          write_hold_last_q  <=
              (write_beats_sent_q == (WRITE_BEATS - 1));
          if (writer_write_last_i !=
              (write_beats_sent_q == (WRITE_BEATS - 1))) begin
            write_last_error_o <= 1'b1;
            // An early writer last is repaired by padding the remainder.
            if (write_beats_sent_q != (WRITE_BEATS - 1)) begin
              write_pad_q      <= 1'b1;
              write_pad_used_q <= 1'b1;
            end
          end
        end else if (!write_hold_valid_q && write_pad_q &&
                     !write_complete_q) begin
          write_hold_valid_q <= 1'b1;
          write_hold_data_q  <= 64'b0;
          write_hold_strb_q  <= 8'b0;
          write_hold_last_q  <=
              (write_beats_sent_q == (WRITE_BEATS - 1));
        end

        if (dma_write_fire) begin
          write_hold_valid_q <= 1'b0;
          if (write_beats_sent_q == (WRITE_BEATS - 1)) begin
            write_beats_sent_q <= WRITE_BEATS;
            write_complete_q   <= 1'b1;
            write_pad_q        <= 1'b0;
            if (write_pad_used_q || write_pad_q) begin
              write_pad_done_o <= 1'b1;
            end
          end else begin
            write_beats_sent_q <= write_beats_sent_q + 1'b1;
          end
        end
      end
    end
  end

endmodule
