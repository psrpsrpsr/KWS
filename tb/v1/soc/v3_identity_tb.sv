`timescale 1ns/1ps
module v3_identity_tb;
  import kws_soc_pkg::*;
  logic clk_i=0,rst_ni=0,locked_i=0,invalidate_i=0;
  logic req_valid_i=0,req_ready_o,req_write_i=1;
  logic[11:0] req_addr_i=0;
  logic[31:0] req_data_i=0,rsp_data_o;
  logic[3:0] req_strb_i=15;
  logic rsp_valid_o,rsp_ready_i=1,rsp_error_o;
  logic model_valid_i=1;
  logic[31:0] model_id_i=MODEL_ID;
  logic[11:0] model_parameter_used_i=MODEL_PARAMETER_RECORDS;
  logic[12:0] model_lut_used_i=MODEL_LUT_BYTES;
  logic weight_commit_i=0,parameter_commit_i=0,lut_commit_i=0;
  logic[1:0] weight_bank_i=0,parameter_bank_i=0;
  logic[8:0] weight_row_i=0,parameter_row_i=0;
  logic[3:0] weight_strb_i=15;
  logic[11:0] lut_addr_i=0;
  logic[31:0] session_status_i=0,session_error_i=0,samples_i=0,producer_i=0;
  logic published_o;logic[31:0] generation_o;logic[255:0] image_sha_o;
  integer checks=0;
  kws_soc_identity_csr dut(.*);
  always #5 clk_i=~clk_i;
  task automatic write_reg(input logic[11:0] addr,input logic[31:0] data,input bit error=0);
    @(negedge clk_i);req_valid_i=1;req_addr_i=addr;req_data_i=data;
    do @(posedge clk_i);while(!req_ready_o);
    @(negedge clk_i);req_valid_i=0;
    if(!rsp_valid_o||rsp_error_o!==error)$fatal(1,"identity response addr=%h err=%b expected=%b",addr,rsp_error_o,error);
    checks++;
    @(negedge clk_i);
  endtask
  initial begin
    repeat(3)@(negedge clk_i);rst_ni=1;
    write_reg(CSR_MODEL_CONTROL,CSR_MODEL_BEGIN);
    write_reg(CSR_MODEL_CONTROL,CSR_MODEL_PUBLISH,1);
    for(integer i=0;i<2048;i++)begin
      @(negedge clk_i);weight_commit_i=1;weight_bank_i=i%4;weight_row_i=i/4;
    end
    @(negedge clk_i);weight_commit_i=0;
    // A single missing parameter must prevent publication, even with zero LUT.
    for(integer i=0;i<MODEL_PARAMETER_RECORDS-1;i++)begin
      @(negedge clk_i);parameter_commit_i=1;parameter_bank_i=i%4;parameter_row_i=i/4;
    end
    @(negedge clk_i);parameter_commit_i=0;
    for(integer i=0;i<MODEL_LUT_BYTES;i++)begin
      @(negedge clk_i);lut_commit_i=1;lut_addr_i=i;
    end
    @(negedge clk_i);lut_commit_i=0;
    for(integer i=0;i<8;i++)write_reg(CSR_IMAGE_SHA_BASE+i*4,MODEL_IMAGE_SHA256[i*32+:32]);
    write_reg(CSR_MODEL_CONTROL,CSR_MODEL_PUBLISH,1);
    @(negedge clk_i);parameter_commit_i=1;parameter_bank_i=(MODEL_PARAMETER_RECORDS-1)%4;parameter_row_i=(MODEL_PARAMETER_RECORDS-1)/4;
    @(negedge clk_i);parameter_commit_i=0;
    model_parameter_used_i=MODEL_PARAMETER_RECORDS-1;
    write_reg(CSR_MODEL_CONTROL,CSR_MODEL_PUBLISH,1);model_parameter_used_i=MODEL_PARAMETER_RECORDS;
    model_lut_used_i=MODEL_LUT_BYTES+1;
    write_reg(CSR_MODEL_CONTROL,CSR_MODEL_PUBLISH,1);model_lut_used_i=MODEL_LUT_BYTES;
    model_id_i=MODEL_ID^1;write_reg(CSR_MODEL_CONTROL,CSR_MODEL_PUBLISH,1);model_id_i=MODEL_ID;
    write_reg(CSR_IMAGE_SHA_BASE,MODEL_IMAGE_SHA256[31:0]^1);
    write_reg(CSR_MODEL_CONTROL,CSR_MODEL_PUBLISH,1);
    write_reg(CSR_IMAGE_SHA_BASE,MODEL_IMAGE_SHA256[31:0]);
    locked_i=1;write_reg(CSR_MODEL_CONTROL,CSR_MODEL_PUBLISH,1);locked_i=0;
    write_reg(CSR_MODEL_CONTROL,CSR_MODEL_PUBLISH);
    if(!published_o||generation_o!=1)$fatal(1,"valid complete image was not published");
    write_reg(CSR_MODEL_CONTROL,CSR_MODEL_PUBLISH,1);
    @(negedge clk_i);weight_commit_i=1;
    @(negedge clk_i);weight_commit_i=0;
    if(published_o||generation_o!=1)$fatal(1,"write did not invalidate published model");
    $display("v3_identity_tb PASS checks=%0d zero_lut=%0d",checks,MODEL_LUT_BYTES==0);$finish;
  end
  initial begin #2000000;$fatal(1,"watchdog");end
endmodule
