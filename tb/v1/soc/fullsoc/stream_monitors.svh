  // Passive diagnostics. No internal force drives for audio, MMIO or completion.
  `define SOC i_dut.i_soc_domain.i_pulp_soc
  integer cpu_stage=0,cpu_records=0,cpu_error=0,cpu_slots=0,cpu_samples=0;
  integer microphone_index=0,bit_index=31;
  longint serial_slots=0;
  logic pad_sd=0,word_active=0,mic_started=0,ws_previous=0;
  logic [31:0] serial_word=0;
  logic [15:0] pcm[0:47999];
  string fixture;
  assign w_pad_io[4]=pad_sd;
  initial begin
    if(!$value$plusargs("FIXTURE=%s",fixture))$fatal(1,"FIXTURE required");
    $readmemh({fixture,"/pcm_fixture/pcm.mem"},pcm);
  end
  always @(posedge `SOC.i2s_stream_active) begin
    microphone_index=0;bit_index=31;word_active=0;mic_started=0;
    // Output pads are initially tri-stated. Match the receiver: wait for a
    // complete right-to-left WS edge, not the Z-to-driven startup transition.
    ws_previous=0;pad_sd=0;serial_slots=0;
    $display("FULLSOC_I2S_START t=%t pads=%b%b%b",$realtime,w_pad_io[2],w_pad_io[3],w_pad_io[4]);
  end
  always @(negedge w_pad_io[2]) begin
    #0.001;
    if(npu_soc_rst_no && `SOC.i2s_stream_active) begin
      if(word_active)begin
        pad_sd=serial_word[bit_index];
        if(bit_index==0)word_active=0;else bit_index--;
      end else pad_sd=0;
      if((w_pad_io[3]===1'b0 || w_pad_io[3]===1'b1) && w_pad_io[3]!==ws_previous)begin
        if(mic_started||!w_pad_io[3])begin
          if(!w_pad_io[3])begin
            if(microphone_index>=48000)$fatal(1,"microphone exhausted");
            serial_word={16'd0,pcm[microphone_index]};microphone_index++;
          end else serial_word=32'habcd1234;
          mic_started=1;word_active=1;bit_index=31;
        end
        ws_previous=w_pad_io[3];
      end
    end
  end
  always @(posedge `SOC.i2s_stream_clk) begin
    if(npu_soc_rst_no && `SOC.i2s_stream_valid && `SOC.i2s_stream_ready)begin
      if(serial_slots<4)$display("I2S_SLOT %0d data=%h mic=%0d bit=%0d pads=%b%b%b",serial_slots,`SOC.i2s_stream_data,microphone_index,bit_index,w_pad_io[2],w_pad_io[3],w_pad_io[4]);
      if(`SOC.i2s_stream_channel !== serial_slots[0])$fatal(1,"I2S channel order");
      if(!`SOC.i2s_stream_channel)begin
        if(`SOC.i2s_stream_data !== {16'd0,pcm[serial_slots/2]})
          $fatal(1,"I2S pin PCM mismatch slot=%0d got=%h expected=%h",serial_slots,`SOC.i2s_stream_data,pcm[serial_slots/2]);
      end else if(`SOC.i2s_stream_data !== 32'habcd1234)$fatal(1,"I2S right slot mismatch");
      serial_slots++;
    end
  end
  always @(posedge npu_soc_clk_o)begin
    if(npu_soc_rst_no && w_pad_clk_byp_en !== 1'b1)$fatal(1,"test requires external clock bypass");
    if(npu_soc_rst_no && `SOC.s_lint_fc_data_bus.req && `SOC.s_lint_fc_data_bus.gnt && !`SOC.s_lint_fc_data_bus.wen)begin
      case(`SOC.s_lint_fc_data_bus.add)
        32'h1c010100:begin cpu_stage=`SOC.s_lint_fc_data_bus.wdata;$display("CPU_STAGE %0d t=%t",cpu_stage,$realtime);end
        32'h1c010104:begin cpu_records=`SOC.s_lint_fc_data_bus.wdata;$display("CPU_RECORD %0d t=%t",cpu_records,$realtime);end
        32'h1c010118:cpu_slots=`SOC.s_lint_fc_data_bus.wdata;
        32'h1c01011c:cpu_samples=`SOC.s_lint_fc_data_bus.wdata;
        32'h1c010110:$display("CPU_OBSERVED %h",`SOC.s_lint_fc_data_bus.wdata);
        32'h1c010114:$display("CPU_EXPECTED %h",`SOC.s_lint_fc_data_bus.wdata);
        32'h1c010108:begin cpu_error=`SOC.s_lint_fc_data_bus.wdata;$display("CPU_ERROR %0d t=%t",cpu_error,$realtime);end
      endcase
    end
  end
  initial begin
    forever begin
      #10ms;
      $display("HEARTBEAT t=%t stage=%0d records=%0d mic=%0d slots=%0d supported=%h idle=%h cg=%h ack=%h pc_addr=%h data_addr=%h",
        $realtime,cpu_stage,cpu_records,microphone_index,serial_slots,
        `SOC.v2_resource_supported,`SOC.v2_resource_idle,`SOC.v2_udma_cg_value,`SOC.v2_udma_cg_ack,
        `SOC.s_lint_fc_instr_bus.add,`SOC.s_lint_fc_data_bus.add);
      if($realtime>=100ms && cpu_stage<3)$fatal(1,"CPU startup stage timeout");
    end
  end
  initial begin
    #2s;
    $fatal(1,"FULLSOC_WATCHDOG stage=%0d records=%0d error=%0d mic=%0d slots=%0d",cpu_stage,cpu_records,cpu_error,microphone_index,serial_slots);
  end
  `undef SOC
