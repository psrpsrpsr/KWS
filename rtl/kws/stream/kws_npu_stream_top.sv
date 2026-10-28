`timescale 1ns/1ps
// Production-image-bound streaming integration. No RTL file initialization.
// The host loads the same ABI2 W8/parameter/LUT banks and attests image SHA.
module kws_npu_stream_top (
  input logic clk_i,rst_ni,flush_i,
  input logic start_valid_i,output logic start_ready_o,input logic [31:0] session_id_i,
  input logic model_ready_i,input logic [255:0] model_image_sha256_i,
  input logic stop_i,abort_i,output logic busy_o,output logic [5:0] phase_o,
  output logic done_valid_o,input logic done_ready_i,output logic [7:0] status_o,
  output logic [31:0] session_id_o,frames_committed_o,decisions_o,max_frame_cycles_o,
  input logic input_valid_i,output logic input_ready_o,input logic [63:0] input_data_i,
  input logic input_last_i,input logic [31:0] input_frame_i,
  output logic output_valid_o,input logic output_ready_i,output logic [63:0] output_data_o,
  output logic output_last_o,output logic [31:0] output_window_end_o,
  output logic output_startup_context_o,
  input logic weight_load_valid_i,output logic weight_load_ready_o,
  input logic [1:0] weight_load_bank_i,input logic [8:0] weight_load_row_i,
  input logic [31:0] weight_load_data_i,input logic [3:0] weight_load_strb_i,
  output logic weight_load_commit_o,
  input logic parameter_load_valid_i,output logic parameter_load_ready_o,
  input logic [1:0] parameter_load_bank_i,input logic [8:0] parameter_load_row_i,
  input logic [127:0] parameter_load_data_i,output logic parameter_load_commit_o,
  input logic lut_load_valid_i,output logic lut_load_ready_o,
  input logic [11:0] lut_load_addr_i,input logic [7:0] lut_load_data_i,
  output logic lut_load_commit_o,lut_load_bounds_error_o,
  output logic macro_cim_en_o,output logic [kws_macro_profile_pkg::COMPUTE_ROW_W-1:0] macro_cim_row_addr_o,
  output logic [kws_macro_profile_pkg::XIN_WIDTH-1:0] macro_xin_o,output logic macro_wsignd_cfg_o,
  output logic [7:0] macro_reuse_count_cfg_o,input logic macro_compute_ready_i,
  input logic [kws_macro_profile_pkg::ACC_OUT_WIDTH-1:0] macro_acc_out_i,input logic macro_acc_valid_i,
  output logic macro_global_rw_en_o,macro_global_rw_mode_o,
  output logic [kws_macro_profile_pkg::GLOBAL_ADDR_W-1:0] macro_global_row_addr_o,output logic [kws_macro_profile_pkg::GLOBAL_DATA_W-1:0] macro_global_wdata_o,
  output logic [kws_macro_profile_pkg::GLOBAL_BWEN_W-1:0] macro_global_bwen_o,input logic macro_global_ready_i,macro_global_done_i,
  input logic macro_err_valid_i,input logic [3:0] macro_err_code_i,
  output logic trace_write_o,output logic [31:0] trace_frame_o,output logic [6:0] trace_node_o,
  output logic [3:0] trace_lanes_o,output logic [3:0][12:0] trace_addr_o,
  output logic [3:0][7:0] trace_data_o,output logic trace_frame_commit_o,
  output logic [31:0] saturation_count_o,macro_program_count_o,macro_compute_count_o
);
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;
  `include "rtl/kws/stream/kws_stream_profile.svh"
  logic pf_valid,pf_ready,pf_result_valid,pf_result_ready,pf_approved,pf_busy,cancel;
  logic pf_dreq,pf_drdy,pf_drsp,pf_drsp_ready;
  abi2_desc_index_t pf_dindex;
  logic [127:0] pf_draw;
  logic pf_preq,pf_prdy,pf_prsp,pf_prsp_ready;
  logic [10:0] pf_pindex;
  logic cmd_valid,cmd_ready,retire_valid,retire_ready,execute_busy,execute_quiescent;
  abi2_op_command_t cmd;
  abi2_stream_context_t stream_context;
  abi2_engine_completion_t retire;
  logic io_wr_valid,io_wr_ready,io_wr_commit,io_wr_error;
  logic [3:0] io_wr_lanes;
  logic [3:0][12:0] io_wr_addr,io_rd_addr;
  logic [3:0][7:0] io_wr_data;
  logic io_rd_valid,io_rd_ready,io_rd_rsp_valid,io_rd_rsp_ready;
  logic f_rd_valid,f_rd_ready,f_rd_rsp_valid,f_rd_rsp_ready;
  logic f_wr_valid,f_wr_ready,f_wr_commit,f_wr_error;
  logic [3:0] f_rd_lanes,f_wr_lanes;
  logic [3:0][12:0] f_rd_addr,f_wr_addr;
  logic [3:0][7:0] f_wr_data;
  abi2_buffer_e f_rd_buffer,f_wr_buffer;
  logic f_role;
  logic s_rd_valid,s_rd_ready,s_rsp_valid,s_rsp_ready,s_rsp_error;
  logic [3:0] s_rd_lanes,s_rsp_lanes,s_wr_lanes;
  logic [3:0][12:0] s_rd_addr,s_wr_addr;
  logic [3:0][7:0] s_rsp_data,s_wr_data;
  logic s_wr_valid,s_wr_ready,s_wr_commit,s_wr_error,use_fabric;
  logic wreq,wrdy,wrsp,wrsp_ready;
  logic [8:0] wrow;
  logic [127:0] wdata;
  logic f_preq,f_prdy,f_prsp,f_prsp_ready;
  abi2_param_index_t f_pindex;
  logic m_preq,m_prdy,m_prsp,m_prsp_ready;
  logic [10:0] m_pindex;
  logic [127:0] m_pdata;
  logic lreq,lrdy,lrsp,lrsp_ready,lerror;
  logic [11:0] laddr;
  logic [7:0] ldata;
  logic pf_owner,model_locked;

  kws_stream_ctrl u_ctrl (
    .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),
    .start_valid_i(start_valid_i),.start_ready_o(start_ready_o),.session_id_i(session_id_i),
    .model_ready_i(model_ready_i),.model_image_sha256_i(model_image_sha256_i),
    .stop_i(stop_i),.abort_i(abort_i),.busy_o(busy_o),.phase_o(phase_o),
    .done_valid_o(done_valid_o),.done_ready_i(done_ready_i),.status_o(status_o),
    .session_id_o(session_id_o),.frames_committed_o(frames_committed_o),
    .decisions_o(decisions_o),.max_frame_cycles_o(max_frame_cycles_o),
    .input_valid_i(input_valid_i),.input_ready_o(input_ready_o),.input_data_i(input_data_i),
    .input_last_i(input_last_i),.input_frame_i(input_frame_i),
    .output_valid_o(output_valid_o),.output_ready_i(output_ready_i),.output_data_o(output_data_o),
    .output_last_o(output_last_o),.output_window_end_o(output_window_end_o),
    .output_startup_context_o(output_startup_context_o),
    .preflight_valid_o(pf_valid),.preflight_ready_i(pf_ready),.preflight_result_valid_i(pf_result_valid),
    .preflight_result_ready_o(pf_result_ready),.preflight_approved_i(pf_approved),.preflight_busy_i(pf_busy),
    .cancel_o(cancel),.cmd_valid_o(cmd_valid),.cmd_ready_i(cmd_ready),.cmd_o(cmd),.context_o(stream_context),
    .retire_valid_i(retire_valid),.retire_ready_o(retire_ready),.retire_i(retire),
    .execute_busy_i(execute_busy),.execute_quiescent_i(execute_quiescent),
    .io_wr_valid_o(io_wr_valid),.io_wr_ready_i(io_wr_ready),.io_wr_lanes_o(io_wr_lanes),
    .io_wr_addr_o(io_wr_addr),.io_wr_data_o(io_wr_data),.io_wr_commit_i(io_wr_commit),.io_wr_error_i(io_wr_error),
    .io_rd_valid_o(io_rd_valid),.io_rd_ready_i(io_rd_ready),.io_rd_addr_o(io_rd_addr),
    .io_rd_valid_i(io_rd_rsp_valid),.io_rd_ready_o(io_rd_rsp_ready),.io_rd_data_i(s_rsp_data),.io_rd_error_i(s_rsp_error),
    .memory_pending_i(s_rsp_valid||s_wr_commit||s_wr_error),
    .trace_frame_o(trace_frame_o),.trace_node_o(trace_node_o),.trace_frame_commit_o(trace_frame_commit_o)
  );
  abi2_program_preflight u_preflight(
    .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(cancel),.hard_flush_i(flush_i),
    .start_valid_i(pf_valid),.start_ready_o(pf_ready),
    .start_descriptor_count_i(abi2_desc_index_t'(STREAM_STEP_COUNT)),
    .start_parameter_used_records_i(12'(STREAM_PARAMETER_RECORDS)),.start_lut_used_bytes_i(13'(STREAM_LUT_BYTES)),
    .result_valid_o(pf_result_valid),.result_ready_i(pf_result_ready),.result_approved_o(pf_approved),
    .result_error_class_o(),.result_error_detail_o(),.result_record_error_detail_o(),
    .result_first_descriptor_o(),.result_first_record_o(),.result_first_body_ordinal_o(),
    .result_validated_descriptors_o(),.result_parameter_records_read_o(),.result_cim_descriptors_o(),
    .result_nfu_descriptors_o(),.result_barrier_descriptors_o(),.result_swap_descriptors_o(),
    .result_last_descriptors_o(),.result_last_descriptor_index_o(),.busy_o(pf_busy),
    .descriptor_req_valid_o(pf_dreq),.descriptor_req_ready_i(pf_drdy),.descriptor_req_index_o(pf_dindex),
    .descriptor_rsp_valid_i(pf_drsp),.descriptor_rsp_ready_o(pf_drsp_ready),.descriptor_rsp_raw_i(pf_draw),
    .descriptor_rsp_error_i(1'b0),.param_req_valid_o(pf_preq),.param_req_ready_i(pf_prdy),
    .param_req_index_o(pf_pindex),.param_rsp_valid_i(pf_prsp),.param_rsp_ready_o(pf_prsp_ready),
    .param_rsp_record_i(m_pdata),.param_rsp_error_i(1'b0)
  );
  assign pf_drdy=rst_ni&&!flush_i&&!pf_drsp;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin pf_drsp<=0;pf_draw<=0;end
    else if(flush_i) pf_drsp<=0;
    else begin
      if(pf_drsp&&pf_drsp_ready) pf_drsp<=0;
      if(pf_dreq&&pf_drdy) begin pf_drsp<=1;pf_draw<=stream_descriptor(int'(pf_dindex));end
    end
  end
  abi2_execute_fabric #(.STREAM_SUPPORT(1'b1)) u_execute (
    .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),.abort_i(cancel),
    .cmd_valid_i(cmd_valid),.cmd_ready_o(cmd_ready),.cmd_i(cmd),.stream_context_i(stream_context),
    .retire_valid_o(retire_valid),.retire_ready_i(retire_ready),.retire_o(retire),
    .quiescent_o(execute_quiescent),.busy_o(execute_busy),
    .saturation_count_o(saturation_count_o),.macro_program_count_o(macro_program_count_o),.macro_compute_count_o(macro_compute_count_o),
    .weight_req_valid_o(wreq),.weight_req_ready_i(wrdy),.weight_req_row_o(wrow),
    .weight_rsp_valid_i(wrsp),.weight_rsp_ready_o(wrsp_ready),.weight_rsp_data_i(wdata),.weight_rsp_error_i(1'b0),
    .spad_src_role_is_b_o(f_role),.spad_rd_req_valid_o(f_rd_valid),.spad_rd_req_ready_i(f_rd_ready),
    .spad_rd_buffer_o(f_rd_buffer),.spad_rd_lane_valid_o(f_rd_lanes),.spad_rd_addr_o(f_rd_addr),
    .spad_rd_rsp_valid_i(f_rd_rsp_valid),.spad_rd_rsp_ready_o(f_rd_rsp_ready),
    .spad_rd_rsp_lane_valid_i(s_rsp_lanes),.spad_rd_rsp_data_i(s_rsp_data),.spad_rd_rsp_bounds_error_i(s_rsp_error),
    .spad_wr_valid_o(f_wr_valid),.spad_wr_ready_i(f_wr_ready),.spad_wr_buffer_o(f_wr_buffer),
    .spad_wr_lane_valid_o(f_wr_lanes),.spad_wr_addr_o(f_wr_addr),.spad_wr_data_o(f_wr_data),
    .spad_wr_commit_i(f_wr_commit),.spad_wr_bounds_error_i(f_wr_error),
    .parameter_req_valid_o(f_preq),.parameter_req_ready_i(f_prdy),.parameter_req_index_o(f_pindex),
    .parameter_rsp_valid_i(f_prsp),.parameter_rsp_ready_o(f_prsp_ready),.parameter_rsp_record_i(m_pdata),.parameter_rsp_error_i(1'b0),
    .lut_req_valid_o(lreq),.lut_req_ready_i(lrdy),.lut_req_addr_o(laddr),
    .lut_rsp_valid_i(lrsp),.lut_rsp_ready_o(lrsp_ready),.lut_rsp_data_i(ldata),.lut_rsp_error_i(lerror),
    .macro_cim_en_o(macro_cim_en_o),.macro_cim_row_addr_o(macro_cim_row_addr_o),.macro_xin_o(macro_xin_o),
    .macro_wsignd_cfg_o(macro_wsignd_cfg_o),.macro_reuse_count_cfg_o(macro_reuse_count_cfg_o),
    .macro_compute_ready_i(macro_compute_ready_i),.macro_acc_out_i(macro_acc_out_i),.macro_acc_valid_i(macro_acc_valid_i),
    .macro_global_rw_en_o(macro_global_rw_en_o),.macro_global_rw_mode_o(macro_global_rw_mode_o),
    .macro_global_row_addr_o(macro_global_row_addr_o),.macro_global_wdata_o(macro_global_wdata_o),
    .macro_global_bwen_o(macro_global_bwen_o),.macro_global_ready_i(macro_global_ready_i),
    .macro_global_done_i(macro_global_done_i),.macro_err_valid_i(macro_err_valid_i),.macro_err_code_i(macro_err_code_i)
  );
  assign pf_owner=pf_busy||pf_valid;
  assign m_preq=pf_owner?pf_preq:f_preq;
  assign m_pindex=pf_owner?pf_pindex:f_pindex;
  assign pf_prdy=pf_owner&&m_prdy;assign f_prdy=!pf_owner&&m_prdy;
  assign pf_prsp=pf_owner&&m_prsp;assign f_prsp=!pf_owner&&m_prsp;
  assign m_prsp_ready=pf_owner?pf_prsp_ready:f_prsp_ready;
  assign model_locked=busy_o||(start_valid_i&&start_ready_o);
  abi2_model_mem u_model (
    .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),.load_locked_i(model_locked),
    .weight_load_valid_i(weight_load_valid_i),.weight_load_ready_o(weight_load_ready_o),
    .weight_load_bank_i(weight_load_bank_i),.weight_load_row_i(weight_load_row_i),
    .weight_load_data_i(weight_load_data_i),.weight_load_strb_i(weight_load_strb_i),.weight_load_commit_o(weight_load_commit_o),
    .parameter_load_valid_i(parameter_load_valid_i),.parameter_load_ready_o(parameter_load_ready_o),
    .parameter_load_bank_i(parameter_load_bank_i),.parameter_load_row_i(parameter_load_row_i),
    .parameter_load_data_i(parameter_load_data_i),.parameter_load_commit_o(parameter_load_commit_o),
    .lut_load_valid_i(lut_load_valid_i),.lut_load_ready_o(lut_load_ready_o),.lut_load_addr_i(lut_load_addr_i),
    .lut_load_data_i(lut_load_data_i),.lut_load_commit_o(lut_load_commit_o),.lut_load_bounds_error_o(lut_load_bounds_error_o),
    .weight_req_valid_i(wreq),.weight_req_ready_o(wrdy),.weight_req_row_i(wrow),
    .weight_rsp_valid_o(wrsp),.weight_rsp_ready_i(wrsp_ready),.weight_rsp_data_o(wdata),
    .parameter_req_valid_i(m_preq),.parameter_req_ready_o(m_prdy),.parameter_req_index_i(m_pindex),
    .parameter_rsp_valid_o(m_prsp),.parameter_rsp_ready_i(m_prsp_ready),.parameter_rsp_data_o(m_pdata),
    .lut_req_valid_i(lreq),.lut_req_ready_o(lrdy),.lut_req_addr_i(laddr),
    .lut_rsp_valid_o(lrsp),.lut_rsp_ready_i(lrsp_ready),.lut_rsp_data_o(ldata),.lut_rsp_bounds_error_o(lerror)
  );
  // A single owner persists through the fabric's last acknowledged write.
  assign use_fabric=execute_busy||cmd_valid;
  assign s_rd_valid=use_fabric?f_rd_valid:io_rd_valid;
  assign s_rd_lanes=use_fabric?f_rd_lanes:4'hf;
  assign s_rd_addr=use_fabric?f_rd_addr:io_rd_addr;
  assign f_rd_ready=use_fabric&&s_rd_ready;assign io_rd_ready=!use_fabric&&s_rd_ready;
  assign f_rd_rsp_valid=use_fabric&&s_rsp_valid;assign io_rd_rsp_valid=!use_fabric&&s_rsp_valid;
  assign s_rsp_ready=use_fabric?f_rd_rsp_ready:io_rd_rsp_ready;
  assign s_wr_valid=use_fabric?f_wr_valid:io_wr_valid;
  assign s_wr_lanes=use_fabric?f_wr_lanes:io_wr_lanes;
  assign s_wr_addr=use_fabric?f_wr_addr:io_wr_addr;
  assign s_wr_data=use_fabric?f_wr_data:io_wr_data;
  assign f_wr_ready=use_fabric&&s_wr_ready;assign io_wr_ready=!use_fabric&&s_wr_ready;
  assign f_wr_commit=use_fabric&&s_wr_commit;assign io_wr_commit=!use_fabric&&s_wr_commit;
  assign f_wr_error=use_fabric&&s_wr_error;assign io_wr_error=!use_fabric&&s_wr_error;
  kws_stream_state_store #(.ENTRIES(STREAM_TOTAL_ENTRIES)) u_state (
    .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),
    .rd_valid_i(s_rd_valid),.rd_ready_o(s_rd_ready),.rd_lanes_i(s_rd_lanes),.rd_addr_i(s_rd_addr),
    .rd_valid_o(s_rsp_valid),.rd_ready_i(s_rsp_ready),.rd_lanes_o(s_rsp_lanes),.rd_data_o(s_rsp_data),.rd_error_o(s_rsp_error),
    .wr_valid_i(s_wr_valid),.wr_ready_o(s_wr_ready),.wr_lanes_i(s_wr_lanes),.wr_addr_i(s_wr_addr),.wr_data_i(s_wr_data),
    .wr_commit_o(s_wr_commit),.wr_error_o(s_wr_error)
  );
  assign trace_write_o=f_wr_valid&&f_wr_ready;
  assign trace_lanes_o=f_wr_lanes;assign trace_addr_o=f_wr_addr;assign trace_data_o=f_wr_data;
endmodule
