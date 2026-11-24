`timescale 1ns/1ps
// Combinational STR1 validation. Caller snapshots only after error_o==0.
module kws_soc_descriptor_decode (
  input logic [1023:0] descriptor_i,
  input logic [63:0] descriptor_addr_i,
  input logic [31:0] generation_i,
  output logic [31:0] error_o,
  output logic [63:0] ring_addr_o, control_addr_o,
  output logic [31:0] ring_slots_o, sample_limit_o, i2s_clkcfg_o,
  output logic pcm_high_o, channel_o
);
  import kws_soc_pkg::*;
  logic [31:0] words [0:31];
  logic [64:0] ring_end, control_end, descriptor_end;
  logic reserved_bad, clkcfg_bad;
  function automatic logic in_l2(input logic [63:0] base, input logic [64:0] last);
    return !last[64] && base[63:32]==0 && last>{1'b0,base} &&
      ((base>=64'h1c000000 && last<=65'h1c008000) ||
       (base>=64'h1c008000 && last<=65'h1c010000) ||
       (base>=64'h1c010000 && last<=65'h1c090000));
  endfunction
  function automatic logic overlap(input logic [63:0] a,b, input logic [64:0] ae,be);
    return {1'b0,a}<be && {1'b0,b}<ae;
  endfunction
  for(genvar i=0;i<32;i++) assign words[i]=descriptor_i[32*i+:32];
  assign ring_addr_o={words[DESC_W_RING_HI],words[DESC_W_RING_LO]};
  assign control_addr_o={words[DESC_W_CONTROL_HI],words[DESC_W_CONTROL_LO]};
  assign ring_slots_o=words[DESC_W_RING_SLOTS];
  assign sample_limit_o=words[DESC_W_SAMPLE_LIMIT];
  assign i2s_clkcfg_o=words[DESC_W_I2S_CLKCFG];
  assign pcm_high_o=words[DESC_W_PCM_FORMAT]==PCM_S16_HIGH;
  assign channel_o=words[DESC_W_CHANNEL][0];
  assign ring_end={1'b0,ring_addr_o}+({33'b0,ring_slots_o}<<$clog2(RECORD_BYTES));
  assign control_end={1'b0,control_addr_o}+65'd64;
  assign descriptor_end={1'b0,descriptor_addr_i}+65'd128;
  assign clkcfg_bad = (i2s_clkcfg_o & I2S_CLKCFG_ZERO_MASK)!=0 ||
    ((i2s_clkcfg_o & I2S_CLKCFG_SRC_MASK)!=I2S_CLKCFG_SRC_INTERNAL &&
     (i2s_clkcfg_o & I2S_CLKCFG_SRC_MASK)!=I2S_CLKCFG_SRC_EXTERNAL) ||
    ((i2s_clkcfg_o & I2S_CLKCFG_SRC_MASK)==I2S_CLKCFG_SRC_EXTERNAL &&
     (i2s_clkcfg_o & I2S_CLKCFG_DIV_MASK)!=0);
  always_comb begin
    reserved_bad=0;
    for(integer i=17;i<32;i++) reserved_bad|=(words[i]!=0);
    error_o=ERR_NONE;
    if(words[DESC_W_MAGIC]!=DESC_MAGIC || words[DESC_W_VERSION]!=STR1_SESSION_ABI_VERSION ||
       words[DESC_W_BYTES]!=DESC_BYTES || words[DESC_W_FLAGS]!=0 || reserved_bad)
      error_o=ERR_DESCRIPTOR;
    else if(words[DESC_W_MODEL]!=MODEL_ID || words[DESC_W_PROGRAM]!=PROGRAM_ID ||
            words[DESC_W_GENERATION]!=generation_i) error_o=ERR_IDENTITY;
    else if(words[DESC_W_SAMPLE_RATE]!=SAMPLE_RATE || words[DESC_W_CHANNEL]>1 ||
            words[DESC_W_PCM_FORMAT]>PCM_S16_HIGH || clkcfg_bad) error_o=ERR_FORMAT;
    else if(ring_slots_o<2 || (ring_slots_o&(ring_slots_o-32'd1))!=0 ||
            ring_addr_o[4:0]!=0 || control_addr_o[5:0]!=0 || descriptor_addr_i[3:0]!=0 ||
            !in_l2(ring_addr_o,ring_end) || !in_l2(control_addr_o,control_end) ||
            !in_l2(descriptor_addr_i,descriptor_end) ||
            overlap(ring_addr_o,control_addr_o,ring_end,control_end) ||
            overlap(ring_addr_o,descriptor_addr_i,ring_end,descriptor_end) ||
            overlap(control_addr_o,descriptor_addr_i,control_end,descriptor_end)) error_o=ERR_ADDRESS;
  end
endmodule
