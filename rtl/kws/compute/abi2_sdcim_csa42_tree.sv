`timescale 1ns/1ps

// Structural 4:2 Compressor Carry-Save Adder (CSA) reduction tree for SA-SDCIM.
//
// Reduces N signed W-bit partial-product vectors (N = 32 or 64) plus an N-bit
// Booth sign-correction vector (neg_bits_i, representing +1 terms from two's
// complement one's-complement negation ~X + 1) to a single exact W-bit signed
// sum without any carry propagation inside the reduction tree.
//
// Hierarchy:
//   - N = 64: 16 -> 8 -> 4 -> 2 -> 1 levels of 4:2 compressors (5 CSA levels)
//   - N = 32:  8 -> 4 -> 2 -> 1 levels of 4:2 compressors (4 CSA levels)
//   - Root:   one 3:2 CSA absorbing popcount(neg_bits_i) + one W-bit CPA.
module abi2_sdcim_csa42_tree #(
  parameter int unsigned N = 32,
  parameter int unsigned W = 16
) (
  input  logic [N*W-1:0]      pp_flat_i,
  input  logic [N-1:0]        neg_bits_i,
  output logic [W-1:0]        root_s_o,
  output logic [W-1:0]        root_c_o,
  output logic signed [W-1:0] sum_o
);
  // Bitwise 3:2 Carry-Save Adder (Full Adder array).
  function automatic void csa32(
    input  logic [W-1:0] a,
    input  logic [W-1:0] b,
    input  logic [W-1:0] c,
    output logic [W-1:0] s_out,
    output logic [W-1:0] c_out
  );
    logic [W-1:0] carry_raw;
    begin
      s_out     = a ^ b ^ c;
      carry_raw = (a & b) | (b & c) | (a & c);
      c_out     = {carry_raw[W-2:0], 1'b0};
    end
  endfunction

  // Bitwise 4:2 Compressor: reduces 4 W-bit vectors to 2 W-bit vectors in
  // constant 2-FA depth with zero horizontal carry-ripple dependency.
  function automatic void comp42(
    input  logic [W-1:0] x1,
    input  logic [W-1:0] x2,
    input  logic [W-1:0] x3,
    input  logic [W-1:0] x4,
    output logic [W-1:0] sum_v,
    output logic [W-1:0] carry_v
  );
    logic [W-1:0] s1;
    logic [W-1:0] cout_h;
    logic [W-1:0] cin_h;
    logic [W-1:0] c_raw;
    begin
      s1      = x1 ^ x2 ^ x3;
      cout_h  = (x1 & x2) | (x2 & x3) | (x1 & x3);
      cin_h   = {cout_h[W-2:0], 1'b0};
      sum_v   = s1 ^ x4 ^ cin_h;
      c_raw   = (s1 & x4) | (s1 & cin_h) | (x4 & cin_h);
      carry_v = {c_raw[W-2:0], 1'b0};
    end
  endfunction

  logic [W-1:0] s32 [0:31];
  logic [W-1:0] s16 [0:15];
  logic [W-1:0] s08 [0:7];
  logic [W-1:0] s04 [0:3];
  logic [W-1:0] s02 [0:1];
  logic [W-1:0] neg_pop_ext;
  logic [W-1:0] root_s;
  logic [W-1:0] root_c;

  // Stage 0: N=64 -> 32 vectors, or N=32 direct unpack.
  generate
    if (N == 64) begin : gen_n64_stage0
      always_comb begin : p_stage0_64
        integer i;
        for (i = 0; i < 16; i = i + 1) begin
          comp42(
            pp_flat_i[(4*i + 0)*W +: W],
            pp_flat_i[(4*i + 1)*W +: W],
            pp_flat_i[(4*i + 2)*W +: W],
            pp_flat_i[(4*i + 3)*W +: W],
            s32[2*i],
            s32[2*i + 1]
          );
        end
      end
    end else if (N == 32) begin : gen_n32_stage0
      always_comb begin : p_stage0_32
        integer i;
        for (i = 0; i < 32; i = i + 1) begin
          s32[i] = pp_flat_i[i*W +: W];
        end
      end
    end else begin : gen_unsupported_n
      // Synthesis-safe fallback for non-32/64 experiments.
      always_comb begin : p_stage0_generic
        integer i;
        for (i = 0; i < 32; i = i + 1) begin
          s32[i] = (i < N) ? pp_flat_i[i*W +: W] : '0;
        end
      end
    end
  endgenerate

  // Stages 1..4: Structural 4:2 Compressor tree (32 -> 16 -> 8 -> 4 -> 2).
  always_comb begin : p_csa_tree
    integer i;
    integer neg_cnt;

    for (i = 0; i < 8; i = i + 1) begin
      comp42(s32[4*i], s32[4*i + 1], s32[4*i + 2], s32[4*i + 3],
             s16[2*i], s16[2*i + 1]);
    end

    for (i = 0; i < 4; i = i + 1) begin
      comp42(s16[4*i], s16[4*i + 1], s16[4*i + 2], s16[4*i + 3],
             s08[2*i], s08[2*i + 1]);
    end

    for (i = 0; i < 2; i = i + 1) begin
      comp42(s08[4*i], s08[4*i + 1], s08[4*i + 2], s08[4*i + 3],
             s04[2*i], s04[2*i + 1]);
    end

    comp42(s04[0], s04[1], s04[2], s04[3], s02[0], s02[1]);

    // Count active Booth sign-correction +1 terms (range 0..N).
    neg_cnt = 0;
    for (i = 0; i < N; i = i + 1) begin
      if (neg_bits_i[i]) begin
        neg_cnt = neg_cnt + 1;
      end
    end
    neg_pop_ext = W'(neg_cnt);

    // Final 3:2 CSA absorbs neg_pop_ext. Expose (root_s_o, root_c_o) directly
    // for 2-stage CSA/CPA pipelining as well as combined sum_o.
    csa32(s02[0], s02[1], neg_pop_ext, root_s, root_c);
    root_s_o = root_s;
    root_c_o = root_c;
    sum_o    = $signed(root_s + root_c);
  end
endmodule
