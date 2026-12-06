`timescale 1ns/1ps
module abi2_csr_abort_join_tb #(parameter bit STREAM_IRQ=0);
  import abi2_runtime_pkg::*;
  logic clk_i;
  logic rst_ni;
  logic flush_i;
  logic cfg_req_valid_i;
  logic cfg_req_ready_o;
  logic cfg_req_write_i;
  logic [11:0] cfg_req_addr_i;
  logic [31:0] cfg_req_wdata_i;
  logic [3:0] cfg_req_wstrb_i;
  logic cfg_rsp_valid_o;
  logic cfg_rsp_ready_i;
  logic [31:0] cfg_rsp_rdata_o;
  logic cfg_rsp_error_o;
  logic desc_cfg_req_valid_o;
  logic desc_cfg_req_ready_i;
  logic desc_cfg_req_write_o;
  abi2_runtime_pkg::abi2_desc_index_t desc_cfg_index_o;
  logic [1:0] desc_cfg_word_index_o;
  logic [31:0] desc_cfg_wdata_o;
  logic [3:0] desc_cfg_wstrb_o;
  logic desc_cfg_rsp_valid_i;
  logic desc_cfg_rsp_ready_o;
  logic [31:0] desc_cfg_rsp_rdata_i;
  logic desc_cfg_rsp_error_i;
  logic desc_staging_clear_valid_o;
  logic desc_staging_clear_ready_i;
  logic desc_commit_valid_o;
  logic desc_commit_ready_i;
  abi2_runtime_pkg::abi2_desc_index_t desc_commit_count_o;
  logic [31:0] desc_commit_program_id_o;
  logic [31:0] desc_commit_model_id_o;
  logic [7:0] desc_commit_profile_o;
  logic desc_commit_rsp_valid_i;
  logic desc_commit_rsp_ready_o;
  logic desc_commit_rsp_error_i;
  logic [3:0] desc_commit_rsp_detail_i;
  logic model_image_valid_o;
  logic [31:0] model_id_o;
  logic [7:0] model_numeric_profile_o;
  logic [11:0] model_parameter_used_records_o;
  logic [12:0] model_lut_used_bytes_o;
  logic weight_load_valid_o;
  logic weight_load_ready_i;
  logic [1:0] weight_load_bank_o;
  logic [8:0] weight_load_row_o;
  logic [31:0] weight_load_data_o;
  logic [3:0] weight_load_strb_o;
  logic weight_load_commit_i;
  logic parameter_load_valid_o;
  logic parameter_load_ready_i;
  logic [1:0] parameter_load_bank_o;
  logic [8:0] parameter_load_row_o;
  logic [127:0] parameter_load_data_o;
  logic parameter_load_commit_i;
  logic lut_load_valid_o;
  logic lut_load_ready_i;
  logic [11:0] lut_load_addr_o;
  logic [7:0] lut_load_data_o;
  logic lut_load_commit_i;
  logic lut_load_bounds_error_i;
  logic job_start_valid_o;
  logic job_start_ready_i;
  abi2_runtime_pkg::abi2_job_id_t job_id_o;
  logic [63:0] input_addr_o;
  logic [63:0] output_addr_o;
  logic soft_abort_pulse_o;
  logic core_busy_i;
  logic [3:0] core_phase_i;
  logic core_start_ready_i;
  logic core_irq_i;
  logic stream_result_published_i=0;
  logic stream_session_start_i=0, stream_session_end_i=0, stream_result_pressure_i=0;
  logic dma_busy_i;
  logic dma_job_ready_i;
  logic dma_axi_outstanding_i;
  logic dma_abort_active_i;
  logic core_completion_valid_i;
  logic core_completion_ready_o;
  logic core_completion_success_i;
  abi2_runtime_pkg::abi2_job_id_t core_completion_job_id_i;
  abi2_runtime_pkg::abi2_runtime_error_t core_completion_error_i;
  logic core_completion_final_src_role_is_b_i;
  abi2_runtime_pkg::abi2_desc_index_t core_completion_retired_descriptors_i;
  abi2_runtime_pkg::abi2_desc_index_t core_completion_cim_descriptors_i;
  abi2_runtime_pkg::abi2_desc_index_t core_completion_nfu_descriptors_i;
  abi2_runtime_pkg::abi2_desc_index_t core_completion_barriers_i;
  abi2_runtime_pkg::abi2_desc_index_t core_completion_swaps_i;
  logic dma_result_valid_i;
  logic dma_result_ready_o;
  abi2_runtime_pkg::abi2_runtime_error_t dma_result_error_i;
  logic [63:0] dma_result_error_address_i;
  logic irq_o;
  logic debug_trace_enable_o;
  abi2_kws_csr #(.STREAM_RESULT_IRQ(STREAM_IRQ)) dut(.*);
  always #5 clk_i=~clk_i;
  bit race_accept;
  int checks, pulses;
  always @(posedge clk_i) begin
    if(rst_ni && soft_abort_pulse_o) pulses++;
    if(race_accept && cfg_req_valid_i && cfg_req_ready_o)
      core_completion_valid_i <= 1;
  end
  task check(input logic condition,input string message);
    checks++; if(condition!==1) $fatal(1,"D07_JOIN %s",message);
  endtask
  logic [3:0] access_strb=4'hf;
  task access(input bit wr,input logic [11:0] addr,input logic [31:0] data,
              input bit err,output logic [31:0] value);
    @(negedge clk_i);
    cfg_req_valid_i=1; cfg_req_write_i=wr; cfg_req_addr_i=addr;
    cfg_req_wdata_i=data; cfg_req_wstrb_i=access_strb;
    do @(posedge clk_i); while(!cfg_req_ready_o);
    @(negedge clk_i); cfg_req_valid_i=0;
    while(!cfg_rsp_valid_o) @(negedge clk_i);
    check(cfg_rsp_error_o===err,"CSR response"); value=cfg_rsp_rdata_o;
    cfg_rsp_ready_i=1;
    @(negedge clk_i); cfg_rsp_ready_i=0;
  endtask
  time irq_rise;
  always @(posedge irq_o) irq_rise=$time;
  // Publication period and timeout use system-clock cycles at 12.288 MHz.
  task automatic measure_result_latency(input int batch);
    logic [31:0] value;
    time origin, published, notice;
    access(1,12'h078,batch,0,value);
    access(1,12'h07c,1228800,0,value);
    access(1,12'h010,2,0,value);
    @(negedge clk_i); origin=$time;
    for(int n=0;n<11;n++) begin
      if(n!=0) #(origin+n*122880*10-$time);
      stream_result_published_i=1;
      @(posedge clk_i); published=$time;
      @(negedge clk_i);stream_result_published_i=0;
      $display("CADENCE_PUB %0d %0d %0d",batch,n,published/10);
      if(batch==1 || n==9 || n==10) begin
        if(!irq_o) @(posedge irq_o);
        #1ps; notice=irq_rise;
        $display("CADENCE_IRQ %0d %0d %0d",batch,n,notice/10);
        if(batch==10 && n==10) check((notice-published)/10==1228800,"timeout cycles");
        else check(irq_o && (notice-published)/10==0,"batch publication edge");
        access(1,12'h014,2,0,value);
      end else check(!irq_o,"early batch");
    end
  endtask
  initial begin
    logic [31:0] value;
    clk_i='0;
    rst_ni='0;
    flush_i='0;
    cfg_req_valid_i='0;
    cfg_req_write_i='0;
    cfg_req_addr_i='0;
    cfg_req_wdata_i='0;
    cfg_req_wstrb_i='0;
    cfg_rsp_ready_i='0;
    desc_cfg_req_ready_i='0;
    desc_cfg_rsp_valid_i='0;
    desc_cfg_rsp_rdata_i='0;
    desc_cfg_rsp_error_i='0;
    desc_staging_clear_ready_i='0;
    desc_commit_ready_i='0;
    desc_commit_rsp_valid_i='0;
    desc_commit_rsp_error_i='0;
    desc_commit_rsp_detail_i='0;
    weight_load_ready_i='0;
    weight_load_commit_i='0;
    parameter_load_ready_i='0;
    parameter_load_commit_i='0;
    lut_load_ready_i='0;
    lut_load_commit_i='0;
    lut_load_bounds_error_i='0;
    job_start_ready_i='0;
    core_busy_i='0;
    core_phase_i='0;
    core_start_ready_i='0;
    core_irq_i='0;
    dma_busy_i='0;
    dma_job_ready_i='0;
    dma_axi_outstanding_i='0;
    dma_abort_active_i='0;
    core_completion_valid_i='0;
    core_completion_success_i='0;
    core_completion_job_id_i='0;
    core_completion_error_i='0;
    core_completion_final_src_role_is_b_i='0;
    core_completion_retired_descriptors_i='0;
    core_completion_cim_descriptors_i='0;
    core_completion_nfu_descriptors_i='0;
    core_completion_barriers_i='0;
    core_completion_swaps_i='0;
    dma_result_valid_i='0;
    dma_result_error_i='0;
    dma_result_error_address_i='0;
    race_accept=0; pulses=0;
    if($test$plusargs("CADENCE")) begin
      repeat(3) @(negedge clk_i);rst_ni=1;
      measure_result_latency(1);
      measure_result_latency(10);
      $display("CADENCE_PASS");$finish;
    end
    for(int k=0;k<6;k++) begin
      @(negedge clk_i); rst_ni=0; race_accept=0;
      core_completion_valid_i=0; dma_result_valid_i=0;
      core_busy_i=0; dma_busy_i=0; core_completion_error_i='0; dma_result_error_i='0;
      repeat(3) @(negedge clk_i);
      rst_ni=1; core_completion_success_i=1;
      core_completion_retired_descriptors_i=(k==5)?0:69;
      core_completion_job_id_i=16'hbee0;
      dma_result_error_address_i=64'h1234567890;
      access(1,12'h010,1,0,value);
      core_busy_i=1; dma_busy_i=1;
      if(k==4) core_completion_valid_i=1;
      if(k!=0) begin
        race_accept=(k!=4);
        access(1,12'h004,2,k==4,value);
        race_accept=0;
      end else core_completion_valid_i=1;
      if(k==2 || k==3) begin
        core_completion_success_i=0;
        core_completion_error_i.error_class=ABI2_RUNTIME_ERROR_NFU;
        core_completion_error_i.detail=8'haa;
        core_completion_error_i.descriptor_index=7;
      end
      if(k==3) begin
        dma_result_error_i.error_class=ABI2_RUNTIME_ERROR_PROTOCOL;
        dma_result_error_i.detail=8'h13;
        dma_result_error_i.descriptor_index=9;
      end
      repeat(8) begin @(negedge clk_i); check(!irq_o && !core_completion_ready_o,"must wait for DMA join"); end
      access(0,12'h008,0,0,value);
      check(value[6:1]==((k==0 || k==4)?0:6'b010000),"no premature terminal; accepted abort sticky");
      @(negedge clk_i); dma_result_valid_i=1;
      @(posedge clk_i); #1ps;
      @(negedge clk_i); core_completion_valid_i=0; dma_result_valid_i=0; core_busy_i=0; dma_busy_i=0;
      access(0,12'h008,0,0,value);
      check(value[6:0]==((k==0 || k==4)?7'h42:7'h44),"terminal classification");
      check(irq_o,"IRQ on joined result");
      access(0,12'h00c,0,0,value);
      case(k)
        0,4: check(value[7:0]==0,"ordinary or late-rejected success");
        1,5: check(value[7:0]==8'h0e && value[31:24]==8'h5a &&
                   value[15:8]==((k==5)?0:68),"wrapper abort diagnostic");
        2: check(value[7:0]==8'h08 && value[31:24]==8'haa && value[15:8]==7,"core error priority");
        3: check(value[7:0]==8'h03 && value[31:24]==8'h13 && value[15:8]==9,"DMA error priority");
      endcase
      check(dut.visible_error_source_q==((k==3)?1:((k==1 || k==5)?2:0)),"error source");
      check(dut.visible_error_address_q==((k==3)?64'h1234567890:0),"error address");
      access(1,12'h004,4,0,value);
      check(irq_o,"STATUS_CLEAR is not IRQ ACK");
      access(1,12'h014,1,0,value);
      check(!irq_o,"IRQ ACK");
      access(0,12'h008,0,0,value); check(value[6:0]==0,"clear abort/result state");
      $display("D07_JOIN_CASE case=%0d PASS",k);
    end
    check(pulses==4,"accepted ABORT pulse count");
    if(STREAM_IRQ)begin
      access(0,12'h078,0,0,value);check(value==10,"reset batch default ten");
      access(1,12'h010,2,0,value);
      for(int n=0;n<10;n++)begin
        @(negedge clk_i);stream_result_published_i=1;
        @(negedge clk_i);stream_result_published_i=0;
        check(irq_o==(n==9),"unconfigured default fires on tenth publication");
      end
      access(1,12'h014,2,0,value);
      access(1,12'h078,1,0,value); // explicit per-record compatibility setting
      // A publication while masked is retained, without manufacturing a
      // task completion. Enabling IRQ later must expose that notification.
      access(1,12'h010,0,0,value);
      @(negedge clk_i);stream_result_published_i=1;
      @(negedge clk_i);stream_result_published_i=0;
      access(0,12'h014,0,0,value);check(value==2&&!irq_o,"masked publication retained");
      access(0,12'h008,0,0,value);check(value[2:1]==0,"publication is not task completion");
      access(1,12'h010,2,0,value);check(irq_o,"unmask retained publication");
      access(1,12'h014,1,0,value);check(irq_o,"bit0 ACK cannot clear result IRQ");
      access(1,12'h004,4,0,value);check(irq_o,"status clear cannot clear result IRQ");
      access(1,12'h014,2,0,value);check(!irq_o,"result W1C");
      // Keep the publication input asserted across the W1C acceptance edge.
      @(negedge clk_i);stream_result_published_i=1;
      access(1,12'h014,2,0,value);
      @(negedge clk_i);stream_result_published_i=0;
      check(irq_o,"publication set wins over W1C");
      access(1,12'h010,0,0,value);check(!irq_o,"mask gates output only");
      access(0,12'h014,0,0,value);check(value==2,"mask preserves pending");
      access(1,12'h010,2,0,value);check(irq_o,"reenable");
      @(negedge clk_i);flush_i=1;
      @(negedge clk_i);flush_i=0;
      access(0,12'h014,0,0,value);check(value==0&&!irq_o,"flush clears stale notification");
      access(0,12'h010,0,0,value);check(value==2,"flush preserves enable");
      access(1,12'h010,4,1,value);
      // Programmable ten-publication boundary, terminal tail and timeout.
      access(1,12'h078,0,1,value);
      access(1,12'h078,65536,1,value);
      access(1,12'h078,10,0,value);
      access(0,12'h078,0,0,value);check(value==10,"batch readback");
      for(int n=0;n<9;n++)begin
        @(negedge clk_i);stream_result_published_i=1;
        @(negedge clk_i);stream_result_published_i=0;
        check(!irq_o,"no premature batch IRQ");
      end
      @(negedge clk_i);stream_result_published_i=1;
      @(negedge clk_i);stream_result_published_i=0;
      check(irq_o,"tenth publication IRQ");
      access(1,12'h014,2,0,value);
      @(negedge clk_i);stream_result_published_i=1;
      @(negedge clk_i);stream_result_published_i=0;stream_session_end_i=1;
      @(negedge clk_i);stream_session_end_i=0;
      check(irq_o,"terminal partial batch IRQ");
      access(1,12'h014,2,0,value);
      access(1,12'h07c,8,0,value);
      @(negedge clk_i);stream_result_published_i=1;
      @(negedge clk_i);stream_result_published_i=0;
      repeat(7)@(negedge clk_i);
      check(!irq_o,"timeout not early");
      @(negedge clk_i);check(irq_o,"bounded partial timeout");
      access(1,12'h014,2,0,value);
      repeat(12)@(negedge clk_i);check(!irq_o,"empty batch does not retrigger");
      @(negedge clk_i);stream_result_published_i=1;
      @(negedge clk_i);stream_result_published_i=0;stream_session_start_i=1;
      @(negedge clk_i);stream_session_start_i=0;
      repeat(12)@(negedge clk_i);check(!irq_o,"new session discards stale batch");
      core_busy_i=1;
      access(1,12'h078,1,1,value);
      access(1,12'h07c,1,1,value);core_busy_i=0;
      @(negedge clk_i);stream_result_published_i=1;stream_result_pressure_i=1;
      @(negedge clk_i);stream_result_published_i=0;stream_result_pressure_i=0;
      check(irq_o,"ring pressure bypasses batch");
      access(1,12'h014,2,0,value);
      access_strb=0;access(1,12'h078,0,0,value);access_strb=15;
      access(0,12'h078,0,0,value);check(value==10,"zero strobe preserves batch");
      access_strb=1;access(1,12'h078,32'hffff0009,0,value);access_strb=15;
      access(0,12'h078,0,0,value);check(value==9,"partial byte merged before validation");
      access(1,12'h078,10,0,value);access(1,12'h07c,0,0,value);
      for(int n=0;n<9;n++)begin
        @(negedge clk_i);stream_result_published_i=1;
        @(negedge clk_i);stream_result_published_i=0;
      end
      access(1,12'h014,2,0,value);check(!irq_o,"W1C retains unpublished batch count");
      // Accepted W1C and tenth publication on exactly the same rising edge.
      @(negedge clk_i);cfg_req_valid_i=1;cfg_req_write_i=1;cfg_req_addr_i=12'h014;
      cfg_req_wdata_i=2;cfg_req_wstrb_i=15;stream_result_published_i=1;
      @(posedge clk_i);check(cfg_req_ready_o,"same-edge ACK accepted");
      @(negedge clk_i);cfg_req_valid_i=0;stream_result_published_i=0;
      check(irq_o,"batch threshold wins same-edge W1C");
      while(!cfg_rsp_valid_o)@(negedge clk_i);
      cfg_rsp_ready_i=1;@(negedge clk_i);cfg_rsp_ready_i=0;
      @(negedge clk_i);flush_i=1;
      @(negedge clk_i);flush_i=0;
      access(0,12'h078,0,0,value);check(value==10&&!irq_o,"flush keeps config but clears batch");
      $display("STREAM_BATCH_IRQ_PASS");
      $display("STREAM_RESULT_IRQ_PASS");
    end else begin
      access(1,12'h010,2,1,value); // legacy CSR contract remains bit0-only
    end
    $display("D07_JOIN_PASS cases=6 checks=%0d",checks);
    $finish;
  end
  initial begin if($test$plusargs("CADENCE")) #50000000; else #100000; $fatal(1,"D07_JOIN timeout"); end
endmodule
