`timescale 1ns/1ps

module dma_abort_drain_tb;
  import kws_npu_pkg::*;

  localparam int unsigned WRITE_BEATS = OUTPUT_BYTES / 8;

  logic        clk_i;
  logic        rst_ni;
  logic        abort_i;
  logic        read_discard_i;
  logic        write_fault_i;
  logic        read_active_i;
  logic        write_active_i;

  logic        dma_read_valid_i;
  logic        dma_read_ready_o;
  logic [63:0] dma_read_data_i;
  logic        dma_read_last_i;
  logic        loader_read_valid_o;
  logic        loader_read_ready_i;
  logic [63:0] loader_read_data_o;
  logic        loader_read_last_o;

  logic        writer_write_valid_i;
  logic        writer_write_ready_o;
  logic [63:0] writer_write_data_i;
  logic [7:0]  writer_write_strb_i;
  logic        writer_write_last_i;
  logic        dma_write_valid_o;
  logic        dma_write_ready_i;
  logic [63:0] dma_write_data_o;
  logic [7:0]  dma_write_strb_o;
  logic        dma_write_last_o;

  logic       read_discard_active_o;
  logic       read_drain_done_o;
  logic       write_pad_active_o;
  logic       write_pad_done_o;
  logic       write_last_error_o;
  logic [2:0] write_beats_sent_o;

  logic        write_stalled_q;
  logic [63:0] write_stalled_data_q;
  logic [7:0]  write_stalled_strb_q;
  logic        write_stalled_last_q;
  integer      read_done_count;
  integer      write_pad_done_count;
  integer      write_last_error_count;

  dma_abort_drain dut (
    .clk_i,
    .rst_ni,
    .abort_i,
    .read_discard_i,
    .write_fault_i,
    .read_active_i,
    .write_active_i,
    .dma_read_valid_i,
    .dma_read_ready_o,
    .dma_read_data_i,
    .dma_read_last_i,
    .loader_read_valid_o,
    .loader_read_ready_i,
    .loader_read_data_o,
    .loader_read_last_o,
    .writer_write_valid_i,
    .writer_write_ready_o,
    .writer_write_data_i,
    .writer_write_strb_i,
    .writer_write_last_i,
    .dma_write_valid_o,
    .dma_write_ready_i,
    .dma_write_data_o,
    .dma_write_strb_o,
    .dma_write_last_o,
    .read_discard_active_o,
    .read_drain_done_o,
    .write_pad_active_o,
    .write_pad_done_o,
    .write_last_error_o,
    .write_beats_sent_o
  );

  always #5 clk_i = ~clk_i;

  task automatic check_cond(input logic condition, input string message);
    begin
      if (condition !== 1'b1) begin
        $fatal(1, "%s", message);
      end
    end
  endtask

  // A write beat must remain bit-for-bit stable until the DMA accepts it.
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      write_stalled_q      <= 1'b0;
      write_stalled_data_q <= 64'b0;
      write_stalled_strb_q <= 8'b0;
      write_stalled_last_q <= 1'b0;
    end else begin
      if (write_stalled_q) begin
        check_cond(dma_write_valid_o,
                   "DMA write valid dropped under backpressure");
        check_cond(dma_write_data_o == write_stalled_data_q,
                   "DMA write data changed under backpressure");
        check_cond(dma_write_strb_o == write_stalled_strb_q,
                   "DMA write strb changed under backpressure");
        check_cond(dma_write_last_o == write_stalled_last_q,
                   "DMA write last changed under backpressure");
      end

      write_stalled_q <= dma_write_valid_o && !dma_write_ready_i;
      if (dma_write_valid_o && !dma_write_ready_i) begin
        write_stalled_data_q <= dma_write_data_o;
        write_stalled_strb_q <= dma_write_strb_o;
        write_stalled_last_q <= dma_write_last_o;
      end
    end
  end

  always @(posedge clk_i) begin
    if (rst_ni) begin
      if (read_drain_done_o) begin
        read_done_count = read_done_count + 1;
      end
      if (write_pad_done_o) begin
        write_pad_done_count = write_pad_done_count + 1;
      end
      if (write_last_error_o) begin
        write_last_error_count = write_last_error_count + 1;
      end
    end
  end

  task automatic start_write_command;
    begin
      @(negedge clk_i);
      write_active_i = 1'b1;
      @(posedge clk_i);
      #1;
      check_cond(writer_write_ready_o,
                 "writer was not ready after command initialization");
      check_cond(write_beats_sent_o == 0,
                 "write count did not start at zero");
    end
  endtask

  task automatic stop_write_command;
    begin
      @(negedge clk_i);
      write_active_i = 1'b0;
      @(posedge clk_i);
      #1;
      check_cond(!writer_write_ready_o && !dma_write_valid_o,
                 "write stream remained active after command ended");
    end
  endtask

  task automatic send_writer_beat(
    input logic [63:0] data,
    input logic [7:0]  strb,
    input logic        last
  );
    begin
      @(negedge clk_i);
      writer_write_data_i  = data;
      writer_write_strb_i  = strb;
      writer_write_last_i  = last;
      writer_write_valid_i = 1'b1;
      while (!writer_write_ready_o) begin
        @(negedge clk_i);
      end
      @(posedge clk_i);
      @(negedge clk_i);
      writer_write_valid_i = 1'b0;
      writer_write_data_i  = 64'b0;
      writer_write_strb_i  = 8'b0;
      writer_write_last_i  = 1'b0;
    end
  endtask

  task automatic consume_dma_write(
    input logic [63:0] expected_data,
    input logic [7:0]  expected_strb,
    input logic        expected_last,
    input int unsigned stall_cycles
  );
    integer i;
    begin
      dma_write_ready_i = 1'b0;
      while (!dma_write_valid_o) begin
        @(negedge clk_i);
      end
      check_cond(dma_write_data_o == expected_data,
                 "unexpected DMA write data");
      check_cond(dma_write_strb_o == expected_strb,
                 "unexpected DMA write strb");
      check_cond(dma_write_last_o == expected_last,
                 "unexpected command-level write last");

      for (i = 0; i < stall_cycles; i = i + 1) begin
        @(posedge clk_i);
        #1;
        check_cond(dma_write_valid_o,
                   "DMA write valid disappeared during requested stall");
        check_cond(dma_write_data_o == expected_data,
                   "DMA write data changed during requested stall");
        check_cond(dma_write_strb_o == expected_strb,
                   "DMA write strb changed during requested stall");
        check_cond(dma_write_last_o == expected_last,
                   "DMA write last changed during requested stall");
      end

      @(negedge clk_i);
      dma_write_ready_i = 1'b1;
      #1;
      check_cond(dma_write_valid_o,
                 "DMA write valid missing before handshake");
      @(posedge clk_i);
      #1;
      @(negedge clk_i);
      dma_write_ready_i = 1'b0;
    end
  endtask

  task automatic pulse_write_fault;
    begin
      @(negedge clk_i);
      write_fault_i = 1'b1;
      #1;
      check_cond(!writer_write_ready_o,
                 "writer remained ready when write fault was asserted");
      @(posedge clk_i);
      #1;
      check_cond(write_pad_active_o,
                 "write fault did not enter padding state");
      @(negedge clk_i);
      write_fault_i = 1'b0;
    end
  endtask

  task automatic pulse_write_abort;
    begin
      @(negedge clk_i);
      abort_i = 1'b1;
      #1;
      check_cond(!writer_write_ready_o,
                 "writer remained ready when abort was asserted");
      @(posedge clk_i);
      #1;
      check_cond(write_pad_active_o,
                 "write abort did not enter padding state");
      @(negedge clk_i);
      abort_i = 1'b0;
    end
  endtask

  initial begin : test_sequence
    integer i;
    integer done_before;
    integer pad_before;
    integer last_error_before;
    logic [63:0] normal_data;

    clk_i                    = 1'b0;
    rst_ni                   = 1'b0;
    abort_i                  = 1'b0;
    read_discard_i           = 1'b0;
    write_fault_i            = 1'b0;
    read_active_i            = 1'b0;
    write_active_i           = 1'b0;
    dma_read_valid_i         = 1'b0;
    dma_read_data_i          = 64'b0;
    dma_read_last_i          = 1'b0;
    loader_read_ready_i      = 1'b0;
    writer_write_valid_i     = 1'b0;
    writer_write_data_i      = 64'b0;
    writer_write_strb_i      = 8'b0;
    writer_write_last_i      = 1'b0;
    dma_write_ready_i        = 1'b0;
    read_done_count          = 0;
    write_pad_done_count     = 0;
    write_last_error_count   = 0;

    repeat (3) @(posedge clk_i);
    #1;
    check_cond(!dma_read_ready_o && !loader_read_valid_o,
               "read outputs were active during reset");
    check_cond(!writer_write_ready_o && !dma_write_valid_o,
               "write outputs were active during reset");
    rst_ni = 1'b1;
    repeat (2) @(posedge clk_i);

    // Normal read pass-through must preserve ready/valid backpressure.
    @(negedge clk_i);
    read_active_i       = 1'b1;
    dma_read_data_i     = 64'h0123_4567_89ab_cdef;
    dma_read_last_i     = 1'b0;
    dma_read_valid_i    = 1'b1;
    loader_read_ready_i = 1'b0;
    #1;
    check_cond(loader_read_valid_o && !dma_read_ready_o,
               "normal read backpressure was not propagated");
    check_cond(loader_read_data_o == 64'h0123_4567_89ab_cdef,
               "normal read data was not forwarded");
    repeat (2) begin
      @(posedge clk_i);
      #1;
      check_cond(loader_read_valid_o && !dma_read_ready_o,
                 "normal read valid was not held while stalled");
      check_cond(loader_read_data_o == 64'h0123_4567_89ab_cdef,
                 "normal read data changed while stalled");
    end
    @(negedge clk_i);
    loader_read_ready_i = 1'b1;
    @(posedge clk_i);
    @(negedge clk_i);
    dma_read_valid_i = 1'b0;

    // A midstream loader error bypasses loader ready and drains through last.
    done_before = read_done_count;
    loader_read_ready_i = 1'b0;
    dma_read_data_i     = 64'h1111_2222_3333_4444;
    dma_read_last_i     = 1'b0;
    dma_read_valid_i    = 1'b1;
    #1;
    check_cond(loader_read_valid_o && !dma_read_ready_o,
               "pre-discard beat was not stalled at loader");
    @(negedge clk_i);
    read_discard_i = 1'b1;
    #1;
    check_cond(read_discard_active_o && dma_read_ready_o,
               "discard did not force DMA read ready");
    check_cond(!loader_read_valid_o,
               "discarded read beat leaked to loader");
    @(posedge clk_i);
    @(negedge clk_i);
    read_discard_i   = 1'b0;
    dma_read_valid_i = 1'b0;
    read_active_i    = 1'b0;

    for (i = 0; i < 2; i = i + 1) begin
      @(negedge clk_i);
      dma_read_data_i  = 64'h5000_0000_0000_0000 + i;
      dma_read_last_i  = (i == 1);
      dma_read_valid_i = 1'b1;
      #1;
      check_cond(dma_read_ready_o,
                 "read drain did not remain ready after phase release");
      check_cond(!loader_read_valid_o,
                 "read drain forwarded a discarded beat");
      @(posedge clk_i);
      #1;
      if (i == 1) begin
        check_cond(read_drain_done_o,
                   "read drain did not finish on discarded last");
      end
      @(negedge clk_i);
      dma_read_valid_i = 1'b0;
    end
    @(posedge clk_i);
    #1;
    check_cond(!read_drain_done_o && !read_discard_active_o,
               "read drain state did not clear after last");
    check_cond(read_done_count == (done_before + 1),
               "read drain done pulse count was incorrect");

    // The global abort input exercises the same lossless read-drain path.
    @(negedge clk_i);
    read_active_i = 1'b0;
    @(posedge clk_i);
    @(negedge clk_i);
    read_active_i    = 1'b1;
    dma_read_data_i  = 64'hdead_beef_0123_4567;
    dma_read_last_i  = 1'b1;
    dma_read_valid_i = 1'b1;
    abort_i          = 1'b1;
    #1;
    check_cond(dma_read_ready_o && !loader_read_valid_o,
               "abort did not discard the pending read beat");
    @(posedge clk_i);
    #1;
    check_cond(read_drain_done_o,
               "abort read drain did not finish on last");
    @(negedge clk_i);
    abort_i          = 1'b0;
    dma_read_valid_i = 1'b0;
    read_active_i    = 1'b0;

    // A healthy six-beat writer transfer is forwarded unchanged except that
    // command-level last is generated from the fixed byte count.
    start_write_command();
    for (i = 0; i < WRITE_BEATS; i = i + 1) begin
      normal_data = 64'ha000_0000_0000_0000 + i;
      send_writer_beat(normal_data, 8'hff, i == (WRITE_BEATS - 1));
      consume_dma_write(normal_data, 8'hff,
                        i == (WRITE_BEATS - 1), i % 3);
      check_cond(write_beats_sent_o == (i + 1),
                 "normal write handshake count was incorrect");
    end
    check_cond(!write_pad_done_o && !write_pad_active_o,
               "healthy write unexpectedly used padding");
    stop_write_command();

    // Fail after two actual DMA handshakes: exactly four zero-strobe beats
    // must be supplied, even when the DMA repeatedly applies backpressure.
    pad_before = write_pad_done_count;
    start_write_command();
    for (i = 0; i < 2; i = i + 1) begin
      normal_data = 64'hb000_0000_0000_0000 + i;
      send_writer_beat(normal_data, 8'hff, 1'b0);
      consume_dma_write(normal_data, 8'hff, 1'b0, i + 1);
    end
    check_cond(write_beats_sent_o == 2,
               "pre-fault write count was not two");
    pulse_write_fault();
    write_active_i = 1'b0;
    for (i = 2; i < WRITE_BEATS; i = i + 1) begin
      consume_dma_write(64'b0, 8'b0, i == (WRITE_BEATS - 1),
                        WRITE_BEATS - i);
    end
    check_cond(write_beats_sent_o == WRITE_BEATS,
               "padded write did not reach fixed command length");
    @(posedge clk_i);
    #1;
    check_cond(write_pad_done_count == (pad_before + 1),
               "padded write did not produce one done pulse");
    stop_write_command();

    // A normal beat accepted into the holding register before the fault must
    // survive unchanged; padding begins only after its downstream handshake.
    pad_before = write_pad_done_count;
    start_write_command();
    for (i = 0; i < 2; i = i + 1) begin
      normal_data = 64'hc000_0000_0000_0000 + i;
      send_writer_beat(normal_data, 8'hf0, 1'b0);
      consume_dma_write(normal_data, 8'hf0, 1'b0, 0);
    end
    normal_data = 64'hc000_0000_0000_00a5;
    dma_write_ready_i = 1'b0;
    send_writer_beat(normal_data, 8'h3c, 1'b0);
    check_cond(dma_write_valid_o &&
               (dma_write_data_o == normal_data) &&
               (dma_write_strb_o == 8'h3c),
               "held normal beat was not present before fault");
    pulse_write_fault();
    check_cond(dma_write_valid_o &&
               (dma_write_data_o == normal_data) &&
               (dma_write_strb_o == 8'h3c),
               "fault mutated an already accepted normal beat");
    consume_dma_write(normal_data, 8'h3c, 1'b0, 3);
    for (i = 3; i < WRITE_BEATS; i = i + 1) begin
      consume_dma_write(64'b0, 8'b0, i == (WRITE_BEATS - 1), 1);
    end
    @(posedge clk_i);
    #1;
    check_cond(write_pad_done_count == (pad_before + 1),
               "held-beat recovery did not complete padded command");
    stop_write_command();

    // Abort before the first writer beat pads the complete six-beat command.
    pad_before = write_pad_done_count;
    start_write_command();
    pulse_write_abort();
    write_active_i = 1'b0;
    for (i = 0; i < WRITE_BEATS; i = i + 1) begin
      consume_dma_write(64'b0, 8'b0, i == (WRITE_BEATS - 1), i % 2);
    end
    @(posedge clk_i);
    #1;
    check_cond(write_pad_done_count == (pad_before + 1),
               "write abort did not finish its padded command");
    stop_write_command();

    // An early writer last is diagnosed, but never shortens the DMA command.
    pad_before        = write_pad_done_count;
    last_error_before = write_last_error_count;
    start_write_command();
    normal_data = 64'hd000_0000_0000_0000;
    send_writer_beat(normal_data, 8'hff, 1'b1);
    consume_dma_write(normal_data, 8'hff, 1'b0, 2);
    for (i = 1; i < WRITE_BEATS; i = i + 1) begin
      consume_dma_write(64'b0, 8'b0, i == (WRITE_BEATS - 1), 0);
    end
    @(posedge clk_i);
    #1;
    check_cond(write_last_error_count == (last_error_before + 1),
               "early writer last was not diagnosed once");
    check_cond(write_pad_done_count == (pad_before + 1),
               "early writer last did not repair the command length");
    stop_write_command();

    // Asynchronous reset suppresses externally visible ready/valid even with
    // a normal beat waiting in the holding register.
    start_write_command();
    dma_write_ready_i = 1'b0;
    send_writer_beat(64'heeee_dddd_cccc_bbbb, 8'hff, 1'b0);
    check_cond(dma_write_valid_o,
               "reset test did not create a held output beat");
    @(negedge clk_i);
    rst_ni = 1'b0;
    #1;
    check_cond(!dma_read_ready_o && !loader_read_valid_o,
               "read output remained active after reset assertion");
    check_cond(!writer_write_ready_o && !dma_write_valid_o,
               "write output remained active after reset assertion");
    check_cond(!read_drain_done_o && !write_pad_done_o,
               "done pulse remained active after reset assertion");
    repeat (2) @(posedge clk_i);
    rst_ni = 1'b1;
    @(posedge clk_i);
    #1;
    check_cond(!dma_write_valid_o && (write_beats_sent_o == 0),
               "write state was not empty after reset");

    $display("dma_abort_drain_tb PASS");
    $finish;
  end

  initial begin
    #20000;
    $fatal(1, "dma_abort_drain_tb timeout");
  end

endmodule
