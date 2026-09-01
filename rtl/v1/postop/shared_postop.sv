`timescale 1ns/1ps

module shared_postop (
  input  logic                              clk_i,
  input  logic                              rst_ni,
  input  logic                              flush_i,

  // One configuration covers every result packet of one descriptor.  It is
  // retained until the last post_result transaction is accepted downstream.
  input  logic                              op_cfg_valid_i,
  output logic                              op_cfg_ready_o,
  input  kws_npu_pkg::op_cmd_t              op_cfg_i,

  input  logic                              eng_valid_i,
  output logic                              eng_ready_o,
  input  kws_npu_pkg::eng_result_t          eng_result_i,
  // Four raw 128-bit parameter records, lane 0 in param_raw_i[0].
  input  logic [3:0][127:0]                 param_raw_i,

  // Connects directly to model_sram_subsys's four-copy LUT read channel.
  output logic                              lut_req_valid_o,
  input  logic                              lut_req_ready_i,
  output logic [3:0][7:0]                   lut_req_addr_o,
  output logic [3:0]                        lut_req_lane_valid_o,
  input  logic                              lut_rsp_valid_i,
  output logic                              lut_rsp_ready_o,
  input  logic [3:0][7:0]                   lut_rsp_data_i,

  output logic                              post_valid_o,
  input  logic                              post_ready_i,
  output kws_npu_pkg::post_result_t         post_result_o,
  output logic                              busy_o
);
  import kws_npu_pkg::*;

  typedef enum logic [1:0] {
    WORK_IDLE,
    WORK_LUT_REQ,
    WORK_LUT_RSP
  } work_state_e;

  work_state_e work_state_q;
  logic        cfg_active_q;
  logic        fuse_add_q;
  logic        fuse_relu_q;
  logic        fuse_silu_q;

  eng_result_t work_packet_q;
  wide56_t     work_affine_q [0:3];

  logic         post_valid_q;
  post_result_t post_result_q;

  function automatic wide56_t affine_lane(
    input logic signed [39:0] acc,
    input logic [127:0]       param_raw,
    input logic               add_enable
  );
    logic signed [15:0] multiplier;
    logic [5:0]         shift;
    npu_round_e         round_mode;
    act24_t             addend;
    wide56_t            product;
    wide56_t            shifted;
    wide56_t            addend_ext;
    begin
      multiplier = $signed(param_raw[15:0]);
      shift       = param_raw[21:16];
      round_mode  = npu_round_e'(param_raw[23:22]);
      addend      = $signed(param_raw[55:32]);

      product = $signed(acc) * multiplier;
      shifted = shift_round56(product, shift, round_mode);
      addend_ext = $signed({{32{addend[23]}}, addend});
      if (add_enable) begin
        return shifted + addend_ext;
      end
      return shifted;
    end
  endfunction

  function automatic logic [7:0] silu_lut_addr(input wide56_t value);
    wide56_t integer_part;
    begin
      integer_part = value >>> 16;
      if (integer_part < -56'sd128) begin
        return 8'd0;
      end
      if (integer_part > 56'sd127) begin
        return 8'd255;
      end
      return integer_part[7:0] + 8'd128;
    end
  endfunction

  function automatic act24_t activate_and_saturate(
    input wide56_t    affine,
    input logic [7:0] lut_value,
    input logic       use_silu,
    input logic       use_relu
  );
    logic signed [63:0] affine_ext;
    logic signed [63:0] lut_ext;
    logic signed [63:0] silu_product;
    logic signed [63:0] silu_shifted;
    wide56_t            activated;
    begin
      activated = affine;
      if (use_silu) begin
        affine_ext  = {{8{affine[55]}}, affine};
        lut_ext     = $signed({56'd0, lut_value});
        silu_product = affine_ext * lut_ext;
        silu_shifted = silu_product >>> 8;
        activated    = $signed(silu_shifted[55:0]);
      end
      if (use_relu && activated[55]) begin
        activated = '0;
      end
      return sat24(activated);
    end
  endfunction

  assign op_cfg_ready_o = rst_ni && !flush_i && !cfg_active_q &&
                          (work_state_q == WORK_IDLE) && !post_valid_q;

  // The baseline permits one packet in flight.  All inputs, parameters and
  // metadata are captured atomically on this handshake.
  assign eng_ready_o = rst_ni && !flush_i && cfg_active_q &&
                       (work_state_q == WORK_IDLE) && !post_valid_q;

  assign lut_req_valid_o      = rst_ni && !flush_i &&
                                (work_state_q == WORK_LUT_REQ);
  assign lut_req_lane_valid_o = work_packet_q.lane_valid;
  // On abort, consume an already-issued registered LUT response locally even
  // though the work item has been discarded. This keeps the one-entry model
  // SRAM response slot from poisoning the next job.
  assign lut_rsp_ready_o      = rst_ni &&
                                (flush_i ||
                                 ((work_state_q == WORK_LUT_RSP) &&
                                  !post_valid_q));

  always_comb begin : p_lut_address
    integer lane;
    lut_req_addr_o = '0;
    for (lane = 0; lane < 4; lane = lane + 1) begin
      if (work_packet_q.lane_valid[lane]) begin
        lut_req_addr_o[lane] = silu_lut_addr(work_affine_q[lane]);
      end
    end
  end

  assign post_valid_o  = post_valid_q;
  assign post_result_o = post_result_q;
  assign busy_o        = cfg_active_q || post_valid_q ||
                         (work_state_q != WORK_IDLE);

  always_ff @(posedge clk_i or negedge rst_ni) begin : p_postop
    integer lane;
    wide56_t affine_value;
    if (!rst_ni) begin
      work_state_q  <= WORK_IDLE;
      cfg_active_q  <= 1'b0;
      fuse_add_q    <= 1'b0;
      fuse_relu_q   <= 1'b0;
      fuse_silu_q   <= 1'b0;
      work_packet_q <= '0;
      post_valid_q  <= 1'b0;
      post_result_q <= '0;
      for (lane = 0; lane < 4; lane = lane + 1) begin
        work_affine_q[lane] <= '0;
      end
    end else if (flush_i) begin
      work_state_q <= WORK_IDLE;
      cfg_active_q <= 1'b0;
      post_valid_q <= 1'b0;
    end else begin
      if (op_cfg_valid_i && op_cfg_ready_o) begin
        cfg_active_q <= 1'b1;
        fuse_add_q   <= op_cfg_i.desc.fuse_bias ||
                        op_cfg_i.desc.fuse_bn ||
                        op_cfg_i.desc.fuse_ssn;
        fuse_relu_q  <= op_cfg_i.desc.fuse_relu;
        fuse_silu_q  <= op_cfg_i.desc.fuse_silu;
      end

      if (post_valid_q && post_ready_i) begin
        post_valid_q <= 1'b0;
        if (post_result_q.last_elem) begin
          cfg_active_q <= 1'b0;
        end
      end

      if (eng_valid_i && eng_ready_o) begin
        if (fuse_silu_q) begin
          work_packet_q <= eng_result_i;
          for (lane = 0; lane < 4; lane = lane + 1) begin
            work_affine_q[lane] <=
                affine_lane($signed(eng_result_i.lane_data[lane]),
                            param_raw_i[lane], fuse_add_q);
          end
          work_state_q <= WORK_LUT_REQ;
        end else begin
          post_result_q.job_id     <= eng_result_i.job_id;
          post_result_q.op_tag     <= eng_result_i.op_tag;
          post_result_q.desc_index <= eng_result_i.desc_index;
          post_result_q.lane_valid <= eng_result_i.lane_valid;
          post_result_q.dst_addr   <= eng_result_i.dst_addr;
          post_result_q.last_elem  <= eng_result_i.last_elem;
          for (lane = 0; lane < 4; lane = lane + 1) begin
            affine_value =
                affine_lane($signed(eng_result_i.lane_data[lane]),
                            param_raw_i[lane], fuse_add_q);
            if (eng_result_i.lane_valid[lane]) begin
              post_result_q.lane_data[lane] <=
                  activate_and_saturate(affine_value, 8'd0, 1'b0,
                                        fuse_relu_q);
            end else begin
              post_result_q.lane_data[lane] <= '0;
            end
          end
          post_valid_q <= 1'b1;
        end
      end

      if ((work_state_q == WORK_LUT_REQ) &&
          lut_req_valid_o && lut_req_ready_i) begin
        work_state_q <= WORK_LUT_RSP;
      end

      if ((work_state_q == WORK_LUT_RSP) &&
          lut_rsp_valid_i && lut_rsp_ready_o) begin
        post_result_q.job_id     <= work_packet_q.job_id;
        post_result_q.op_tag     <= work_packet_q.op_tag;
        post_result_q.desc_index <= work_packet_q.desc_index;
        post_result_q.lane_valid <= work_packet_q.lane_valid;
        post_result_q.dst_addr   <= work_packet_q.dst_addr;
        post_result_q.last_elem  <= work_packet_q.last_elem;
        for (lane = 0; lane < 4; lane = lane + 1) begin
          if (work_packet_q.lane_valid[lane]) begin
            post_result_q.lane_data[lane] <=
                activate_and_saturate(work_affine_q[lane],
                                      lut_rsp_data_i[lane], 1'b1, 1'b0);
          end else begin
            post_result_q.lane_data[lane] <= '0;
          end
        end
        post_valid_q <= 1'b1;
        work_state_q <= WORK_IDLE;
      end
    end
  end

endmodule
