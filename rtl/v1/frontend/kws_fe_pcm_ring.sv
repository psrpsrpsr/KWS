`timescale 1ns/1ps
// Fixed-profile streaming PCM storage. Absolute indices describe the live
// interval; only the physical RAM address wraps at 1024 samples. The caller
// establishes a new generation only after all old DMA/operator owners drain.
// This module is independent of the default full-preload sample store.
module kws_fe_pcm_ring (
  input logic clk_i, rst_ni, flush_i, locked_i,
  input logic begin_valid_i, output logic begin_ready_o,
  input logic [15:0] begin_epoch_i,
  input logic close_i, discard_i,
  input logic release_valid_i, input logic [6:0] release_frame_i,
  output logic [10:0] raw_free_o,
  output logic primed_o, complete_o, protocol_error_o,
  input logic load_valid_i, output logic load_ready_o,
  input logic [13:0] load_addr_i, input logic [15:0] load_data_i,
  output logic load_error_o,
  input logic req_valid_i, output logic req_ready_o,
  input logic [13:0] pcm_addr_i, input logic [8:0] coeff_addr_i,
  input logic [31:0] tag_i,
  output logic rsp_valid_o, input logic rsp_ready_i,
  output logic [15:0] pcm_o, coeff_o,
  output logic [31:0] tag_o, output logic error_o
);
  `include "rtl/kws/frontend/kws_fe_hamming_table.svh"

  logic [15:0] pcm_mem [0:1023];
  logic [15:0] pcm_read_q, coeff_read_q;
  logic response_zero_q, valid_q;
  logic active_gen_q, close_q, discard_q;
  logic [15:0] epoch_q;
  logic [13:0] loaded_end_q, retain_floor_q;
  logic [7:0] release_count_q;

  logic enabled, close_now, stop_now;
  logic read_bad, resident, load_bad;
  logic begin_fire, req_fire, load_fire;
  logic real_read_fire, normal_write_fire;
  logic release_check, release_bad;
  logic [13:0] release_floor_q;
  logic [14:0] live_count, free_count;

  assign enabled = rst_ni && !flush_i;
  assign close_now = close_q || close_i;
  assign stop_now = close_now || discard_q || discard_i;

  // Full absolute indices, not wrapped addresses, determine validity/credit.
  // Under the metadata invariant, live_count is in [0,1024]. Extend operands
  // before subtraction so neither 1024 nor 16000 is truncated.
  assign live_count = {1'b0, loaded_end_q} - {1'b0, retain_floor_q};
  assign free_count = 15'd1024 - live_count;
  assign raw_free_o = free_count[10:0];
  assign primed_o = active_gen_q && loaded_end_q >= 14'd257;
  assign complete_o = active_gen_q && loaded_end_q == 14'd16000;

  // locked_i gates session replacement only. Streaming reads/writes remain
  // available while the core owns this generation. No ACK-to-begin bypass.
  assign begin_ready_o = enabled && !locked_i && !valid_q &&
                         !load_valid_i && !req_valid_i;
  assign begin_fire = begin_valid_i && begin_ready_o;

  assign read_bad = pcm_addr_i >= 14'd16000 || coeff_addr_i >= 9'd480 ||
                    tag_i[31:16] != epoch_q || pcm_addr_i < retain_floor_q;
  assign resident = pcm_addr_i < loaded_end_q;
  // Invalid requests complete with an error even under close. A valid future
  // request waits for data unless close permits a defined-zero drain reply.
  // discard alone is not permission to fabricate a sample response.
  assign req_ready_o = enabled && active_gen_q && !valid_q &&
                       (read_bad || resident || close_now);
  assign req_fire = req_valid_i && req_ready_o;
  assign real_read_fire = req_fire && !read_bad && resident;

  assign load_bad = load_addr_i >= 14'd16000 ||
                    (!stop_now && load_addr_i != loaded_end_q);
  // Only real resident reads own the PCM RAM port. Error/drain responses and
  // invalid/discard loads can handshake together without a second RAM port.
  // Credit is OLD metadata: a release cannot free space on this same edge.
  assign load_ready_o = enabled && active_gen_q &&
                        (load_bad || stop_now ||
                         (live_count < 15'd1024 && !real_read_fire));
  assign load_fire = load_valid_i && load_ready_o;
  assign normal_write_fire = load_fire && !load_bad && !stop_now;

  // The next legal floor is prepared at the PREVIOUS accepted release. The
  // release enable path therefore compares registers directly, without the
  // floor adder/count mux ahead of the comparison. No extra handshake cycle.
  // At count f=1..99, release_floor_q=160*(f+1)-256; f0/f100 are 0/16000.
  assign release_check = enabled && release_valid_i && !stop_now;
  assign release_bad = !active_gen_q || release_frame_i > 7'd100 ||
                       {1'b0, release_frame_i} != release_count_q ||
                       release_floor_q > loaded_end_q || valid_q || req_valid_i;

  assign rsp_valid_o = enabled && valid_q;
  assign pcm_o = response_zero_q ? 16'b0 : pcm_read_q;
  assign coeff_o = response_zero_q ? 16'b0 : coeff_read_q;

  // One synchronous PCM RAM port, no data-array or read-register reset.
  // Both enables inherit reset/flush gating from ready. An accepted begin
  // requires both input valids low, hence cannot overlap either RAM access.
  // Read and write are mutually exclusive; no read-during-write behavior or
  // same-edge producer forwarding is required.
  always_ff @(posedge clk_i) begin
    if (real_read_fire) begin
      pcm_read_q <= pcm_mem[pcm_addr_i[9:0]];
      coeff_read_q <= HAMMING_Q15[coeff_addr_i];
    end else if (normal_write_fire) begin
      pcm_mem[load_addr_i[9:0]] <= load_data_i;
    end
    // Payload is captured only on request acceptance and held until retired.
    // A subsequent close/discard or loader write cannot rewrite a real reply.
    if (req_fire) begin
      response_zero_q <= !real_read_fire;
      tag_o <= tag_i;
      error_o <= read_bad;
    end
  end

  // Reset/flush/begin invalidate metadata, not RAM contents. Repeated host
  // epochs are permitted; the generation barrier supplies storage isolation.
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      active_gen_q <= 1'b0;
      close_q <= 1'b0;
      discard_q <= 1'b0;
      epoch_q <= 16'b0;
      loaded_end_q <= 14'b0;
      retain_floor_q <= 14'b0;
      release_floor_q <= 14'b0;
      release_count_q <= 8'b0;
      valid_q <= 1'b0;
      load_error_o <= 1'b0;
      protocol_error_o <= 1'b0;
    end else if (flush_i) begin
      active_gen_q <= 1'b0;
      close_q <= 1'b0;
      discard_q <= 1'b0;
      epoch_q <= 16'b0;
      loaded_end_q <= 14'b0;
      retain_floor_q <= 14'b0;
      release_floor_q <= 14'b0;
      release_count_q <= 8'b0;
      valid_q <= 1'b0;
      load_error_o <= 1'b0;
      protocol_error_o <= 1'b0;
    end else if (begin_fire) begin
      active_gen_q <= 1'b1;
      close_q <= 1'b0;
      discard_q <= 1'b0;
      epoch_q <= begin_epoch_i;
      loaded_end_q <= 14'b0;
      retain_floor_q <= 14'b0;
      release_floor_q <= 14'b0;
      release_count_q <= 8'b0;
      valid_q <= 1'b0;
      load_error_o <= 1'b0;
      protocol_error_o <= 1'b0;
    end else begin
      close_q <= close_q || close_i;
      discard_q <= discard_q || discard_i;
      load_error_o <= load_fire && load_bad;

      if (valid_q && rsp_ready_i) valid_q <= 1'b0;
      if (req_fire) valid_q <= 1'b1;

      if (normal_write_fire) loaded_end_q <= loaded_end_q + 14'd1;

      // close/discard suppress release before malformed-input checks. Floor
      // validation uses OLD loaded_end even when a PCM write also occurs.
      if (release_check) begin
        if (release_bad) protocol_error_o <= 1'b1;
        else begin
          retain_floor_q <= release_floor_q;
          release_count_q <= release_count_q + 8'd1;
          case (release_count_q)
            8'd0: release_floor_q <= 14'd64;
            8'd99, 8'd100: release_floor_q <= 14'd16000;
            default: release_floor_q <= release_floor_q + 14'd160;
          endcase
        end
      end
      if ((req_fire && read_bad) || (load_fire && load_bad))
        protocol_error_o <= 1'b1;
    end
  end
endmodule
