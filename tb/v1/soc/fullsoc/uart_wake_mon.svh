  `define UART_PER `SOC.soc_peripherals_i
  int wake_reads=0, wake_commits=0, closing_requests=0, burst_wakes=0, verified_recloses=0;
  bit wake_pending=0, wait_for_audio=0, saw_closed_read=0, burst_open=0;
  realtime byte_start=0, stop_deadline=0;
  wire uart_leaf=`UART_PER.i_pulp_io.i_udma_subsystem.uart[0].i_udma_uart_wrap.periph_clk_i;
  realtime leaf_edge=0, stop_sample=0, cg_ack_off=0;
  bit closing_test=0, saw_old_ack_low=0, saw_opening=0;
  bit cg_ack_prior=0;
  int completed_collisions=0;
  wire root_ack=i_dut.i_per_root_gate.sys_open_ack_pipe[1];
  always @(posedge uart_leaf) leaf_edge=$realtime;
  always @(w_pad_io[0]) begin
    if(stop_sample>0 && $realtime>=stop_sample && $realtime<stop_deadline-1 &&
       w_pad_io[0]!==1'b1) $fatal(1,"UART stop level interrupted before bit end");
  end
  int previous_bytes=0, direct_issued=0;
  wire lint_uart_status=`SOC.s_lint_fc_data_bus.req && `SOC.s_lint_fc_data_bus.gnt &&
                       `SOC.s_lint_fc_data_bus.wen && `SOC.s_lint_fc_data_bus.add==32'h1a1020a0;
  longint count_at_close=0;
  bit read_closed_again=0;
  wire cpu_uart_read=`UART_PER.s_udma_slave.psel && !`UART_PER.s_udma_slave.pwrite &&
                     `UART_PER.s_udma_slave.paddr==32'h1a1020a0;
  wire cpu_uart_commit=`UART_PER.s_udma_apb_psel && `UART_PER.s_udma_apb_penable &&
                       `UART_PER.s_udma_ready && cpu_uart_read;
  always @(posedge uart_receiving) if(cpu_stage>=3) byte_start=$realtime;
  always @(posedge npu_soc_clk_o) if(npu_soc_rst_no && cpu_stage>=3) begin
    if(lint_uart_status && (WAKE_PATTERN==1 || WAKE_PATTERN==4)) begin
      direct_issued++;
      if(i_dut.s_per_debug_state==2 && !closing_test) begin
        closing_test=1;saw_old_ack_low=0;saw_opening=0;
      end
      if(i_dut.s_per_debug_state==3) begin
        if(!saw_closed_read) $display("UART_CPU_FROM_CLOSED t=%t",$realtime);
        saw_closed_read=1;
      end
      if(i_dut.s_per_debug_state==2) begin
        if(!closing_requests) $display("UART_CPU_DURING_CLOSING t=%t",$realtime);
        closing_requests++;
      end
    end
    if(saw_closed_read && wake_commits>0 && i_dut.s_per_debug_state==3 && !cpu_uart_read) read_closed_again=1;
    if(cpu_uart_read && `UART_PER.per_wake_req_o && !wake_pending) begin
      wake_pending=1;wake_reads++;
      if(i_dut.s_per_debug_state==3) begin
        if(!saw_closed_read) $display("UART_CLOSED_READ t=%t",$realtime);
        saw_closed_read=1;
      end
      if(i_dut.s_per_debug_state==2) begin
        if(!closing_requests) $display("UART_CLOSING_READ t=%t",$realtime);
        closing_requests++;
      end
    end
    if(cpu_uart_read && `UART_PER.s_udma_apb_psel && !i_dut.s_per_clk_ready)
      $fatal(1,"UART APB reached peripheral before PER ready");
    if(closing_test && i_dut.s_per_debug_state==3 && !root_ack) saw_old_ack_low=1;
    if(closing_test && saw_old_ack_low && i_dut.s_per_debug_state==0) saw_opening=1;
    if(cg_ack_prior && !`SOC.v2_udma_cg_ack[0]) cg_ack_off=$realtime;
    cg_ack_prior=`SOC.v2_udma_cg_ack[0];
    if(cpu_uart_commit) begin
      if(closing_test) begin
        if(!saw_old_ack_low || !saw_opening || !root_ack || !i_dut.s_per_clk_ready)
          $fatal(1,"CLOSING read completed without fresh root acknowledgement");
        completed_collisions++;closing_test=0;
      end
      if(!wake_pending) $fatal(1,"duplicate UART APB commit");
      wake_pending=0;wake_commits++;
      if(wake_commits==1) $display("UART_FIRST_COMMIT t=%t",$realtime);
    end
    if(i_dut.s_per_debug_state==3 && `SOC.i_soc_interconnect_wrap.per_manager_wake_req && !burst_open) begin
      burst_open=1;burst_wakes++;
      $display("UART_MANAGER_WAKE t=%t",$realtime);
    end
    if(uart_bytes!=previous_bytes) begin
      previous_bytes=uart_bytes;stop_sample=$realtime;
      stop_deadline=byte_start+10.0*107.0*1000000000.0/12288000.0;
    end
    if(burst_open && previous_bytes!=0 && i_dut.s_per_debug_state==3 &&
       !`SOC.i_soc_interconnect_wrap.per_manager_wake_req &&
       !(`SOC.v2_udma_cg_value[0] || `SOC.v2_udma_cg_ack[0])) begin
      if($realtime<stop_deadline || uart_receiving) $fatal(1,"PER closed during UART character");
      if(leaf_edge+82<stop_deadline || cg_ack_off+1<stop_deadline)
        $fatal(1,"UART leaf failed to maintain stop bit");
      $display("UART_LEAF_RELEASE stop_end=%t last_leaf=%t ack_off=%t",stop_deadline,leaf_edge,cg_ack_off);
      burst_open=0;wait_for_audio=1;count_at_close=per_closed_words;
      $display("UART_ROOT_CLOSED last_stop=%t closed=%t",stop_deadline,$realtime);
    end
    if((WAKE_PATTERN==2 || WAKE_PATTERN==3 || WAKE_PATTERN==5) && previous_bytes && $realtime<stop_deadline &&
       (!i_dut.s_per_clk_ready || !`SOC.v2_udma_cg_ack[0])) $fatal(1,"UART clock released before stop bit end");
    if(wait_for_audio && i_dut.s_per_debug_state==3 && per_closed_words>count_at_close) begin
      verified_recloses++;wait_for_audio=0;
    end
  end
  task automatic check_uart_wake;
    if((WAKE_PATTERN==1 || WAKE_PATTERN==4) &&
       (!saw_closed_read || !read_closed_again || direct_issued!=wake_commits || wake_reads!=wake_commits || !wake_commits || wake_pending))
      $fatal(1,"direct UART wake/read mismatch closed=%b requests=%d commits=%d",saw_closed_read,wake_reads,wake_commits);
    if(WAKE_PATTERN==4 && (!completed_collisions || closing_test)) $fatal(1,"UART CLOSING collision not observed");
    if((WAKE_PATTERN==2 || WAKE_PATTERN==3) &&
       (burst_wakes!=WAKE_PATTERN-1 || verified_recloses!=burst_wakes))
      $fatal(1,"UART burst wake/reclose mismatch wakes=%0d recloses=%0d",burst_wakes,verified_recloses);
    if(WAKE_PATTERN==5 && (burst_wakes<2 || verified_recloses<burst_wakes))
      $fatal(1,"UART VQ04 cmd wake/reclose mismatch wakes=%0d recloses=%0d",burst_wakes,verified_recloses);
    if(WAKE_PATTERN==4)$display("UART_FRESH_ACK_COLLISIONS %0d",completed_collisions);
    $display("UART_WAKE_PASS pattern=P%0d reads=%0d commits=%0d closing=%0d wakes=%0d recloses=%0d",WAKE_PATTERN,wake_reads,wake_commits,closing_requests,burst_wakes,verified_recloses);
  endtask
  `undef UART_PER
