`timescale 1ns/1ps
// One-clock, backpressurable PCM16 ingress. Physical ring indices are separate
// from 40-bit absolute sample ownership. No 16000-sample job boundary exists.
module kws_fe_continuous_pcm_ring (
  input logic clk_i, rst_ni, flush_i, begin_i,
  input logic [15:0] epoch_i,
  input logic pcm_valid_i, output logic pcm_ready_o, input logic [15:0] pcm_i,
  input logic release_i, input logic [39:0] release_floor_i,
  output logic [39:0] loaded_end_o, retain_floor_o,
  output logic [10:0] level_o, output logic fault_o,
  input logic req_valid_i, output logic req_ready_o,
  input logic [39:0] addr_i, input logic [8:0] coeff_addr_i,
  input logic [31:0] tag_i,
  output logic rsp_valid_o, input logic rsp_ready_i,
  output logic [15:0] pcm_o, coeff_o,
  output logic [31:0] tag_o, output logic error_o
);
  `include "rtl/kws/frontend/kws_fe_hamming_table.svh"
  logic [15:0] pcm_mem [0:1023];
  logic [15:0] pcm_read_q, coeff_read_q;
  logic active_q, valid_q, bad_q;
  logic [15:0] epoch_q;
  logic [39:0] loaded_q, floor_q;
  logic [10:0] occupancy_q;
  wire active = rst_ni && !flush_i && !begin_i;
  wire bad_read = addr_i<floor_q || addr_i>=loaded_q || coeff_addr_i>=480 || tag_i[31:16]!=epoch_q;
  wire release_legal = active_q && release_floor_i>=floor_q && release_floor_i<=loaded_q && !valid_q && !req_valid_i;
  wire release_fire = release_i && release_legal;
  // A legal release advances by at most the owned capacity (1024). Its low
  // eleven-bit modular difference is therefore exact, even across ring wraps.
  // Keep the wide checks above; address truncation must never grant ownership.
  wire [10:0] release_count = release_floor_i[10:0]-floor_q[10:0];
  assign loaded_end_o=loaded_q;
  assign retain_floor_o=floor_q;
  assign level_o=occupancy_q;
  assign req_ready_o=active && active_q && !valid_q;
  wire read_fire=req_valid_i && req_ready_o;
  // A real accepted read gets the single RAM port. While its response is held,
  // loaders can write other slots without changing the captured response.
  // FULL releases become ready on the next cycle; there is no wide absolute
  // frontier subtraction or same-cycle release bypass on this external path.
  assign pcm_ready_o=active && active_q && !fault_o && occupancy_q<11'd1024 && !read_fire;
  wire load_fire=pcm_valid_i && pcm_ready_o;
  assign rsp_valid_o=active && valid_q;
  assign pcm_o=bad_q ? 16'd0 : pcm_read_q;
  assign coeff_o=bad_q ? 16'd0 : coeff_read_q;
  assign error_o=bad_q;
  always_ff @(posedge clk_i) begin
    if (read_fire && !bad_read) begin
      pcm_read_q<=pcm_mem[addr_i[9:0]];
      coeff_read_q<=HAMMING_Q15[coeff_addr_i];
    end else if (load_fire) pcm_mem[loaded_q[9:0]]<=pcm_i;
  end
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      active_q<=0;valid_q<=0;bad_q<=0;epoch_q<=0;loaded_q<=0;floor_q<=0;occupancy_q<=0;fault_o<=0;tag_o<=0;
    end else if (flush_i) begin
      active_q<=0;valid_q<=0;bad_q<=0;loaded_q<=0;floor_q<=0;occupancy_q<=0;fault_o<=0;
    end else if (begin_i) begin
      active_q<=1;valid_q<=0;bad_q<=0;epoch_q<=epoch_i;loaded_q<=0;floor_q<=0;occupancy_q<=0;fault_o<=0;
    end else begin
      if (rsp_valid_o && rsp_ready_i) valid_q<=0;
      if (read_fire) begin valid_q<=1;bad_q<=bad_read;tag_o<=tag_i;if(bad_read) fault_o<=1;end
      if (load_fire) loaded_q<=loaded_q+40'd1;
      case ({release_fire,load_fire})
        2'b01: occupancy_q<=occupancy_q+11'd1;
        2'b10: occupancy_q<=occupancy_q-release_count;
        2'b11: occupancy_q<=occupancy_q-release_count+11'd1;
        default: begin end
      endcase
      if (release_i) begin
        if (!release_legal) fault_o<=1;
        else floor_q<=release_floor_i;
      end
    end
  end
endmodule
