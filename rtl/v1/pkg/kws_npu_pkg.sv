`timescale 1ns/1ps

package kws_npu_pkg;

  localparam logic [31:0] NPU_VERSION = 32'h0102_0000;

  localparam int unsigned DESC_DEPTH          = 96;
  localparam int unsigned DESC_INDEX_W        = 7;
  localparam int unsigned ACT_BANKS           = 4;
  localparam int unsigned ACT_BANK_DEPTH      = 8192;
  localparam int unsigned F1_BANK_DEPTH       = 512;
  localparam int unsigned WEIGHT_BANK_DEPTH   = 512;
  localparam int unsigned PARAM_BANK_DEPTH    = 512;
  localparam int unsigned PARAM_RECORDS       = 2048;
  localparam int unsigned PARAM_INDEX_W       = 11;
  localparam int unsigned PARAM_ROW_W         = 9;
  localparam int unsigned NFU_CLUSTERS         = 4;
  localparam int unsigned NFU_LANES            = 4;
  // Macro-CIM microarchitecture release point.  These constants do not
  // change the descriptor ABI: they define the replaceable Macro boundary
  // and the logical tile sizes used by the CIM engine/frontends.
  localparam int unsigned CIM_N                 = 64;
  localparam int unsigned CIM_M                 = 8;
  localparam int unsigned CIM_R                 = 18;
  localparam int unsigned CIM_ACC_W             = 24;
  localparam int unsigned CIM_ICP_N             = CIM_N / 2;
  localparam int unsigned CIM_XIN_W              = CIM_N * 8;
  localparam int unsigned CIM_ACC_OUT_W          = CIM_M * CIM_ACC_W;
  localparam int unsigned CIM_PROG_W             = CIM_M * 2 * 8;
  localparam int unsigned CIM_PROG_BE_W          = CIM_PROG_W / 8;
  localparam int unsigned CIM_GLOBAL_ENTRIES     = CIM_ICP_N * CIM_R;
  localparam int unsigned CIM_GLOBAL_ADDR_W      = 10;
  localparam int unsigned CIM_POSITION_TILE      = 16;
  localparam int unsigned INPUT_ELEMENTS       = 4040;
  localparam int unsigned OUTPUT_ELEMENTS      = 12;
  localparam int unsigned INPUT_BYTES          = INPUT_ELEMENTS * 4;
  localparam int unsigned OUTPUT_BYTES         = OUTPUT_ELEMENTS * 4;
  localparam int unsigned WATCHDOG_RESET_VALUE = 2_500_000;
  localparam int unsigned DRAIN_RESET_VALUE    = 65_535;

  typedef logic signed [23:0] act24_t;
  typedef logic signed [31:0] product32_t;
  typedef logic signed [39:0] acc40_t;
  typedef logic signed [55:0] wide56_t;

  typedef enum logic [1:0] {
    ENG_CTRL    = 2'd0,
    ENG_NFU     = 2'd1,
    ENG_CIM     = 2'd2,
    ENG_ILLEGAL = 2'd3
  } npu_engine_e;

  typedef enum logic [4:0] {
    OP_NOP       = 5'h00,
    OP_CONV2D    = 5'h01,
    OP_PWCONV    = 5'h02,
    OP_DWCONV    = 5'h03,
    OP_AVGPOOL_H = 5'h04,
    OP_GAP_W     = 5'h05,
    OP_RESADD    = 5'h06,
    OP_FC        = 5'h07,
    OP_COPY      = 5'h08
  } npu_opcode_e;

  typedef enum logic [1:0] {
    BUF_ACT_SRC = 2'd0,
    BUF_ACT_DST = 2'd1,
    BUF_F1_P0   = 2'd2,
    BUF_F1_P1   = 2'd3
  } npu_buffer_e;

  typedef enum logic [1:0] {
    PAD_VALID          = 2'd0,
    PAD_SAME_ZERO      = 2'd1,
    // Classifier DW5x5 keeps H valid (5 -> 1) while zero-padding W
    // symmetrically (101 -> 101).  ABI v1.2 assigns code 2 to this profile.
    PAD_VALID_H_SAME_W = 2'd2,
    PAD_ILLEGAL3       = 2'd3
  } npu_pad_e;

  typedef enum logic [1:0] {
    ROUND_ARSHIFT    = 2'd0,
    ROUND_TIES_AWAY  = 2'd1,
    ROUND_ILLEGAL2   = 2'd2,
    ROUND_ILLEGAL3   = 2'd3
  } npu_round_e;

  typedef enum logic [7:0] {
    NPU_ERR_NONE           = 8'h00,
    NPU_ERR_BAD_JOB_CFG    = 8'h01,
    NPU_ERR_BAD_DESCRIPTOR = 8'h02,
    NPU_ERR_AXI_READ       = 8'h03,
    NPU_ERR_AXI_WRITE      = 8'h04,
    NPU_ERR_AXI_PROTOCOL   = 8'h05,
    NPU_ERR_SPAD_BOUNDS    = 8'h06,
    NPU_ERR_DISPATCH       = 8'h07,
    NPU_ERR_NFU            = 8'h08,
    NPU_ERR_CIM            = 8'h09,
    NPU_ERR_MACRO          = 8'h0a,
    NPU_ERR_POSTOP         = 8'h0b,
    NPU_ERR_WATCHDOG       = 8'h0c,
    NPU_ERR_DRAIN_TIMEOUT  = 8'h0d,
    NPU_ERR_ABORTED        = 8'h0e,
    NPU_ERR_INTERNAL       = 8'h0f
  } npu_error_e;

  typedef enum logic [7:0] {
    CTRL_IDLE       = 8'h00,
    CTRL_INPUT_DMA  = 8'h01,
    CTRL_FETCH      = 8'h02,
    CTRL_DECODE     = 8'h03,
    CTRL_DISPATCH   = 8'h04,
    CTRL_RUN        = 8'h05,
    CTRL_BARRIER    = 8'h06,
    CTRL_OUTPUT_DMA = 8'h07,
    CTRL_COMPLETE   = 8'h08,
    CTRL_DRAIN      = 8'h09,
    CTRL_ERROR      = 8'h0a,
    CTRL_FATAL      = 8'h0b
  } npu_ctrl_state_e;

  // Raw descriptor ABI.  W0 is always raw[31:0].
  typedef struct packed {
    logic [31:0] w3;
    logic [31:0] w2;
    logic [31:0] w1;
    logic [31:0] w0;
  } npu_desc_raw_t;

  typedef struct packed {
    npu_opcode_e  opcode;
    npu_engine_e  engine;
    logic         last;
    logic         phase_barrier;
    logic         swap_on_done;
    logic         has_shortcut;
    logic         fuse_bias;
    logic         fuse_bn;
    logic         fuse_ssn;
    logic         fuse_relu;
    logic         fuse_silu;
    logic [1:0]   dilation_log2;
    npu_pad_e     pad_mode;
    logic         stride_h_2;
    logic         stride_w_2;
    logic [2:0]   kernel_h;
    logic [2:0]   kernel_w;
    logic [5:0]   cin;
    logic [5:0]   cout;
    logic [5:0]   hin;
    logic [5:0]   hout;
    logic [6:0]   width;
    logic [12:0]  src_base;
    logic [12:0]  dst_base;
    npu_buffer_e  src_sel;
    npu_buffer_e  dst_sel;
    npu_buffer_e  aux_sel;
    logic [12:0]  weight_base;
    logic [PARAM_INDEX_W-1:0] param_base;
  } npu_desc_dec_t;

  typedef struct packed {
    logic signed [15:0] post_mult;
    logic [5:0]         post_shift;
    npu_round_e         post_round;
    act24_t             post_add;
    logic signed [15:0] cim_pre_mult;
    logic [5:0]         cim_pre_shift;
    npu_round_e         cim_pre_round;
  } npu_param_dec_t;

  typedef struct packed {
    logic [15:0] job_id;
    logic [63:0] input_addr;
    logic [63:0] output_addr;
    logic [31:0] watchdog_limit;
    logic [31:0] drain_limit;
    logic        desc_bank;
    logic [6:0]  desc_count;
    logic [31:0] program_generation;
    logic [31:0] program_id;
  } job_cfg_t;

  typedef enum logic {
    DMA_JOB_INPUT  = 1'b0,
    DMA_JOB_OUTPUT = 1'b1
  } npu_dma_kind_e;

  typedef struct packed {
    logic [15:0]  job_id;
    npu_dma_kind_e kind;
    logic [63:0]  address;
    logic [31:0]  byte_count;
  } npu_dma_cmd_t;

  typedef struct packed {
    logic [15:0]   job_id;
    npu_dma_kind_e kind;
    npu_error_e    status;
    logic [7:0]    detail;
    logic [63:0]   error_address;
  } npu_dma_rsp_t;

  typedef struct packed {
    logic [15:0]       job_id;
    logic [6:0]        op_tag;
    logic [6:0]        desc_index;
    logic              src_role_is_b;
    npu_desc_raw_t     raw;
    npu_desc_dec_t     desc;
    logic [16:0]       expected_output_count;
  } op_cmd_t;

  typedef struct packed {
    logic [15:0]       job_id;
    logic [6:0]        op_tag;
    logic [6:0]        desc_index;
    logic [3:0]        lane_valid;
    logic [3:0][39:0] lane_data;
    logic [3:0][12:0] dst_addr;
    logic [3:0][PARAM_INDEX_W-1:0] param_index;
    logic              last_elem;
  } eng_result_t;

  typedef struct packed {
    logic [15:0]       job_id;
    logic [6:0]        op_tag;
    logic [6:0]        desc_index;
    logic [3:0]        lane_valid;
    logic [3:0][23:0] lane_data;
    logic [3:0][12:0] dst_addr;
    logic              last_elem;
  } post_result_t;

  typedef struct packed {
    logic [15:0] job_id;
    logic [6:0]  op_tag;
    logic [6:0]  desc_index;
    npu_error_e  status;
    logic [31:0] produced_count;
  } engine_rsp_t;

  typedef struct packed {
    logic [15:0] job_id;
    logic [6:0]  op_tag;
    logic [6:0]  desc_index;
    npu_error_e  status;
    logic [31:0] committed_count;
  } commit_rsp_t;

  typedef struct packed {
    npu_error_e      code;
    logic [6:0]      desc_index;
    npu_ctrl_state_e controller_state;
    logic [7:0]      detail;
    logic [63:0]     address;
  } npu_error_event_t;

  function automatic logic [2:0] decode_kernel(input logic [1:0] code);
    case (code)
      2'd0: return 3'd1;
      2'd1: return 3'd3;
      2'd2: return 3'd5;
      default: return 3'd0;
    endcase
  endfunction

  function automatic logic opcode_is_known(input logic [4:0] opcode);
    return opcode <= OP_COPY;
  endfunction

  function automatic logic opcode_engine_legal(
    input logic [4:0] opcode,
    input logic [1:0] engine
  );
    case (opcode)
      OP_NOP:       return engine == ENG_CTRL;
      OP_CONV2D,
      OP_PWCONV,
      OP_FC:        return (engine == ENG_NFU) || (engine == ENG_CIM);
      OP_DWCONV,
      OP_AVGPOOL_H,
      OP_GAP_W,
      OP_RESADD,
      OP_COPY:      return engine == ENG_NFU;
      default:      return 1'b0;
    endcase
  endfunction

  function automatic logic [13:0] buffer_depth(input logic [1:0] selector);
    case (selector)
      BUF_ACT_SRC,
      BUF_ACT_DST: return ACT_BANK_DEPTH;
      BUF_F1_P0,
      BUF_F1_P1:   return F1_BANK_DEPTH;
      default:     return 14'd0;
    endcase
  endfunction

  function automatic logic [2:0] popcount4(input logic [3:0] value);
    return {2'b0, value[0]} + {2'b0, value[1]} +
           {2'b0, value[2]} + {2'b0, value[3]};
  endfunction

  function automatic act24_t sat24(input wide56_t value);
    if (value > 56'sd8_388_607) begin
      return 24'sh7f_ffff;
    end
    if (value < -56'sd8_388_608) begin
      return 24'sh80_0000;
    end
    return value[23:0];
  endfunction

  function automatic acc40_t sat40(input wide56_t value);
    if (value > 56'sd549_755_813_887) begin
      return 40'sh7f_ffff_ffff;
    end
    if (value < -56'sd549_755_813_888) begin
      return 40'sh80_0000_0000;
    end
    return value[39:0];
  endfunction

  function automatic wide56_t shift_round56(
    input wide56_t value,
    input logic [5:0] shift,
    input npu_round_e round_mode
  );
    logic signed [56:0] value_ext;
    logic [56:0] magnitude;
    logic [56:0] bias;
    logic [56:0] rounded_mag;
    begin
      if (shift == 0) begin
        return value;
      end
      if (round_mode == ROUND_ARSHIFT) begin
        return value >>> shift;
      end
      if (round_mode != ROUND_TIES_AWAY) begin
        return '0;
      end

      value_ext = {value[55], value};
      magnitude = value_ext[56] ? $unsigned(-value_ext) : $unsigned(value_ext);
      bias = 57'd1 << (shift - 1'b1);
      rounded_mag = (magnitude + bias) >> shift;
      if (value_ext[56]) begin
        return -$signed(rounded_mag[55:0]);
      end
      return $signed(rounded_mag[55:0]);
    end
  endfunction

  function automatic logic [31:0] sat_inc32(input logic [31:0] value);
    return (&value) ? value : value + 1'b1;
  endfunction

endpackage
