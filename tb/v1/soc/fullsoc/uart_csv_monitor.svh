  // Receive the actual UART TX pad, with start/data/stop checks. A byte is
  // witnessed only at the middle of a valid stop bit. This monitor is passive.
  localparam realtime UART_BIT_NS = 1000000000.0 / 115200.0;
  integer uart_capture;
  integer uart_bytes=0, uart_lines=0;
  integer uart_queue_peak=0, uart_dma_bytes=0, uart_actual_baud=0;
  integer uart_preceding_boot_bytes=0;
  logic uart_receiving=0;
  initial begin
    uart_capture=$fopen("uart_rx.hex", "w");
    if (!uart_capture) $fatal(1,"UART capture open failed");
  end
  always begin : capture_uart_tx
    logic [7:0] data;
    @(negedge w_pad_io[0]);
    if (npu_soc_rst_no && cpu_stage>=3) begin
      uart_receiving=1;
      #(UART_BIT_NS/2);
      if (w_pad_io[0] !== 1'b0) $fatal(1,"UART invalid start bit");
      for (int bit_no=0;bit_no<8;bit_no++) begin
        #UART_BIT_NS;
        data[bit_no]=w_pad_io[0];
      end
      #UART_BIT_NS;
      if ($isunknown(data) || w_pad_io[0] !== 1'b1) $fatal(1,"UART invalid data or stop bit");
      $fwrite(uart_capture,"%02x\n",data);
      uart_bytes++;
      if (data==8'h0a) uart_lines++;
      uart_receiving=0;
    end
  end
  task automatic check_uart_capture;
    if (WAKE_PATTERN==5) begin
      if(uart_receiving || uart_lines<2 || uart_bytes==0)
        $fatal(1,"UART command capture incomplete bytes=%0d lines=%0d",uart_bytes,uart_lines);
    end else begin
      if (uart_receiving || uart_lines<=2 || uart_bytes==0)
        $fatal(1,"UART capture incomplete bytes=%0d lines=%0d",uart_bytes,uart_lines);
    end
    if (uart_dma_bytes != uart_bytes-uart_preceding_boot_bytes ||
        uart_queue_peak<1 || uart_queue_peak>16 || uart_actual_baud!=114841)
      $fatal(1,"UART DMA/pad telemetry mismatch dma=%0d bytes=%0d peak=%0d baud=%0d",
             uart_dma_bytes,uart_bytes-uart_preceding_boot_bytes,uart_queue_peak,uart_actual_baud);
    uart_preceding_boot_bytes=uart_bytes;
    $fflush(uart_capture);
    $display("FULLSOC_UART_PAD_PASS bytes=%0d lines=%0d",uart_bytes,uart_lines);
    $display("FULLSOC_UART_DMA_PASS bytes=%0d queue_peak=%0d effective_baud=%0d",
             uart_dma_bytes,uart_queue_peak,uart_actual_baud);
  endtask
