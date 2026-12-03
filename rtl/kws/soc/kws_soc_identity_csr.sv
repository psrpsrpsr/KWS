`timescale 1ns/1ps
// Full loader coverage plus host-declared identity. This is not an SRAM hash engine.
module kws_soc_identity_csr (
  input logic clk_i,rst_ni,locked_i,invalidate_i,
  input logic flush_i=1'b0,
  input logic req_valid_i,output logic req_ready_o,input logic req_write_i,
  input logic [11:0] req_addr_i,input logic [31:0] req_data_i,input logic [3:0] req_strb_i,
  output logic rsp_valid_o,input logic rsp_ready_i,output logic [31:0] rsp_data_o,output logic rsp_error_o,
  input logic model_valid_i,input logic [31:0] model_id_i,
  input logic [11:0] model_parameter_used_i,input logic [12:0] model_lut_used_i,
  input logic weight_commit_i,input logic [1:0] weight_bank_i,input logic [8:0] weight_row_i,input logic [3:0] weight_strb_i,
  input logic parameter_commit_i,input logic [1:0] parameter_bank_i,input logic [8:0] parameter_row_i,
  input logic lut_commit_i,input logic [11:0] lut_addr_i,
  input logic [31:0] session_status_i,session_error_i,samples_i,producer_i,
  output logic published_o,output logic [31:0] generation_o,output logic [255:0] image_sha_o
);
  import kws_soc_pkg::*;
  `include "rtl/kws/stream/kws_stream_profile.svh"
  logic [8191:0] weight_seen;
  logic [STREAM_PARAMETER_RECORDS-1:0] parameter_seen;
  logic [(STREAM_LUT_BYTES>0?STREAM_LUT_BYTES:1)-1:0] lut_seen;
  logic loading_q,valid_q;
  logic [255:0] sha_q;
  logic complete,write_bad;
  logic [31:0] read_data;
  assign complete=(&weight_seen)&&(&parameter_seen)&&((STREAM_LUT_BYTES==0)||(&lut_seen));
  assign published_o=valid_q&&model_valid_i&&model_id_i==MODEL_ID;
  assign image_sha_o=sha_q;
  assign req_ready_o=rst_ni&&!rsp_valid_o;
  always_comb begin
    read_data=0;write_bad=0;
    case({20'b0,req_addr_i})
      CSR_VERSION:read_data=STR1_SESSION_ABI_VERSION;
      CSR_HW_PROFILE:read_data=kws_macro_profile_pkg::PROFILE_ID;
      CSR_PRODUCT_VERSION:read_data=PRODUCT_VERSION;
      CSR_MODEL_CONTROL:begin
        if(req_write_i && (locked_i||req_strb_i!=4'hf||
           (req_data_i!=CSR_MODEL_BEGIN&&req_data_i!=CSR_MODEL_PUBLISH)))write_bad=1;
        if(req_write_i&&req_data_i==CSR_MODEL_PUBLISH &&
           (!loading_q||!complete||!model_valid_i||model_id_i!=MODEL_ID||
            model_parameter_used_i!=MODEL_PARAMETER_RECORDS||model_lut_used_i!=MODEL_LUT_BYTES||
            sha_q!=MODEL_IMAGE_SHA256||STREAM_IMAGE_SHA256!=MODEL_IMAGE_SHA256||
            STREAM_PARAMETER_RECORDS!=MODEL_PARAMETER_RECORDS||STREAM_LUT_BYTES!=MODEL_LUT_BYTES||
            generation_o==32'hffffffff))write_bad=1;
      end
      CSR_MODEL_STATUS:read_data={29'b0,complete,loading_q,published_o};
      CSR_GENERATION:read_data=generation_o;
      CSR_SESSION_STATUS:read_data=session_status_i;
      CSR_SESSION_ERROR:read_data=session_error_i;
      CSR_SAMPLES:read_data=samples_i;
      CSR_PRODUCER:read_data=producer_i;
      default:begin
        if(req_addr_i>=CSR_IMAGE_SHA_BASE&&req_addr_i<CSR_IMAGE_SHA_BASE+32)
          read_data=sha_q[8*(req_addr_i-CSR_IMAGE_SHA_BASE)+:32];
        else if(req_addr_i>=CSR_SCHEDULE_SHA_BASE&&req_addr_i<CSR_SCHEDULE_SHA_BASE+32)
          read_data=MODEL_SCHEDULE_SHA256[8*(req_addr_i-CSR_SCHEDULE_SHA_BASE)+:32];
        else write_bad=1;
      end
    endcase
    if(req_addr_i[1:0]!=0)write_bad=1;
    if(req_write_i&&req_addr_i!=CSR_MODEL_CONTROL) begin
      if(!(req_addr_i>=CSR_IMAGE_SHA_BASE&&req_addr_i<CSR_IMAGE_SHA_BASE+32) ||
         locked_i||!loading_q||req_strb_i!=4'hf)write_bad=1;
    end
  end
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin
      rsp_valid_o<=0;rsp_data_o<=0;rsp_error_o<=0;valid_q<=0;loading_q<=0;
      generation_o<=0;sha_q<=0;weight_seen<=0;parameter_seen<=0;lut_seen<=0;
    end else if(flush_i) begin
      // Match abi2_kws_csr D08 contract: published model & generation survive
      // cooperative/safe flush; only in-flight response/incomplete staging clears.
      rsp_valid_o<=0;rsp_data_o<=0;rsp_error_o<=0;loading_q<=0;
    end else begin
      if(rsp_valid_o&&rsp_ready_i)rsp_valid_o<=0;
      if(invalidate_i||weight_commit_i||parameter_commit_i||lut_commit_i)valid_q<=0;
      if(loading_q)begin
        if(weight_commit_i) for(integer b=0;b<4;b++)
          if(weight_strb_i[b])weight_seen[({weight_row_i,weight_bank_i}*4)+b]<=1;
        if(parameter_commit_i&&{parameter_row_i,parameter_bank_i}<STREAM_PARAMETER_RECORDS)
          parameter_seen[{parameter_row_i,parameter_bank_i}]<=1;
        if(lut_commit_i&&lut_addr_i<STREAM_LUT_BYTES)lut_seen[lut_addr_i]<=1;
      end
      if(req_valid_i&&req_ready_o)begin
        rsp_valid_o<=1;rsp_data_o<=read_data;rsp_error_o<=write_bad;
        if(req_write_i&&!write_bad)begin
          if(req_addr_i==CSR_MODEL_CONTROL)begin
            if(req_data_i==CSR_MODEL_BEGIN)begin
              valid_q<=0;loading_q<=1;weight_seen<=0;parameter_seen<=0;lut_seen<=0;sha_q<=0;
            end else begin valid_q<=1;loading_q<=0;generation_o<=generation_o+32'd1;end
          end else sha_q[8*(req_addr_i-CSR_IMAGE_SHA_BASE)+:32]<=req_data_i;
        end
      end
    end
  end
endmodule
