  int unsigned max_fe_frames=0;
  wire [31:0] emitted=`SOC.i_soc_interconnect_wrap.i_npu.i_npu.u_session.u_frontend.fe_frames_emitted_o;
  always @(posedge npu_soc_clk_o)
    if(!npu_soc_rst_no) max_fe_frames=0;
    else if(emitted>max_fe_frames) max_fe_frames=emitted;
  pullup(w_pad_io[3]);
  kws_boot_spi_flash #(.IMAGE_BYTES(FLASH_IMAGE_BYTES)) boot_flash
     (.cs_n(w_pad_io[3]), .sck(w_pad_io[2]), .mosi(w_pad_io[4]), .miso(w_pad_io[5]));
  byte unsigned flash_expected[int unsigned];
  bit flash_written[int unsigned];
  initial begin : load_expected
    int fd, value, addr;
    fd=$fopen("flash_load.map","r");
    if(!fd) $fatal(1,"missing Flash segment oracle");
    while($fscanf(fd,"%h %h",addr,value)==2) flash_expected[addr]=value;
    $fclose(fd);
    if(flash_expected.num()!=FLASH_PAYLOAD_BYTES) $fatal(1,"incomplete Flash segment oracle");
  end
  bit flash_sram_written[int unsigned];
  task automatic check_flash_sram(input int unsigned base, input logic [3:0] be,
                                  input logic [31:0] data);
    for(int lane=0;lane<4;lane++) begin
      if(be[lane] && flash_expected.exists(base+lane)) begin
        if(data[8*lane+:8]!==flash_expected[base+lane])
          $fatal(1,"Flash SRAM port mismatch addr=%h",base+lane);
        flash_sram_written[base+lane]=1;
      end
    end
  endtask
  `define FLASH_L2 `SOC.l2_ram_i
  for(genvar bank=0;bank<4;bank++) begin : flash_sram_banks
    `define FLASH_BANK `FLASH_L2.CUTS[bank].bank_i
    always @(posedge npu_soc_clk_o)
      if(npu_soc_rst_no && !entry_seen && `FLASH_BANK.req_i[0] && `FLASH_BANK.we_i[0])
        check_flash_sram(32'h1c010000+16*int'(`FLASH_BANK.addr_i[0])+4*bank,
                         `FLASH_BANK.be_i[0],`FLASH_BANK.wdata_i[0]);
    `undef FLASH_BANK
  end
  `define FLASH_CODE_BANK `FLASH_L2.bank_sram_pri1_i
  always @(posedge npu_soc_clk_o) begin
    if(!npu_soc_rst_no) flash_sram_written.delete();
    else if(!entry_seen && `FLASH_CODE_BANK.req_i[0] && `FLASH_CODE_BANK.we_i[0])
      check_flash_sram(32'h1c008000+4*int'(`FLASH_CODE_BANK.addr_i[0]),
                       `FLASH_CODE_BANK.be_i[0],`FLASH_CODE_BANK.wdata_i[0]);
  end
  `undef FLASH_CODE_BANK
  `undef FLASH_L2
  bit rom_seen, boot_dma_pending, strap_seen;
  logic [31:0] boot_dma_addr, boot_dma_data;
  logic [3:0] boot_dma_be;
  wire boot_fetch=`SOC.s_lint_fc_instr_bus.req && `SOC.s_lint_fc_instr_bus.gnt;
  always @(posedge npu_soc_clk_o) begin
    if(!npu_soc_rst_no) begin
      flash_written.delete();
      rom_seen=0;entry_seen=0;boot_dma_pending=0;strap_seen=0;
    end else if(!entry_seen) begin
      if (`SOC.s_lint_fc_data_bus.req && `SOC.s_lint_fc_data_bus.gnt &&
          `SOC.s_lint_fc_data_bus.wen && `SOC.s_lint_fc_data_bus.add==32'h1a1040c4 &&
          w_bootsel===2'b10) strap_seen=1;
      if(`SOC.s_lint_udma_rx_bus.r_valid) begin
        if(!boot_dma_pending || `SOC.s_lint_udma_rx_bus.r_opc!==0) $fatal(1,"boot DMA response");
        for(int lane=0;lane<4;lane++) begin
          int unsigned addr;
          addr={boot_dma_addr[31:2],2'b00}+lane;
          if(boot_dma_be[lane] && flash_expected.exists(addr)) begin
            if(boot_dma_data[8*lane+:8]!==flash_expected[addr]) $fatal(1,"boot load mismatch %h",addr);
            flash_written[addr]=1;
          end
        end
        boot_dma_pending=0;
      end
      if(`SOC.s_lint_udma_rx_bus.req && `SOC.s_lint_udma_rx_bus.gnt) begin
        if(boot_dma_pending || `SOC.s_lint_udma_rx_bus.wen!==0 ||
           $isunknown(`SOC.s_lint_udma_rx_bus.be)) $fatal(1,"boot DMA issue");
        boot_dma_pending=1;boot_dma_addr=`SOC.s_lint_udma_rx_bus.add;
        boot_dma_data=`SOC.s_lint_udma_rx_bus.wdata;boot_dma_be=`SOC.s_lint_udma_rx_bus.be;
      end
      if(boot_fetch && !rom_seen) begin
        if(`SOC.s_lint_fc_instr_bus.add!==32'h1a000080) $fatal(1,"first fetch skipped ROM");
        rom_seen=1;
      end
      if(boot_fetch && `SOC.s_lint_fc_instr_bus.add==32'h1c008000) begin
        if(flash_sram_written.num()!=FLASH_PAYLOAD_BYTES) $fatal(1,"Flash SRAM missing bytes=%0d",flash_sram_written.num());
        if(!strap_seen || flash_written.num()!=FLASH_PAYLOAD_BYTES || !boot_flash.transactions)
          $fatal(1,"incomplete ROM boot bytes=%0d",flash_written.num());
        entry_seen=1;
        $display("FLASH_SRAM_VERIFIED bytes=%0d t=%t",flash_sram_written.num(),$realtime);
        $display("FLASH_KWS_ENTRY bytes=%0d spi_reads=%0d", flash_written.num(),boot_flash.transactions);
      end
    end
  end
