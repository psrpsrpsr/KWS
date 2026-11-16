  // Passive checks: no internal clock, reset or transaction is forced.
  localparam bit EXPECT_GATE=1;
  localparam bit EXPECT_IRQ=1;
  longint per_closed_sys_cycles=0,per_closed_words=0,per_closed_irq_acks=0;
  always @(posedge npu_soc_clk_o) begin
    if(npu_soc_rst_no && i_dut.s_per_debug_state==2'd3) begin
      per_closed_sys_cycles++;
      if(`SOC.fc_subsystem_i.core_irq_ack)per_closed_irq_acks++;
    end
  end
  always @(posedge `SOC.i2s_stream_clk) begin
    if(npu_soc_rst_no && i_dut.s_per_debug_state==2'd3 &&
       `SOC.i2s_stream_valid && `SOC.i2s_stream_ready)per_closed_words++;
  end
  always @(posedge i_dut.s_per_clk) begin
    if(npu_soc_rst_no && i_dut.s_per_debug_state==2'd3)
      $fatal(1,"FULLSOC_PER_EDGE_WHILE_CLOSED");
  end
  task automatic check_per_gate;
    if(EXPECT_GATE && (per_closed_sys_cycles==0 || per_closed_words==0))
      $fatal(1,"FULLSOC_PER_GATE_NOT_EXERCISED cycles=%0d words=%0d",per_closed_sys_cycles,per_closed_words);
    if(EXPECT_GATE && EXPECT_IRQ && per_closed_irq_acks==0)
      $fatal(1,"FULLSOC_IRQ_WHILE_PER_CLOSED_NOT_EXERCISED");
    if(!EXPECT_GATE && per_closed_sys_cycles!=0)
      $fatal(1,"FULLSOC_DISABLED_PER_GATE_CLOSED");
    $display("FULLSOC_PER_GATE_PASS enabled=%0d closed_cycles=%0d words=%0d irq_acks=%0d",EXPECT_GATE,per_closed_sys_cycles,per_closed_words,per_closed_irq_acks);
  endtask
