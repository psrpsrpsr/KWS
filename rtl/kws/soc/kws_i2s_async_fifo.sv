`timescale 1ns/1ps
// Independent source clock may stop. Reset both domains only on system reset;
// sessions retire through the FIFO and never reset pointers at STOP/ABORT.
// B-03c: Pure 2-FF Gray synchronizers (no sync-clear combinational gate before stage 1).
// B-04: Synchronous-read dual-port RAM (infers BRAM / SRAM) + 1-word FWFT prefetch
//       register, keeping the exact external valid/ready/empty/attached contract
//       and full 1-word/cycle throughput without 25k-FF / 35k-LUT async-read bloat.
module kws_i2s_async_fifo #(parameter integer ADDR_BITS=9) (
  input logic rst_ni, src_clk_i, dst_clk_i,
  input logic [48:0] src_data_i,
  input logic src_valid_i,
  output logic src_ready_o,
  output logic [48:0] dst_data_o,
  output logic dst_valid_o,
  input logic dst_ready_i,
  output logic dst_empty_o, attached_o
);
  localparam integer P=ADDR_BITS+1;
  (* ram_style="block" *) logic [48:0] mem [0:(1<<ADDR_BITS)-1];

  // Binary/Gray pointers for the RAM array.
  // Source increments wbin on src handshake; destination increments rbin when
  // fetching a word from RAM into the 1-entry FWFT output register (out_data_q).
  logic [P-1:0] wbin,rbin,wgray,rgray,wnext,rnext,wgnext,rgnext;
  (* ASYNC_REG="TRUE" *) logic [P-1:0] rgray_s1,rgray_s2,wgray_d1,wgray_d2;
  (* ASYNC_REG="TRUE" *) logic [1:0] src_reset_q,dst_reset_q;
  logic full_q,ram_empty_q,out_valid_q;
  logic [48:0] out_data_q;
  logic src_fire,dst_fire,ram_read_en;

  initial begin
    if(ADDR_BITS<2) $error("kws_i2s_async_fifo requires ADDR_BITS >= 2");
  end

  // Reset release synchronizers (independent per clock domain).
  always_ff @(posedge src_clk_i or negedge rst_ni)
    if(!rst_ni) src_reset_q<=2'b00; else src_reset_q<={src_reset_q[0],1'b1};
  always_ff @(posedge dst_clk_i or negedge rst_ni)
    if(!rst_ni) dst_reset_q<=2'b00; else dst_reset_q<={dst_reset_q[0],1'b1};

  // Pure 2-FF Gray pointer synchronizers (no combinational sync-clear on D input).
  always_ff @(posedge src_clk_i or negedge rst_ni) begin
    if(!rst_ni) begin rgray_s1<='0; rgray_s2<='0; end
    else begin rgray_s1<=rgray; rgray_s2<=rgray_s1; end
  end
  always_ff @(posedge dst_clk_i or negedge rst_ni) begin
    if(!rst_ni) begin wgray_d1<='0; wgray_d2<='0; end
    else begin wgray_d1<=wgray; wgray_d2<=wgray_d1; end
  end

  // Source domain control & synchronous RAM write port.
  assign src_ready_o=src_reset_q[1]&&!full_q;
  assign src_fire=src_valid_i&&src_ready_o;
  assign wnext=wbin+{{(P-1){1'b0}},src_fire};
  assign wgnext=(wnext>>1)^wnext;

  always_ff @(posedge src_clk_i or negedge rst_ni) begin
    if(!rst_ni) begin wbin<='0; wgray<='0; full_q<=1'b0; end
    else if(!src_reset_q[1]) begin wbin<='0; wgray<='0; full_q<=1'b0; end
    else begin
      wbin<=wnext;
      wgray<=wgnext;
      full_q<=wgnext=={~rgray_s2[P-1:P-2],rgray_s2[P-3:0]};
    end
  end

  // Simple dual-port RAM inference: separate clock-only write & read blocks (no reset on mem).
  always_ff @(posedge src_clk_i) begin
    if(src_fire) mem[wbin[ADDR_BITS-1:0]]<=src_data_i;
  end

  // Destination domain: 1-word FWFT prefetch from synchronous RAM read port.
  assign attached_o=dst_reset_q[1];
  assign dst_valid_o=dst_reset_q[1]&&out_valid_q;
  assign dst_data_o=out_data_q;
  // Report empty only when both RAM and the prefetched output register are empty.
  assign dst_empty_o=ram_empty_q&&!out_valid_q;
  assign dst_fire=dst_valid_o&&dst_ready_i;
  assign ram_read_en=dst_reset_q[1]&&!ram_empty_q&&(!out_valid_q||dst_ready_i);
  assign rnext=rbin+{{(P-1){1'b0}},ram_read_en};
  assign rgnext=(rnext>>1)^rnext;

  always_ff @(posedge dst_clk_i) begin
    if(ram_read_en) out_data_q<=mem[rbin[ADDR_BITS-1:0]];
  end

  always_ff @(posedge dst_clk_i or negedge rst_ni) begin
    if(!rst_ni) begin rbin<='0; rgray<='0; ram_empty_q<=1'b1; out_valid_q<=1'b0; end
    else if(!dst_reset_q[1]) begin rbin<='0; rgray<='0; ram_empty_q<=1'b1; out_valid_q<=1'b0; end
    else begin
      rbin<=rnext;
      rgray<=rgnext;
      ram_empty_q<=rgnext==wgray_d2;
      if(ram_read_en) out_valid_q<=1'b1;
      else if(dst_fire) out_valid_q<=1'b0;
    end
  end
endmodule
