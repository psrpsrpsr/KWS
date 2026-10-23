`timescale 1ns/1ps

// Common ABI2/A8 runtime payloads and address/policy helpers.
//
// This package is intentionally state-free.  It is shared by the future
// descriptor sequencer, NFU, Macro-CIM, shared post-op and SPAD commit path so
// that every stage carries one frozen command identity and one set of widths.
// Image-format encodings remain owned by the generated ABI package.
package abi2_runtime_pkg;

  import kws_npu_abi2_pkg::*;

  // Widths tied to generated ABI limits.  The two control-plane fields below
  // (job ID and diagnostic detail) are local runtime interface contracts; all
  // tensor, descriptor, parameter and arithmetic widths are ABI-derived.
  localparam int unsigned ABI2_JOB_ID_WIDTH = 16;
  localparam int unsigned ABI2_ERROR_DETAIL_WIDTH = 8;
  localparam int unsigned ABI2_DESC_INDEX_WIDTH =
      (DESCRIPTOR_COUNT_MAX <= 1) ? 1 : $clog2(DESCRIPTOR_COUNT_MAX);
  localparam int unsigned ABI2_PARAM_INDEX_WIDTH =
      (PARAMETER_RECORD_COUNT <= 1) ? 1 : $clog2(PARAMETER_RECORD_COUNT);
  localparam int unsigned ABI2_SPAD_ADDR_WIDTH =
      (ACTIVATION_ENTRIES_PER_BANK <= 1) ?
      1 : $clog2(ACTIVATION_ENTRIES_PER_BANK);
  localparam int unsigned ABI2_SPAD_END_WIDTH = ABI2_SPAD_ADDR_WIDTH + 1;
  localparam int unsigned ABI2_WEIGHT_ADDR_WIDTH =
      (WEIGHT_BYTES <= 1) ? 1 : $clog2(WEIGHT_BYTES);
  localparam int unsigned ABI2_WEIGHT_END_WIDTH = ABI2_WEIGHT_ADDR_WIDTH + 1;
  localparam int unsigned ABI2_CHANNEL_MAX =
      (DESC_CIN_MAX > DESC_COUT_MAX) ? DESC_CIN_MAX : DESC_COUT_MAX;
  localparam int unsigned ABI2_HEIGHT_MAX =
      (DESC_HIN_MAX > DESC_HOUT_MAX) ? DESC_HIN_MAX : DESC_HOUT_MAX;
  localparam int unsigned ABI2_CHANNEL_WIDTH =
      (ABI2_CHANNEL_MAX <= 1) ? 1 : $clog2(ABI2_CHANNEL_MAX + 1);
  localparam int unsigned ABI2_HEIGHT_WIDTH =
      (ABI2_HEIGHT_MAX <= 1) ? 1 : $clog2(ABI2_HEIGHT_MAX + 1);
  localparam int unsigned ABI2_WIDTH_WIDTH =
      (DESC_WIDTH_MAX <= 1) ? 1 : $clog2(DESC_WIDTH_MAX + 1);
  localparam int unsigned ABI2_MAX_CHANNEL_GROUPS =
      (ABI2_CHANNEL_MAX + SPAD_BANK_COUNT - 1) / SPAD_BANK_COUNT;
  localparam int unsigned ABI2_CHANNEL_GROUP_WIDTH =
      (ABI2_MAX_CHANNEL_GROUPS <= 1) ?
      1 : $clog2(ABI2_MAX_CHANNEL_GROUPS + 1);
  localparam int unsigned ABI2_OUTPUT_COUNT_WIDTH =
      $clog2((DESC_WIDTH_MAX * DESC_HOUT_MAX * DESC_COUT_MAX) + 1);
  localparam int unsigned ABI2_SSN_GROUP_WIDTH =
      (SSN_GROUP_COUNT <= 1) ? 1 : $clog2(SSN_GROUP_COUNT);
  localparam int unsigned ABI2_KERNEL_MAX =
      (2 * int'(ABI2_KERNEL_CODE_K5)) + 1;
  localparam int unsigned ABI2_KERNEL_SIZE_WIDTH = $clog2(ABI2_KERNEL_MAX + 1);
  localparam int unsigned ABI2_DILATION_LOG2_WIDTH =
      $clog2((DESC_DILATION_LOG2_MASK >> DESC_DILATION_LOG2_SHIFT) + 1);
  // The helper returns an untruncated entry so callers can reject a footprint
  // that exceeds the actual ACT/F1 capacity before issuing a memory request.
  localparam int unsigned ABI2_WHC_C4_ENTRY_WIDTH =
      $clog2(ACTIVATION_ENTRIES_PER_BANK +
             (DESC_WIDTH_MAX * DESC_HIN_MAX * ABI2_MAX_CHANNEL_GROUPS) + 1);

  typedef logic [ABI2_JOB_ID_WIDTH-1:0]       abi2_job_id_t;
  typedef logic [ABI2_DESC_INDEX_WIDTH-1:0]   abi2_desc_index_t;
  typedef logic [ABI2_PARAM_INDEX_WIDTH-1:0]  abi2_param_index_t;
  typedef logic [ABI2_SPAD_ADDR_WIDTH-1:0]    abi2_spad_addr_t;
  typedef logic [ABI2_OUTPUT_COUNT_WIDTH-1:0] abi2_output_count_t;
  typedef logic [ABI2_HEIGHT_WIDTH-1:0]       abi2_height_t;
  typedef logic [ABI2_WIDTH_WIDTH-1:0]        abi2_width_t;
  typedef logic [ABI2_CHANNEL_WIDTH-1:0]      abi2_channel_t;

  typedef enum logic [7:0] {
    ABI2_RUNTIME_ERROR_NONE           = 8'h00,
    ABI2_RUNTIME_ERROR_BAD_JOB        = 8'h01,
    ABI2_RUNTIME_ERROR_BAD_DESCRIPTOR = 8'h02,
    ABI2_RUNTIME_ERROR_BAD_PARAMETER  = 8'h03,
    ABI2_RUNTIME_ERROR_SPAD_BOUNDS    = 8'h04,
    ABI2_RUNTIME_ERROR_WEIGHT_BOUNDS  = 8'h05,
    ABI2_RUNTIME_ERROR_DISPATCH       = 8'h06,
    ABI2_RUNTIME_ERROR_NFU            = 8'h07,
    ABI2_RUNTIME_ERROR_CIM            = 8'h08,
    ABI2_RUNTIME_ERROR_POSTOP         = 8'h09,
    ABI2_RUNTIME_ERROR_PROTOCOL       = 8'h0a,
    ABI2_RUNTIME_ERROR_ABORTED        = 8'h0b,
    ABI2_RUNTIME_ERROR_INTERNAL       = 8'h0c
  } abi2_runtime_error_class_e;

  // Exact payload emitted by abi2_desc_decode after validation.  End values
  // are exclusive; expected_output_count is the descriptor retirement count.
  typedef struct packed {
    abi2_opcode_e       opcode;
    abi2_engine_e       engine;
    logic               last;
    logic               phase_barrier;
    logic               swap_on_done;
    logic               has_shortcut;
    logic               fuse_bias;
    logic               fuse_bn;
    logic               fuse_ssn;
    logic               fuse_relu;
    logic               fuse_silu;
    logic [ABI2_DILATION_LOG2_WIDTH-1:0] dilation_log2;
    abi2_pad_e          pad_mode;
    logic               stride_h_2;
    logic               stride_w_2;
    abi2_kernel_code_e  kernel_h_code;
    abi2_kernel_code_e  kernel_w_code;
    logic [ABI2_KERNEL_SIZE_WIDTH-1:0] kernel_h;
    logic [ABI2_KERNEL_SIZE_WIDTH-1:0] kernel_w;
    abi2_channel_t      cin;
    abi2_channel_t      cout;
    abi2_height_t       hin;
    abi2_height_t       hout;
    abi2_width_t        width;
    abi2_spad_addr_t    src_base;
    abi2_spad_addr_t    dst_base;
    abi2_buffer_e       src_sel;
    abi2_buffer_e       dst_sel;
    abi2_buffer_e       aux_sel;
    logic [ABI2_WEIGHT_ADDR_WIDTH-1:0] weight_base;
    abi2_param_index_t  param_base;
    logic [ABI2_SPAD_END_WIDTH-1:0]    src_end;
    logic [ABI2_SPAD_END_WIDTH-1:0]    dst_end;
    logic [ABI2_SPAD_END_WIDTH-1:0]    aux_end;
    logic [ABI2_WEIGHT_END_WIDTH-1:0]  weight_end;
    abi2_output_count_t expected_output_count;
  } abi2_decoded_descriptor_t;

  // Identity and ACT A/B role are sampled once when the sequencer accepts the
  // descriptor.  Downstream engines must never consult a live role signal.
  typedef struct packed {
    abi2_job_id_t             job_id;
    abi2_desc_index_t         op_tag;
    abi2_desc_index_t         descriptor_index;
    logic                     src_role_is_b;
    abi2_decoded_descriptor_t descriptor;
  } abi2_op_command_t;

  // Common engine-to-post-op packet.  Four lanes correspond to the generated
  // SPAD bank count; one packet shares an output-height coordinate while each
  // lane carries its own output channel, destination and parameter record.
  typedef struct packed {
    abi2_job_id_t            job_id;
    abi2_desc_index_t        op_tag;
    abi2_desc_index_t        descriptor_index;
    logic [SPAD_BANK_COUNT-1:0] lane_valid;
    acc32_t [SPAD_BANK_COUNT-1:0] lane_data;
    abi2_spad_addr_t [SPAD_BANK_COUNT-1:0] dst_addr;
    abi2_param_index_t [SPAD_BANK_COUNT-1:0] param_index;
    abi2_height_t            h;
    abi2_channel_t [SPAD_BANK_COUNT-1:0] oc;
    logic                    last_elem;
  } abi2_acc32_packet_t;

  // Shared-post-op-to-SPAD packet.  Arithmetic metadata has retired; only the
  // frozen identity, byte values, destinations and final marker continue.
  typedef struct packed {
    abi2_job_id_t            job_id;
    abi2_desc_index_t        op_tag;
    abi2_desc_index_t        descriptor_index;
    logic [SPAD_BANK_COUNT-1:0] lane_valid;
    act8_t [SPAD_BANK_COUNT-1:0] lane_data;
    abi2_spad_addr_t [SPAD_BANK_COUNT-1:0] dst_addr;
    logic                    last_elem;
  } abi2_a8_commit_packet_t;

  typedef struct packed {
    abi2_job_id_t               job_id;
    abi2_desc_index_t           op_tag;
    abi2_desc_index_t           descriptor_index;
    abi2_runtime_error_class_e  error_class;
    logic [ABI2_ERROR_DETAIL_WIDTH-1:0] error_detail;
    abi2_output_count_t         produced_count;
  } abi2_engine_completion_t;

  typedef struct packed {
    abi2_runtime_error_class_e  error_class;
    logic [ABI2_ERROR_DETAIL_WIDTH-1:0] detail;
    abi2_desc_index_t           descriptor_index;
  } abi2_runtime_error_t;

  function automatic logic abi2_dense_opcode(input abi2_opcode_e opcode);
    unique case (opcode)
      ABI2_OPCODE_CONV2D,
      ABI2_OPCODE_PWCONV,
      ABI2_OPCODE_FC: abi2_dense_opcode = 1'b1;
      default:        abi2_dense_opcode = 1'b0;
    endcase
  endfunction

  // Mandatory architecture routing: all dense operators go to Macro-CIM.
  // NOP is handled by control; all other defined operators go to the NFU.
  function automatic abi2_engine_e abi2_engine_policy(
    input abi2_opcode_e opcode
  );
    unique case (opcode)
      ABI2_OPCODE_NOP:
        abi2_engine_policy = ABI2_ENGINE_CTRL;
      ABI2_OPCODE_CONV2D,
      ABI2_OPCODE_PWCONV,
      ABI2_OPCODE_FC:
        abi2_engine_policy = ABI2_ENGINE_CIM;
      ABI2_OPCODE_DWCONV,
      ABI2_OPCODE_AVGPOOL_H,
      ABI2_OPCODE_GAP_W,
      ABI2_OPCODE_RESADD,
      ABI2_OPCODE_COPY:
        abi2_engine_policy = ABI2_ENGINE_NFU;
      default:
        abi2_engine_policy = ABI2_ENGINE_ILLEGAL;
    endcase
  endfunction

  function automatic logic abi2_f1_selector(input abi2_buffer_e selector);
    abi2_f1_selector = (selector == ABI2_BUFFER_F1_P0) ||
                       (selector == ABI2_BUFFER_F1_P1);
  endfunction

  function automatic logic [ABI2_CHANNEL_GROUP_WIDTH-1:0]
      abi2_channel_groups(input abi2_channel_t channels);
    int unsigned result;
    begin
      result = (int'(channels) + SPAD_BANK_COUNT - 1) / SPAD_BANK_COUNT;
      abi2_channel_groups = result[ABI2_CHANNEL_GROUP_WIDTH-1:0];
    end
  endfunction

  // Normative ABI layout:
  // entry = base + (w*H+h)*ceil(C/4) + floor(c/4).
  function automatic logic [ABI2_WHC_C4_ENTRY_WIDTH-1:0]
      abi2_whc_c4_entry(
        input abi2_spad_addr_t base,
        input abi2_width_t     w,
        input abi2_height_t    h,
        input abi2_height_t    height,
        input abi2_channel_t   channels,
        input abi2_channel_t   channel
      );
    int unsigned result;
    int unsigned groups;
    begin
      groups = (int'(channels) + SPAD_BANK_COUNT - 1) / SPAD_BANK_COUNT;
      result = int'(base) +
               ((int'(w) * int'(height)) + int'(h)) * groups +
               (int'(channel) / SPAD_BANK_COUNT);
      abi2_whc_c4_entry = result[ABI2_WHC_C4_ENTRY_WIDTH-1:0];
    end
  endfunction

  // The validator guarantees hout>0 and h<hout before issue.  Returning zero
  // for invalid coordinates makes this pure helper total without hiding an
  // error class; the caller reports BAD_DESCRIPTOR/BAD_PARAMETER separately.
  function automatic logic [ABI2_SSN_GROUP_WIDTH-1:0]
      abi2_ssn_group(input abi2_height_t h, input abi2_height_t hout);
    int unsigned scaled_h;
    int unsigned result;
    begin
      result = 0;
      if ((hout != 0) && (h < hout)) begin
        // floor(h*G/hout), expressed as G-1 constant-threshold compares so
        // ASIC synthesis never needs a variable integer divider.
        scaled_h = int'(h) * SSN_GROUP_COUNT;
        for (int unsigned group = 1; group < SSN_GROUP_COUNT;
             group = group + 1) begin
          if (scaled_h >= (group * int'(hout)))
            result = group;
        end
      end
      abi2_ssn_group = result[ABI2_SSN_GROUP_WIDTH-1:0];
    end
  endfunction

endpackage
