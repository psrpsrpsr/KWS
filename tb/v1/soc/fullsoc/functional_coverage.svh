  `define KWS_NPU `SOC.i_soc_interconnect_wrap.i_npu.i_npu
  typedef enum int {
    COLD_BOOT, REBOOT, SECOND_SESSION, AUDIO_NONZERO, SILENCE_100MS,
    PUBLISH, PHYSICAL_RING_WRAP, BATCH_ONE, BATCH_TEN, IRQ_TIMEOUT,
    IRQ_TAIL, IRQ_PRESSURE, IRQ16_ACK, CPU_WFI, PER_CLOSED_AUDIO,
    PER_CLOSED_PUBLISH, PER_CLOSED_IRQ16_ACK, UART_STOP_BIT,
    UART_DURING_PUBLISH, EXPECTED_RING_FULL, EXPECTED_DESCRIPTOR_ERROR,
    SOFTWARE_STOP, PER_REAWAKEN
  } cov_event_id_t;
  int unsigned cov_hits[COLD_BOOT:PER_REAWAKEN]='{default:0};
  covergroup fullsoc_cg with function sample(cov_event_id_t event_id);
    option.per_instance=1;
    observed : coverpoint event_id {
      bins boot = {COLD_BOOT};
      bins reboot = {REBOOT};
      bins restart = {SECOND_SESSION};
      bins audio_nonzero = {AUDIO_NONZERO};
      bins silence = {SILENCE_100MS};
      bins publish = {PUBLISH};
      bins wrap = {PHYSICAL_RING_WRAP};
      bins batch_one = {BATCH_ONE};
      bins batch_ten = {BATCH_TEN};
      bins timeout_irq = {IRQ_TIMEOUT};
      bins tail = {IRQ_TAIL};
      bins pressure = {IRQ_PRESSURE};
      bins irq_ack = {IRQ16_ACK};
      bins wfi = {CPU_WFI};
      bins closed_audio = {PER_CLOSED_AUDIO};
      bins closed_publish = {PER_CLOSED_PUBLISH};
      bins closed_irq = {PER_CLOSED_IRQ16_ACK};
      bins uart_stop_bit = {UART_STOP_BIT};
      bins uart_and_publish = {UART_DURING_PUBLISH};
      bins ring_full = {EXPECTED_RING_FULL};
      bins bad_descriptor = {EXPECTED_DESCRIPTOR_ERROR};
      bins software_stop = {SOFTWARE_STOP};
      bins per_reawaken = {PER_REAWAKEN};
    }
  endgroup
  fullsoc_cg fullsoc_observed=new();
  initial fullsoc_observed.set_inst_name("fullsoc_observed");
  task automatic hit_cov(cov_event_id_t event_id);
    cov_hits[event_id]++;
    fullsoc_observed.sample(event_id);
  endtask
  task automatic report_coverage;
    cov_event_id_t event_id=COLD_BOOT;
    repeat (event_id.num()) begin
      $display("FULLSOC_COV %s %0d",event_id.name(),cov_hits[event_id]);
      event_id=event_id.next();
    end
  endtask

  int zero_samples=0;
  int active_sessions=0;
  int seen_uart_bytes=0;
  int last_cpu_stage=0;
  logic sleep_previous=0;
  logic [1:0] last_per_state=0;
  logic per_wake_in_progress=0;
  always @(posedge `SOC.i2s_stream_clk) begin
    if (npu_soc_rst_no && `SOC.i2s_stream_valid && `SOC.i2s_stream_ready) begin
      if (i_dut.s_per_debug_state==2'd3 && !cov_hits[PER_CLOSED_AUDIO]) hit_cov(PER_CLOSED_AUDIO);
      if (!`SOC.i2s_stream_channel) begin
        if (serial_slots<=1) zero_samples=0;
        if (`SOC.i2s_stream_data[15:0]==0) begin
          zero_samples++;
          if (zero_samples==1600) hit_cov(SILENCE_100MS);
        end else begin
          if (!cov_hits[AUDIO_NONZERO]) hit_cov(AUDIO_NONZERO);
          zero_samples=0;
        end
      end
    end
  end
  always @(posedge npu_soc_clk_o) begin
    if (!npu_soc_rst_no) begin
      active_sessions=0;
      last_cpu_stage=0;
      sleep_previous=0;
      last_per_state=0;
      per_wake_in_progress=0;
    end else begin
      if (cpu_stage>=1 && last_cpu_stage==0) begin
        if (cov_hits[COLD_BOOT]) hit_cov(REBOOT);
        else hit_cov(COLD_BOOT);
      end
      if (cpu_stage==4 && last_cpu_stage!=4) hit_cov(SOFTWARE_STOP);
      last_cpu_stage=cpu_stage;
      if (`KWS_NPU.u_csr.stream_session_start_i) begin
        active_sessions++;
        if (active_sessions>1) hit_cov(SECOND_SESSION);
      end
      if (`KWS_NPU.stream_result_published) begin
        hit_cov(PUBLISH);
        if (`KWS_NPU.stream_producer!=0 &&
            (`KWS_NPU.stream_producer & (`KWS_NPU.u_session.u_writer.slots_q-1))==0)
          hit_cov(PHYSICAL_RING_WRAP);
        if (i_dut.s_per_debug_state==2'd3) hit_cov(PER_CLOSED_PUBLISH);
        if (uart_receiving) hit_cov(UART_DURING_PUBLISH);
      end
      if (`KWS_NPU.u_csr.stream_notify && !`KWS_NPU.u_csr.stream_session_start_i) begin
        if (`KWS_NPU.u_csr.stream_count_next>=`KWS_NPU.u_csr.stream_batch_q) begin
          if (`KWS_NPU.u_csr.stream_batch_q==1) hit_cov(BATCH_ONE);
          if (`KWS_NPU.u_csr.stream_batch_q==10) hit_cov(BATCH_TEN);
        end
        if (`KWS_NPU.u_csr.stream_timeout_q!=0 && `KWS_NPU.u_csr.stream_count_q!=0 &&
            `KWS_NPU.u_csr.stream_age_q>=`KWS_NPU.u_csr.stream_timeout_q-1) hit_cov(IRQ_TIMEOUT);
        if (`KWS_NPU.u_csr.stream_session_end_i &&
            `KWS_NPU.u_csr.stream_count_next<`KWS_NPU.u_csr.stream_batch_q) hit_cov(IRQ_TAIL);
        if (`KWS_NPU.stream_result_pressure) hit_cov(IRQ_PRESSURE);
      end
      if (`SOC.fc_subsystem_i.core_irq_ack) begin
        if (`SOC.fc_subsystem_i.core_irq_ack_id == 16) begin
          hit_cov(IRQ16_ACK);
          if (i_dut.s_per_debug_state==2'd3) hit_cov(PER_CLOSED_IRQ16_ACK);
        end
      end
      if (cpu_stage>=3 && `SOC.fc_subsystem_i.FC_CORE.FC_CORE_i.core_sleep_o && !sleep_previous)
        hit_cov(CPU_WFI);
      sleep_previous=`SOC.fc_subsystem_i.FC_CORE.FC_CORE_i.core_sleep_o;
      if (last_per_state==2'd3 && i_dut.s_per_debug_state==2'd0) per_wake_in_progress=1;
      if (per_wake_in_progress && i_dut.s_per_debug_state==2'd1) begin
        hit_cov(PER_REAWAKEN);
        per_wake_in_progress=0;
      end
      last_per_state=i_dut.s_per_debug_state;
      if (uart_bytes>seen_uart_bytes) begin
        hit_cov(UART_STOP_BIT);
        seen_uart_bytes=uart_bytes;
      end
      if (`SOC.s_lint_fc_data_bus.req && `SOC.s_lint_fc_data_bus.gnt && !`SOC.s_lint_fc_data_bus.wen &&
          `SOC.s_lint_fc_data_bus.add==32'h1c010124) begin
        case (`SOC.s_lint_fc_data_bus.wdata)
          32'h00000104: hit_cov(EXPECTED_RING_FULL);
          32'h00000100: hit_cov(EXPECTED_DESCRIPTOR_ERROR);
          default: ;
        endcase
      end
    end
  end
  `undef KWS_NPU
