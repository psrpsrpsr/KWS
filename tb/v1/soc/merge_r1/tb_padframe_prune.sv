`timescale 1ns/1ps
// Actual APB adapter, generated registers, mux and pads. Deleted selections
// must override even deliberately enabled default output, receiver and pull.
module tb_padframe_prune;
  logic clk=0,rst_n=0,uart_tx=0;
  always #5 clk=~clk;
  APB #(.ADDR_WIDTH(32),.DATA_WIDTH(32)) apb_cfg();
  wire [31:0] pads;
  uart_pkg::uart_to_pad_t [0:0] uart_drive;
  qspi_pkg::qspi_to_pad_t [0:0] qspi_drive='0;
  i2s_pkg::i2s_to_pad_t [0:0] i2s_drive='0;
  assign uart_drive[0]='{tx_o:uart_tx,tx_oe:1'b1};
  padframe_adapter u_padframe (
    .soc_clk_i(clk),.soc_rstn_synced_i(rst_n),.apb_cfg_slave(apb_cfg),
    .pad_io(pads),.jtag_tdo_i(1'b0),
    .timer_ch0_i('0),.timer_ch1_i('0),.timer_ch2_i('0),.timer_ch3_i('0),
    .gpio_i(32'hffffffff),.gpio_tx_en_i(32'hffffffff),
    .uart_to_pad_i(uart_drive),.i2c_to_pad_i('0),
    .i2s_to_pad_i(i2s_drive),.qspi_to_pad_i(qspi_drive)
  );
  wire [127:0] muxes=u_padframe.i_pulpissimo_pads.i_all_pads.s_mux_to_pads;
  integer checks=0,writes=0,readbacks=0,removed_cases=0;
  task automatic check(input logic okay,input string why);
    if(okay!==1'b1)$fatal(1,"PAD_PRUNE_CHECK_FAIL %s pads=%h mux=%h",why,pads,muxes);
    checks++;
  endtask
  task automatic access(input logic wr,input integer address,input logic[31:0] value,
                        output logic[31:0] data);
    @(negedge clk);
    apb_cfg.psel=1;apb_cfg.penable=0;apb_cfg.pwrite=wr;
    apb_cfg.paddr=address;apb_cfg.pwdata=value;
    @(negedge clk);apb_cfg.penable=1;
    do @(posedge clk);while(!apb_cfg.pready);
    check(!apb_cfg.pslverr,"valid mux/config APB transaction");
    data=apb_cfg.prdata;
    @(negedge clk);apb_cfg.psel=0;apb_cfg.penable=0;
    if(wr)writes++;else readbacks++;
  endtask
  task automatic select_pad(input integer pad,input integer sel);
    logic[31:0] data;
    access(1,8+8*pad,sel,data);
    access(0,8+8*pad,0,data);
    check(data===32'(sel),"six-bit mux selection readback retains original ABI");
  endtask
  initial begin
    logic[31:0] data;
    integer sel;
    apb_cfg.psel=0;apb_cfg.penable=0;apb_cfg.pwrite=0;
    apb_cfg.paddr=0;apb_cfg.pwdata=0;apb_cfg.pstrb=4'hf;apb_cfg.pprot='0;
    repeat(6)@(negedge clk);rst_n=1;
    for(integer pad=0;pad<32;pad++)access(1,4+8*pad,32'hf,data);
    // Thirteen former CPI and six former SDIO selectors on every general pad.
    for(integer n=0;n<19;n++)begin
      sel=n<13?n+1:n+21;
      for(integer pad=0;pad<32;pad++)select_pad(pad,sel);
      #1;
      check(muxes===128'b0,"removed function disables TX, RX and pulls on every pad");
      check(pads===32'hzzzzzzzz,"removed functions leave all general pads undriven");
      removed_cases++;
    end
    select_pad(0,14);#1;check(pads[0]===1'b1,"retained GPIO drives pad");
    select_pad(0,57);#1;check(pads[0]===1'b0,"retained UART low");
    uart_tx=1;#1;check(pads[0]===1'b1,"retained UART high");
    qspi_drive[0].sd0_oe=1;qspi_drive[0].sd0_o=1;
    select_pad(0,30);#1;check(pads[0]===1'b1,"QSPI SDIO0 remains a QSPI data pin");
    qspi_drive[0].sd0_o=0;#1;check(pads[0]===1'b0,"retained QSPI data toggles");
    i2s_drive[0].slave_sck_oe=1;i2s_drive[0].slave_sck_out=1;
    select_pad(0,21);#1;check(pads[0]===1'b1,"retained I2S BCLK high");
    i2s_drive[0].slave_sck_out=0;#1;check(pads[0]===1'b0,"retained I2S BCLK low");
    check(removed_cases==19,"all removed selectors exercised");
    $display("PADFRAME_PRUNE_PASS checks=%0d removed_selectors=%0d pad_cases=%0d writes=%0d readbacks=%0d retained_routes=4",checks,removed_cases,removed_cases*32,writes,readbacks);
    $finish;
  end
  initial begin #200000;$fatal(1,"PADFRAME_WATCHDOG writes=%0d",writes);end
endmodule
