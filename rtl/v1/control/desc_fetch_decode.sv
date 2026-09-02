`timescale 1ns/1ps

module desc_fetch_decode (
  input  logic                         clk_i,
  input  logic                         rst_ni,

  input  logic                         fetch_valid_i,
  output logic                         fetch_ready_o,
  input  logic [15:0]                  fetch_job_id_i,
  input  logic [6:0]                   fetch_desc_index_i,
  input  logic                         fetch_desc_bank_i,
  input  logic                         fetch_src_role_is_b_i,
  input  logic [6:0]                   fetch_desc_count_i,

  output logic                         desc_req_valid_o,
  input  logic                         desc_req_ready_i,
  output logic                         desc_req_bank_o,
  output logic [6:0]                   desc_req_index_o,
  output logic [6:0]                   desc_req_count_o,
  input  logic                         desc_rsp_valid_i,
  output logic                         desc_rsp_ready_o,
  input  kws_npu_pkg::npu_desc_raw_t   desc_rsp_raw_i,
  input  logic                         desc_rsp_bounds_error_i,

  output logic                         op_valid_o,
  input  logic                         op_ready_i,
  output kws_npu_pkg::op_cmd_t         op_o,

  output logic                         err_valid_o,
  input  logic                         err_ready_i,
  output kws_npu_pkg::npu_error_event_t err_o
);

  import kws_npu_pkg::*;

  // detail values are local to BAD_DESCRIPTOR and intentionally stable ABI
  // candidates for ERROR_STATUS.detail.
  localparam logic [7:0] DETAIL_FETCH_RANGE = 8'h01;
  localparam logic [7:0] DETAIL_RESERVED    = 8'h02;
  localparam logic [7:0] DETAIL_ENUM_ENGINE = 8'h03;
  localparam logic [7:0] DETAIL_FLAGS       = 8'h04;
  localparam logic [7:0] DETAIL_SHAPE       = 8'h05;
  localparam logic [7:0] DETAIL_GEOMETRY    = 8'h06;
  localparam logic [7:0] DETAIL_LAST        = 8'h07;
  localparam logic [7:0] DETAIL_SPAD_RANGE  = 8'h08;
  localparam logic [7:0] DETAIL_WEIGHT      = 8'h09;
  localparam logic [7:0] DETAIL_PARAMETER   = 8'h0a;
  localparam logic [7:0] DETAIL_OUT_COUNT   = 8'h0b;

  localparam int unsigned WEIGHT_BYTES =
      ACT_BANKS * WEIGHT_BANK_DEPTH * 4;

  typedef enum logic [2:0] {
    ST_IDLE,
    ST_REQ,
    ST_RSP,
    ST_OP,
    ST_ERR
  } state_e;

  state_e           state_q;
  logic [15:0]      job_id_q;
  logic [6:0]       desc_index_q;
  logic             desc_bank_q;
  logic             src_role_is_b_q;
  logic [6:0]       desc_count_q;
  op_cmd_t          op_q;
  npu_error_event_t err_q;

  npu_desc_dec_t decoded_c;
  logic          descriptor_ok_c;
  logic [7:0]    descriptor_detail_c;
  logic [16:0]   expected_output_count_c;

  logic [31:0] w0_c;
  logic [31:0] w1_c;
  logic [31:0] w2_c;
  logic [31:0] w3_c;

  int unsigned cin_groups_c;
  int unsigned cout_groups_c;
  int unsigned dilation_h_c;
  int unsigned dilation_w_c;
  int unsigned kernel_h_safe_c;
  int unsigned kernel_w_safe_c;
  int unsigned effective_h_c;
  int unsigned effective_w_c;
  int unsigned pad_h_c;
  int unsigned pad_w_c;
  int unsigned calc_h_c;
  int unsigned calc_w_c;
  int unsigned source_positions_c;
  int unsigned destination_positions_c;
  int unsigned source_words_c;
  int unsigned destination_words_c;
  int unsigned aux_words_c;
  int unsigned source_end_c;
  int unsigned destination_end_c;
  int unsigned aux_end_c;
  int unsigned weight_count_c;
  int unsigned weight_end_c;
  int unsigned parameter_count_c;
  int unsigned parameter_end_c;
  int unsigned output_count_wide_c;
  logic        geometry_ok_c;
  logic        spatial_opcode_c;
  logic        weighted_opcode_c;
  logic        weight_alignment_bad_c;
  logic        ssn_opcode_legal_c;
  logic        source_is_f1_c;
  logic        destination_is_f1_c;

  assign fetch_ready_o     = (state_q == ST_IDLE);
  assign desc_req_valid_o  = (state_q == ST_REQ);
  assign desc_req_bank_o   = desc_bank_q;
  assign desc_req_index_o  = desc_index_q;
  assign desc_req_count_o  = desc_count_q;
  assign desc_rsp_ready_o  = (state_q == ST_RSP);
  assign op_valid_o        = (state_q == ST_OP);
  assign op_o              = op_q;
  assign err_valid_o       = (state_q == ST_ERR);
  assign err_o             = err_q;

  always_comb begin
    w0_c = desc_rsp_raw_i.w0;
    w1_c = desc_rsp_raw_i.w1;
    w2_c = desc_rsp_raw_i.w2;
    w3_c = desc_rsp_raw_i.w3;

    decoded_c                 = '0;
    decoded_c.opcode          = npu_opcode_e'(w0_c[4:0]);
    decoded_c.engine          = npu_engine_e'(w0_c[6:5]);
    decoded_c.last            = w0_c[7];
    decoded_c.phase_barrier   = w0_c[8];
    decoded_c.swap_on_done    = w0_c[9];
    decoded_c.has_shortcut    = w0_c[10];
    decoded_c.fuse_bias       = w0_c[11];
    decoded_c.fuse_bn         = w0_c[12];
    decoded_c.fuse_ssn        = w0_c[13];
    decoded_c.fuse_relu       = w0_c[14];
    decoded_c.fuse_silu       = w0_c[15];
    decoded_c.dilation_log2   = w0_c[17:16];
    decoded_c.pad_mode        = npu_pad_e'(w0_c[19:18]);
    decoded_c.stride_h_2      = w0_c[20];
    decoded_c.stride_w_2      = w0_c[21];
    decoded_c.kernel_h        = decode_kernel(w0_c[23:22]);
    decoded_c.kernel_w        = decode_kernel(w0_c[25:24]);
    decoded_c.cin             = w1_c[5:0];
    decoded_c.cout            = w1_c[11:6];
    decoded_c.hin             = w1_c[17:12];
    decoded_c.hout            = w1_c[23:18];
    decoded_c.width           = w1_c[30:24];
    decoded_c.src_base        = w2_c[12:0];
    decoded_c.dst_base        = w2_c[25:13];
    decoded_c.src_sel         = npu_buffer_e'(w2_c[27:26]);
    decoded_c.dst_sel         = npu_buffer_e'(w2_c[29:28]);
    decoded_c.aux_sel         = npu_buffer_e'(w2_c[31:30]);
    decoded_c.weight_base     = w3_c[12:0];
    decoded_c.param_base      = w3_c[23:13];

    cin_groups_c  = (int'(decoded_c.cin)  + 3) >> 2;
    cout_groups_c = (int'(decoded_c.cout) + 3) >> 2;
    dilation_h_c  = 1 << decoded_c.dilation_log2;
    dilation_w_c  = 1 << decoded_c.dilation_log2;
    kernel_h_safe_c = (decoded_c.kernel_h == 0) ? 1 : int'(decoded_c.kernel_h);
    kernel_w_safe_c = (decoded_c.kernel_w == 0) ? 1 : int'(decoded_c.kernel_w);
    effective_h_c = dilation_h_c * (kernel_h_safe_c - 1) + 1;
    effective_w_c = dilation_w_c * (kernel_w_safe_c - 1) + 1;
    pad_h_c       = (decoded_c.pad_mode == PAD_SAME_ZERO) ?
                    (dilation_h_c * (kernel_h_safe_c - 1)) >> 1 : 0;
    pad_w_c       = ((decoded_c.pad_mode == PAD_SAME_ZERO) ||
                     (decoded_c.pad_mode == PAD_VALID_H_SAME_W)) ?
                    (dilation_w_c * (kernel_w_safe_c - 1)) >> 1 : 0;
    calc_h_c      = 0;
    calc_w_c      = 0;

    if ((int'(decoded_c.hin) + (2 * pad_h_c)) >= effective_h_c) begin
      if (decoded_c.stride_h_2) begin
        calc_h_c = ((int'(decoded_c.hin) + (2 * pad_h_c) -
                     effective_h_c) >> 1) + 1;
      end else begin
        calc_h_c = int'(decoded_c.hin) + (2 * pad_h_c) - effective_h_c + 1;
      end
    end
    if ((int'(decoded_c.width) + (2 * pad_w_c)) >= effective_w_c) begin
      if (decoded_c.stride_w_2) begin
        calc_w_c = ((int'(decoded_c.width) + (2 * pad_w_c) -
                     effective_w_c) >> 1) + 1;
      end else begin
        calc_w_c = int'(decoded_c.width) + (2 * pad_w_c) - effective_w_c + 1;
      end
    end

    spatial_opcode_c = (decoded_c.opcode == OP_CONV2D) ||
                       (decoded_c.opcode == OP_PWCONV) ||
                       (decoded_c.opcode == OP_DWCONV);
    weighted_opcode_c = spatial_opcode_c || (decoded_c.opcode == OP_FC);
    // The v1 SSN datapath derives its five frequency records from an explicit
    // output-row coordinate. Only NFU operators with a defined output height
    // may request it; CIM and scalar/reduction operators do not carry that
    // coordinate into shared post-op.
    ssn_opcode_legal_c = (decoded_c.opcode == OP_CONV2D) ||
                         (decoded_c.opcode == OP_PWCONV) ||
                         (decoded_c.opcode == OP_DWCONV) ||
                         (decoded_c.opcode == OP_COPY) ||
                         (decoded_c.opcode == OP_RESADD);

    geometry_ok_c = 1'b1;
    unique case (decoded_c.opcode)
      OP_NOP: begin
        // A NOP may be used as a debug/barrier point, but carries no dataflow
        // or retirement side effects of its own. Ignored geometry fields must
        // still use the canonical encoding so corrupt bits are not hidden.
        geometry_ok_c = (decoded_c.kernel_h == 3'd1) &&
                        (decoded_c.kernel_w == 3'd1) &&
                        (decoded_c.dilation_log2 == 2'd0) &&
                        (decoded_c.pad_mode == PAD_VALID) &&
                        !decoded_c.stride_h_2 && !decoded_c.stride_w_2;
      end
      OP_CONV2D: begin
        geometry_ok_c = !decoded_c.stride_w_2 &&
                        (calc_h_c == int'(decoded_c.hout)) &&
                        (calc_w_c == int'(decoded_c.width));
      end
      OP_PWCONV: begin
        geometry_ok_c = (decoded_c.kernel_h == 3'd1) &&
                        (decoded_c.kernel_w == 3'd1) &&
                        (decoded_c.dilation_log2 == 2'd0) &&
                        !decoded_c.stride_h_2 && !decoded_c.stride_w_2 &&
                        (decoded_c.hin == decoded_c.hout);
      end
      OP_DWCONV: begin
        geometry_ok_c = (decoded_c.cin == decoded_c.cout) &&
                        !decoded_c.stride_w_2 &&
                        (calc_h_c == int'(decoded_c.hout)) &&
                        (calc_w_c == int'(decoded_c.width));
      end
      OP_AVGPOOL_H: begin
        geometry_ok_c = (decoded_c.kernel_h == 3'd1) &&
                        (decoded_c.kernel_w == 3'd1) &&
                        (decoded_c.dilation_log2 == 2'd0) &&
                        (decoded_c.pad_mode == PAD_VALID) &&
                        !decoded_c.stride_h_2 && !decoded_c.stride_w_2 &&
                        (decoded_c.hout == 6'd1) &&
                        (decoded_c.cin == decoded_c.cout) &&
                        ((decoded_c.src_sel == BUF_ACT_SRC) ||
                         (decoded_c.src_sel == BUF_ACT_DST));
      end
      OP_GAP_W: begin
        geometry_ok_c = (decoded_c.kernel_h == 3'd1) &&
                        (decoded_c.kernel_w == 3'd1) &&
                        (decoded_c.dilation_log2 == 2'd0) &&
                        (decoded_c.pad_mode == PAD_VALID) &&
                        !decoded_c.stride_h_2 && !decoded_c.stride_w_2 &&
                        (decoded_c.hin == 6'd1) &&
                        (decoded_c.hout == 6'd1) &&
                        (decoded_c.cin == decoded_c.cout);
      end
      OP_RESADD: begin
        geometry_ok_c = (decoded_c.kernel_h == 3'd1) &&
                        (decoded_c.kernel_w == 3'd1) &&
                        (decoded_c.dilation_log2 == 2'd0) &&
                        (decoded_c.pad_mode == PAD_VALID) &&
                        !decoded_c.stride_h_2 && !decoded_c.stride_w_2 &&
                        (decoded_c.hin == decoded_c.hout) &&
                        (decoded_c.cin == decoded_c.cout) &&
                        ((decoded_c.src_sel == BUF_ACT_SRC) ||
                         (decoded_c.src_sel == BUF_ACT_DST));
      end
      OP_COPY: begin
        geometry_ok_c = (decoded_c.kernel_h == 3'd1) &&
                        (decoded_c.kernel_w == 3'd1) &&
                        (decoded_c.dilation_log2 == 2'd0) &&
                        (decoded_c.pad_mode == PAD_VALID) &&
                        !decoded_c.stride_h_2 && !decoded_c.stride_w_2 &&
                        (decoded_c.hin == decoded_c.hout) &&
                        (decoded_c.cin == decoded_c.cout);
      end
      OP_FC: begin
        geometry_ok_c = (decoded_c.kernel_h == 3'd1) &&
                        (decoded_c.kernel_w == 3'd1) &&
                        (decoded_c.dilation_log2 == 2'd0) &&
                        (decoded_c.pad_mode == PAD_VALID) &&
                        !decoded_c.stride_h_2 && !decoded_c.stride_w_2 &&
                        (decoded_c.hin == 6'd1) &&
                        (decoded_c.hout == 6'd1) &&
                        (decoded_c.width == 7'd1);
      end
      default: geometry_ok_c = 1'b0;
    endcase

    // Footprints are per physical bank because base addresses are bank-local.
    // F1 buffers are always H=1. GAP and FC also produce a single spatial item.
    source_is_f1_c = (decoded_c.src_sel == BUF_F1_P0) ||
                     (decoded_c.src_sel == BUF_F1_P1);
    destination_is_f1_c = (decoded_c.dst_sel == BUF_F1_P0) ||
                          (decoded_c.dst_sel == BUF_F1_P1);
    source_positions_c = source_is_f1_c ?
                         int'(decoded_c.width) :
                         (int'(decoded_c.width) * int'(decoded_c.hin));
    if ((decoded_c.opcode == OP_GAP_W) || (decoded_c.opcode == OP_FC)) begin
      destination_positions_c = 1;
    end else if ((decoded_c.opcode == OP_AVGPOOL_H) ||
                 destination_is_f1_c) begin
      destination_positions_c = int'(decoded_c.width);
    end else begin
      destination_positions_c = int'(decoded_c.width) * int'(decoded_c.hout);
    end
    source_words_c      = source_positions_c * cin_groups_c;
    destination_words_c = destination_positions_c * cout_groups_c;
    aux_words_c         = int'(decoded_c.width) * cout_groups_c;
    source_end_c        = int'(decoded_c.src_base) + source_words_c;
    destination_end_c   = int'(decoded_c.dst_base) + destination_words_c;
    // aux has no independent base in v1.0; it shares src_base.
    aux_end_c           = int'(decoded_c.src_base) + aux_words_c;

    weight_count_c = 0;
    unique case (decoded_c.opcode)
      OP_CONV2D: weight_count_c = int'(decoded_c.cin) *
                                  int'(decoded_c.cout) *
                                  int'(decoded_c.kernel_h) *
                                  int'(decoded_c.kernel_w);
      OP_PWCONV,
      OP_FC:     weight_count_c = int'(decoded_c.cin) *
                                  int'(decoded_c.cout);
      OP_DWCONV: weight_count_c = int'(decoded_c.cin) *
                                  int'(decoded_c.kernel_h) *
                                  int'(decoded_c.kernel_w);
      default:   weight_count_c = 0;
    endcase
    weight_end_c = int'(decoded_c.weight_base) + weight_count_c;
    weight_alignment_bad_c = 1'b0;
    unique case (decoded_c.opcode)
      OP_CONV2D,
      OP_PWCONV,
      OP_FC:     weight_alignment_bad_c = |decoded_c.weight_base[3:0];
      OP_DWCONV: weight_alignment_bad_c = |decoded_c.weight_base[1:0];
      default:   weight_alignment_bad_c = 1'b0;
    endcase

    // SSN has five per-frequency affine records per output channel. Pooling
    // broadcasts one reciprocal/scale record; the remaining data-producing
    // ops reserve one record per output channel, even for a bypassed post-op.
    parameter_count_c = (decoded_c.opcode == OP_NOP) ? 0 :
                        (decoded_c.fuse_ssn ?
                         (5 * int'(decoded_c.cout)) :
                         (((decoded_c.opcode == OP_AVGPOOL_H) ||
                           (decoded_c.opcode == OP_GAP_W)) ?
                          1 : int'(decoded_c.cout)));
    parameter_end_c = int'(decoded_c.param_base) + parameter_count_c;

    output_count_wide_c = 0;
    unique case (decoded_c.opcode)
      OP_CONV2D,
      OP_PWCONV,
      OP_DWCONV,
      OP_RESADD,
      OP_COPY:      output_count_wide_c = int'(decoded_c.width) *
                                          int'(decoded_c.hout) *
                                          int'(decoded_c.cout);
      OP_AVGPOOL_H: output_count_wide_c = int'(decoded_c.width) *
                                          int'(decoded_c.cout);
      OP_GAP_W,
      OP_FC:        output_count_wide_c = int'(decoded_c.cout);
      default:      output_count_wide_c = 0;
    endcase
    expected_output_count_c = output_count_wide_c[16:0];

    descriptor_ok_c     = 1'b0;
    descriptor_detail_c = DETAIL_ENUM_ENGINE;

    if ((w0_c[31:26] != '0) || w1_c[31] || (w3_c[31:24] != '0)) begin
      descriptor_detail_c = DETAIL_RESERVED;
    end else if (!opcode_is_known(w0_c[4:0]) ||
                 (w0_c[6:5] == ENG_ILLEGAL) ||
                 !opcode_engine_legal(w0_c[4:0], w0_c[6:5]) ||
                 (w0_c[19:18] > PAD_VALID_H_SAME_W) ||
                 // ABI v1.2's asymmetric pad is implemented only by the NFU
                 // spatial CONV/DW frontend.  Keep CIM and non-spatial users
                 // from silently interpreting code 2 as VALID.
                 ((w0_c[19:18] == PAD_VALID_H_SAME_W) &&
                  ((w0_c[6:5] != ENG_NFU) ||
                   ((w0_c[4:0] != OP_CONV2D) &&
                    (w0_c[4:0] != OP_DWCONV)))) ||
                 (w0_c[23:22] == 2'd3) || (w0_c[25:24] == 2'd3)) begin
      descriptor_detail_c = DETAIL_ENUM_ENGINE;
    end else if ((decoded_c.fuse_relu && decoded_c.fuse_silu) ||
                 (decoded_c.fuse_bn && decoded_c.fuse_ssn) ||
                 (decoded_c.fuse_ssn &&
                  ((decoded_c.engine != ENG_NFU) || !ssn_opcode_legal_c)) ||
                 (decoded_c.swap_on_done && !decoded_c.phase_barrier) ||
                 (decoded_c.has_shortcut && (decoded_c.opcode != OP_RESADD)) ||
                 ((decoded_c.opcode != OP_RESADD) &&
                  (decoded_c.aux_sel != BUF_ACT_SRC)) ||
                 ((decoded_c.opcode == OP_NOP) &&
                  (decoded_c.last || decoded_c.swap_on_done ||
                   decoded_c.has_shortcut || decoded_c.fuse_bias ||
                   decoded_c.fuse_bn || decoded_c.fuse_ssn ||
                   decoded_c.fuse_relu || decoded_c.fuse_silu))) begin
      descriptor_detail_c = DETAIL_FLAGS;
    end else if ((decoded_c.cin == 0) || (decoded_c.cin > 32) ||
                 (decoded_c.cout == 0) || (decoded_c.cout > 32) ||
                 (decoded_c.hin == 0) || (decoded_c.hin > 40) ||
                 (decoded_c.hout == 0) || (decoded_c.hout > 40) ||
                 (decoded_c.width == 0) || (decoded_c.width > 101) ||
                 (source_is_f1_c && (decoded_c.hin != 1)) ||
                 (destination_is_f1_c && (decoded_c.hout != 1))) begin
      descriptor_detail_c = DETAIL_SHAPE;
    end else if (!geometry_ok_c) begin
      descriptor_detail_c = DETAIL_GEOMETRY;
    end else if ((decoded_c.last != (desc_index_q == (desc_count_q - 1'b1)))) begin
      descriptor_detail_c = DETAIL_LAST;
    end else if ((decoded_c.opcode != OP_NOP) &&
                 ((source_end_c > int'(buffer_depth(decoded_c.src_sel))) ||
                  (destination_end_c > int'(buffer_depth(decoded_c.dst_sel))) ||
                  ((decoded_c.opcode == OP_RESADD) &&
                   (aux_end_c > int'(buffer_depth(decoded_c.aux_sel)))))) begin
      descriptor_detail_c = DETAIL_SPAD_RANGE;
    end else if (weighted_opcode_c &&
                 (weight_alignment_bad_c ||
                  (weight_end_c > WEIGHT_BYTES))) begin
      descriptor_detail_c = DETAIL_WEIGHT;
    end else if (parameter_end_c > PARAM_RECORDS) begin
      descriptor_detail_c = DETAIL_PARAMETER;
    end else if (output_count_wide_c > 17'h1ffff) begin
      descriptor_detail_c = DETAIL_OUT_COUNT;
    end else begin
      descriptor_ok_c     = 1'b1;
      descriptor_detail_c = 8'h00;
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q         <= ST_IDLE;
      job_id_q        <= '0;
      desc_index_q    <= '0;
      desc_bank_q     <= 1'b0;
      src_role_is_b_q <= 1'b0;
      desc_count_q    <= '0;
      op_q            <= '0;
      err_q           <= '0;
    end else begin
      unique case (state_q)
        ST_IDLE: begin
          if (fetch_valid_i && fetch_ready_o) begin
            job_id_q        <= fetch_job_id_i;
            desc_index_q    <= fetch_desc_index_i;
            desc_bank_q     <= fetch_desc_bank_i;
            src_role_is_b_q <= fetch_src_role_is_b_i;
            desc_count_q    <= fetch_desc_count_i;
            if ((fetch_desc_count_i == 0) ||
                (fetch_desc_count_i > DESC_DEPTH) ||
                (fetch_desc_index_i >= fetch_desc_count_i)) begin
              err_q.code             <= NPU_ERR_BAD_DESCRIPTOR;
              err_q.desc_index       <= fetch_desc_index_i;
              err_q.controller_state <= CTRL_DECODE;
              err_q.detail           <= DETAIL_FETCH_RANGE;
              err_q.address          <= 64'd0;
              state_q                <= ST_ERR;
            end else begin
              state_q <= ST_REQ;
            end
          end
        end

        ST_REQ: begin
          if (desc_req_valid_o && desc_req_ready_i) begin
            state_q <= ST_RSP;
          end
        end

        ST_RSP: begin
          if (desc_rsp_valid_i && desc_rsp_ready_o) begin
            if (desc_rsp_bounds_error_i) begin
              err_q.code             <= NPU_ERR_BAD_DESCRIPTOR;
              err_q.desc_index       <= desc_index_q;
              err_q.controller_state <= CTRL_DECODE;
              err_q.detail           <= DETAIL_FETCH_RANGE;
              err_q.address          <= 64'd0;
              state_q                <= ST_ERR;
            end else if (descriptor_ok_c) begin
              op_q.job_id                <= job_id_q;
              op_q.op_tag                <= desc_index_q;
              op_q.desc_index            <= desc_index_q;
              op_q.src_role_is_b         <= src_role_is_b_q;
              op_q.raw                   <= desc_rsp_raw_i;
              op_q.desc                  <= decoded_c;
              op_q.expected_output_count <= expected_output_count_c;
              state_q                    <= ST_OP;
            end else begin
              err_q.code             <= NPU_ERR_BAD_DESCRIPTOR;
              err_q.desc_index       <= desc_index_q;
              err_q.controller_state <= CTRL_DECODE;
              err_q.detail           <= descriptor_detail_c;
              err_q.address          <= 64'd0;
              state_q                <= ST_ERR;
            end
          end
        end

        ST_OP: begin
          if (op_valid_o && op_ready_i) begin
            state_q <= ST_IDLE;
          end
        end

        ST_ERR: begin
          if (err_valid_o && err_ready_i) begin
            state_q <= ST_IDLE;
          end
        end

        default: begin
          state_q <= ST_IDLE;
        end
      endcase
    end
  end

endmodule
