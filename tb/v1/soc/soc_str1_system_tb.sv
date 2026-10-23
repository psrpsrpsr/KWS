`timescale 1ns/1ps
`include "tb/v1/models/abi2_cim_macro_model.sv"
module soc_str1_system_tb;
  import kws_soc_pkg::*;
  logic clk_i;
  logic rst_ni;
  logic flush_i;
  logic [11:0] s_axil_awaddr;
  logic [2:0] s_axil_awprot;
  logic s_axil_awvalid;
  logic s_axil_awready;
  logic [31:0] s_axil_wdata;
  logic [3:0] s_axil_wstrb;
  logic s_axil_wvalid;
  logic s_axil_wready;
  logic [1:0] s_axil_bresp;
  logic s_axil_bvalid;
  logic s_axil_bready;
  logic [11:0] s_axil_araddr;
  logic [2:0] s_axil_arprot;
  logic s_axil_arvalid;
  logic s_axil_arready;
  logic [31:0] s_axil_rdata;
  logic [1:0] s_axil_rresp;
  logic s_axil_rvalid;
  logic s_axil_rready;
  logic irq_o;
  logic busy_o;
  logic [3:0] phase_o;
  logic [0:0] m_axi_arid;
  logic [63:0] m_axi_araddr;
  logic [7:0] m_axi_arlen;
  logic [2:0] m_axi_arsize;
  logic [1:0] m_axi_arburst;
  logic m_axi_arlock;
  logic [3:0] m_axi_arcache;
  logic [2:0] m_axi_arprot;
  logic [3:0] m_axi_arqos;
  logic m_axi_arvalid;
  logic m_axi_arready;
  logic [0:0] m_axi_rid;
  logic [63:0] m_axi_rdata;
  logic [1:0] m_axi_rresp;
  logic m_axi_rlast;
  logic m_axi_rvalid;
  logic m_axi_rready;
  logic [0:0] m_axi_awid;
  logic [63:0] m_axi_awaddr;
  logic [7:0] m_axi_awlen;
  logic [2:0] m_axi_awsize;
  logic [1:0] m_axi_awburst;
  logic m_axi_awlock;
  logic [3:0] m_axi_awcache;
  logic [2:0] m_axi_awprot;
  logic [3:0] m_axi_awqos;
  logic m_axi_awvalid;
  logic m_axi_awready;
  logic [63:0] m_axi_wdata;
  logic [7:0] m_axi_wstrb;
  logic m_axi_wlast;
  logic m_axi_wvalid;
  logic m_axi_wready;
  logic [0:0] m_axi_bid;
  logic [1:0] m_axi_bresp;
  logic m_axi_bvalid;
  logic m_axi_bready;
  logic trace_exec_write_valid_o;
  abi2_runtime_pkg::abi2_desc_index_t trace_descriptor_index_o;
  kws_npu_abi2_pkg::abi2_buffer_e trace_buffer_o;
  logic [3:0] trace_lane_valid_o;
  logic [3:0][12:0] trace_addr_o;
  logic [3:0][7:0] trace_data_o;
  logic macro_cim_en_o;
  logic [4:0] macro_cim_row_addr_o;
  logic [511:0] macro_xin_o;
  logic macro_wsignd_cfg_o;
  logic [7:0] macro_reuse_count_cfg_o;
  logic macro_compute_ready_i;
  logic [191:0] macro_acc_out_i;
  logic macro_acc_valid_i;
  logic macro_global_rw_en_o;
  logic macro_global_rw_mode_o;
  logic [9:0] macro_global_row_addr_o;
  logic [127:0] macro_global_wdata_o;
  logic [15:0] macro_global_bwen_o;
  logic macro_global_ready_i;
  logic macro_global_done_i;
  logic macro_err_valid_i;
  logic [3:0] macro_err_code_i;
  logic [31:0] cu_awaddr_o;
  logic cu_awvalid_o;
  logic cu_awready_i;
  logic [31:0] cu_wdata_o;
  logic [3:0] cu_wstrb_o;
  logic cu_wvalid_o;
  logic cu_wready_i;
  logic [1:0] cu_bresp_i;
  logic cu_bvalid_i;
  logic cu_bready_o;
  logic [31:0] cu_araddr_o;
  logic cu_arvalid_o;
  logic cu_arready_i;
  logic [31:0] cu_rdata_i;
  logic [1:0] cu_rresp_i;
  logic cu_rvalid_i;
  logic cu_rready_o;
  logic cu_backend_ready_o;
  logic [2:0] cu_backend_cap_o;
  logic cu_backend_audio_ready_o;
  logic [31:0] cu_backend_audio_cap_o;
  logic [31:0] cu_model_generation_o;
  logic cu_result_valid_o;
  logic cu_result_ready_i;
  logic [31:0] cu_result_seq_o;
  logic [31:0] cu_result_id_o;
  logic [31:0] cu_result_error_o;
  logic [31:0] cu_result_bytes_o;
  logic [63:0] cu_result_fault_addr_o;
  logic cu_task_active_i;
  logic cu_task_valid_i;
  logic cu_task_ready_o;
  logic [31:0] cu_task_seq_i;
  logic [31:0] cu_task_id_i;
  logic [63:0] cu_task_input_addr_i;
  logic [63:0] cu_task_output_addr_i;
  logic [31:0] cu_task_input_bytes_i;
  logic [31:0] cu_task_output_capacity_i;
  logic [31:0] cu_task_resource_mask_i;
  logic [31:0] cu_task_flags_i;
  logic [31:0] cu_task_generation_i;
  logic cu_task_audio_valid_i;
  logic [63:0] cu_task_audio_desc_addr_i;
  logic [31:0] cu_task_audio_desc_bytes_i;
  logic cu_evt_valid_i;
  logic [7:0] cu_evt_id_i;
  logic cu_evt_ready_o;
  logic cu_quiesce_req_i;
  logic manager_reclaim;
  logic cu_quiesce_ack_o;
  logic cu_abort_req_i;
  logic cu_abort_ack_o;
  logic cu_idle_o;
  logic cu_soc_fault_i;
  logic i2s_clk_i;
  logic [31:0] i2s_data_i;
  logic i2s_channel_i;
  logic [31:0] i2s_seq_i;
  logic i2s_valid_i;
  logic i2s_ready_o;
  logic i2s_active_i;
  logic i2s_fault_i;
  logic i2s_attached_o;

  logic [31:0] grant;
  AXI_LITE #(.AXI_ADDR_WIDTH(32),.AXI_DATA_WIDTH(32)) ctrl();
  AXI_LITE #(.AXI_ADDR_WIDTH(32),.AXI_DATA_WIDTH(32)) soc_ctrl();
  AXI_BUS #(.AXI_ADDR_WIDTH(32),.AXI_DATA_WIDTH(64),.AXI_ID_WIDTH(6),.AXI_USER_WIDTH(1)) data();
  logic adapter_dma_idle,adapter_dma_fault;logic [63:0] adapter_dma_fault_addr;
  logic mb_cfg_valid=0,mb_cfg_write=0,mb_cfg_ready,mb_cfg_error;
  logic [7:0] mb_cfg_addr=0;logic [31:0] mb_cfg_data=0,mb_cfg_read;
  logic mb_task_active_o;
  logic mb_task_valid_o;
  logic [31:0] mb_task_seq_o;
  logic [31:0] mb_task_id_o;
  logic [63:0] mb_task_input_addr_o;
  logic [63:0] mb_task_output_addr_o;
  logic [31:0] mb_task_input_bytes_o;
  logic [31:0] mb_task_output_capacity_o;
  logic [31:0] mb_task_resource_mask_o;
  logic [31:0] mb_task_flags_o;
  logic [31:0] mb_task_generation_o;
  logic mb_task_audio_valid_o;
  logic [63:0] mb_task_audio_desc_addr_o;
  logic [31:0] mb_task_audio_desc_bytes_o;
  logic mb_abort_req_o;
  logic mb_result_ready_o;
  assign ctrl.aw_addr={20'b0,s_axil_awaddr};
  assign ctrl.aw_prot=s_axil_awprot;
  assign ctrl.aw_valid=s_axil_awvalid;
  assign s_axil_awready=ctrl.aw_ready;
  assign ctrl.w_data=s_axil_wdata;
  assign ctrl.w_strb=s_axil_wstrb;
  assign ctrl.w_valid=s_axil_wvalid;
  assign s_axil_wready=ctrl.w_ready;
  assign s_axil_bresp=ctrl.b_resp;
  assign s_axil_bvalid=ctrl.b_valid;
  assign ctrl.b_ready=s_axil_bready;
  assign ctrl.ar_addr={20'b0,s_axil_araddr};
  assign ctrl.ar_prot=s_axil_arprot;
  assign ctrl.ar_valid=s_axil_arvalid;
  assign s_axil_arready=ctrl.ar_ready;
  assign s_axil_rdata=ctrl.r_data;
  assign s_axil_rresp=ctrl.r_resp;
  assign s_axil_rvalid=ctrl.r_valid;
  assign ctrl.r_ready=s_axil_rready;
  assign m_axi_arid=data.ar_id;
  assign m_axi_araddr={32'b0,data.ar_addr};
  assign m_axi_arlen=data.ar_len;
  assign m_axi_arsize=data.ar_size;
  assign m_axi_arburst=data.ar_burst;
  assign m_axi_arlock=data.ar_lock;
  assign m_axi_arcache=data.ar_cache;
  assign m_axi_arprot=data.ar_prot;
  assign m_axi_arqos=data.ar_qos;
  assign m_axi_arvalid=data.ar_valid;
  assign data.ar_ready=m_axi_arready;
  assign data.r_id={5'b0,m_axi_rid};
  assign data.r_data=m_axi_rdata;
  assign data.r_resp=m_axi_rresp;
  assign data.r_last=m_axi_rlast;
  assign data.r_valid=m_axi_rvalid;
  assign m_axi_rready=data.r_ready;
  assign m_axi_awid=data.aw_id;
  assign m_axi_awaddr={32'b0,data.aw_addr};
  assign m_axi_awlen=data.aw_len;
  assign m_axi_awsize=data.aw_size;
  assign m_axi_awburst=data.aw_burst;
  assign m_axi_awlock=data.aw_lock;
  assign m_axi_awcache=data.aw_cache;
  assign m_axi_awprot=data.aw_prot;
  assign m_axi_awqos=data.aw_qos;
  assign m_axi_awvalid=data.aw_valid;
  assign data.aw_ready=m_axi_awready;
  assign m_axi_wdata=data.w_data;
  assign m_axi_wstrb=data.w_strb;
  assign m_axi_wlast=data.w_last;
  assign m_axi_wvalid=data.w_valid;
  assign data.w_ready=m_axi_wready;
  assign data.b_id={5'b0,m_axi_bid};
  assign data.b_resp=m_axi_bresp;
  assign data.b_valid=m_axi_bvalid;
  assign m_axi_bready=data.b_ready;
  assign data.r_user=0;assign data.b_user=0;
  abi2_kws_pulp_adapter #(.NPU_CU_ENABLE(1),.NPU_AUDIO_TASK_ENABLE(1),.NPU_I2S_STREAM_ENABLE(1)) u_dut(
    .ctrl(ctrl),
    .data(data),
    .soc_ctrl(soc_ctrl),
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .soc_i2s_ready_o(i2s_ready_o),
    .i2s_attached_o(i2s_attached_o),
    .quiesce_req_i(cu_quiesce_req_i),
    .reclaim_req_i(manager_reclaim),
    .quiesce_ack_o(cu_quiesce_ack_o),
    .backend_idle_o(cu_idle_o),
    .soc_evt_valid_i(cu_evt_valid_i),
    .soc_evt_ready_o(cu_evt_ready_o),
    .soc_evt_id_i(cu_evt_id_i),
    .soc_fault_i(cu_soc_fault_i),
    .dma_idle_o(adapter_dma_idle),
    .dma_fault_o(adapter_dma_fault),
    .dma_fault_addr_o(adapter_dma_fault_addr),
    .soc_i2s_clk_i(i2s_clk_i),
    .soc_i2s_data_i(i2s_data_i),
    .soc_i2s_valid_i(i2s_valid_i),
    .soc_i2s_channel_i(i2s_channel_i),
    .soc_i2s_seq_i(i2s_seq_i),
    .soc_i2s_active_i(i2s_active_i),
    .soc_i2s_fault_i(i2s_fault_i),
    .backend_ready_o(cu_backend_ready_o),
    .backend_cap_o(cu_backend_cap_o),
    .backend_audio_ready_o(cu_backend_audio_ready_o),
    .backend_audio_cap_o(cu_backend_audio_cap_o),
    .model_generation_o(cu_model_generation_o),
    .task_active_i(mb_task_active_o),
    .task_valid_i(mb_task_valid_o),
    .task_ready_o(cu_task_ready_o),
    .task_seq_i(mb_task_seq_o),
    .task_id_i(mb_task_id_o),
    .task_input_addr_i(mb_task_input_addr_o),
    .task_output_addr_i(mb_task_output_addr_o),
    .task_input_bytes_i(mb_task_input_bytes_o),
    .task_output_capacity_i(mb_task_output_capacity_o),
    .task_resource_mask_i(mb_task_resource_mask_o),
    .task_flags_i(mb_task_flags_o),
    .task_generation_i(mb_task_generation_o),
    .task_audio_valid_i(mb_task_audio_valid_o),
    .task_audio_desc_addr_i(mb_task_audio_desc_addr_o),
    .task_audio_desc_bytes_i(mb_task_audio_desc_bytes_o),
    .abort_req_i(mb_abort_req_o),
    .abort_ack_o(cu_abort_ack_o),
    .result_valid_o(cu_result_valid_o),
    .result_ready_i(mb_result_ready_o),
    .result_seq_o(cu_result_seq_o),
    .result_id_o(cu_result_id_o),
    .result_error_o(cu_result_error_o),
    .result_bytes_o(cu_result_bytes_o),
    .result_fault_addr_o(cu_result_fault_addr_o),
    .irq_o(irq_o),
    .busy_o(busy_o),
    .phase_o(phase_o),
    .trace_exec_write_valid_o(trace_exec_write_valid_o),
    .trace_descriptor_index_o(trace_descriptor_index_o),
    .trace_buffer_o(trace_buffer_o),
    .trace_lane_valid_o(trace_lane_valid_o),
    .trace_addr_o(trace_addr_o),
    .trace_data_o(trace_data_o),
    .macro_cim_en_o(macro_cim_en_o),
    .macro_cim_row_addr_o(macro_cim_row_addr_o),
    .macro_xin_o(macro_xin_o),
    .macro_wsignd_cfg_o(macro_wsignd_cfg_o),
    .macro_reuse_count_cfg_o(macro_reuse_count_cfg_o),
    .macro_compute_ready_i(macro_compute_ready_i),
    .macro_acc_out_i(macro_acc_out_i),
    .macro_acc_valid_i(macro_acc_valid_i),
    .macro_global_rw_en_o(macro_global_rw_en_o),
    .macro_global_rw_mode_o(macro_global_rw_mode_o),
    .macro_global_row_addr_o(macro_global_row_addr_o),
    .macro_global_wdata_o(macro_global_wdata_o),
    .macro_global_bwen_o(macro_global_bwen_o),
    .macro_global_ready_i(macro_global_ready_i),
    .macro_global_done_i(macro_global_done_i),
    .macro_err_valid_i(macro_err_valid_i),
    .macro_err_code_i(macro_err_code_i)
  );
  logic cpu_valid=0,cpu_write=0,cpu_ready,cpu_error;
  logic [31:0] cpu_addr=0,cpu_wdata=0,cpu_rdata;
  logic cfg_valid,cfg_rwn,cfg_ready,cfg_error,i2s_idle,i2s_supported,i2s_stop_ack,i2s_leaf_fault;
  logic [4:0] cfg_addr;
  logic [3:0] cfg_be;
  logic [31:0] cfg_wdata,cfg_rdata;
  logic [15:0] managed_mask,stop_mask,owners,reserved_mask,freeze_mask,fault_mask,cpu_owners;
  logic [15:0] resource_grant;
  logic external_quiesce=0,total_quiesce_ack;
  logic [159:0] raw_events=0;
  logic [63:0] serial_words,source_count;
  logic control_idle,guard_idle;
  assign grant={16'b0,resource_grant};
  soc_str1_control_plane #(.RECLAIM_TIMEOUT_CYCLES(1000000)) u_plane(
    .clk_i(clk_i),.rst_ni(rst_ni),.ctrl(soc_ctrl),
    .cpu_cfg_valid_i(cpu_valid),.cpu_cfg_write_i(cpu_write),.cpu_cfg_addr_i(cpu_addr),
    .cpu_cfg_wdata_i(cpu_wdata),.cpu_cfg_be_i(4'hf),.cpu_cfg_ready_o(cpu_ready),
    .cpu_cfg_rdata_o(cpu_rdata),.cpu_cfg_error_o(cpu_error),
    .i2s_cfg_valid_o(cfg_valid),.i2s_cfg_rwn_o(cfg_rwn),.i2s_cfg_addr_o(cfg_addr),
    .i2s_cfg_wdata_o(cfg_wdata),.i2s_cfg_be_o(cfg_be),.i2s_cfg_ready_i(cfg_ready),
    .i2s_cfg_error_i(cfg_error),.i2s_cfg_rdata_i(cfg_rdata),
    .i2s_idle_i(i2s_idle),.i2s_fault_i(i2s_leaf_fault),.i2s_supported_i(i2s_supported),.raw_soc_events_i(raw_events),
    .soc_evt_valid_o(cu_evt_valid_i),.soc_evt_id_o(cu_evt_id_i),.soc_evt_ready_i(cu_evt_ready_o),
    .quiesce_req_i(external_quiesce),.quiesce_req_o(cu_quiesce_req_i),.quiesce_ack_o(total_quiesce_ack),
    .reclaim_req_o(manager_reclaim),
    .backend_ready_i(cu_backend_ready_o),.backend_cap_i(cu_backend_cap_o),
    .backend_audio_ready_i(cu_backend_audio_ready_o),.backend_audio_cap_i(cu_backend_audio_cap_o),
    .model_generation_i(cu_model_generation_o),.backend_idle_i(cu_idle_o),
    .backend_quiesce_ack_i(cu_quiesce_ack_o),.backend_busy_i(busy_o),
    .dma_idle_i(adapter_dma_idle),.dma_fault_i(adapter_dma_fault),.dma_fault_addr_i(adapter_dma_fault_addr),
    .resource_grant_o(resource_grant),.resource_managed_o(managed_mask),.resource_stop_req_o(stop_mask),
    .cpu_owned_o(cpu_owners),.npu_owned_o(owners),.reserved_o(reserved_mask),.freeze_o(freeze_mask),
    .fault_mask_o(fault_mask),.soc_fault_o(cu_soc_fault_i),.control_idle_o(control_idle),.guard_idle_o(guard_idle),
    .task_active_o(mb_task_active_o),
    .config_protect_o(),
    .task_irq_o(),
    .task_valid_o(mb_task_valid_o),
    .task_ready_i(cu_task_ready_o),
    .task_seq_o(mb_task_seq_o),
    .task_id_o(mb_task_id_o),
    .task_input_addr_o(mb_task_input_addr_o),
    .task_output_addr_o(mb_task_output_addr_o),
    .task_input_bytes_o(mb_task_input_bytes_o),
    .task_output_capacity_o(mb_task_output_capacity_o),
    .task_resource_mask_o(mb_task_resource_mask_o),
    .task_flags_o(mb_task_flags_o),
    .task_generation_o(mb_task_generation_o),
    .task_audio_valid_o(mb_task_audio_valid_o),
    .task_audio_desc_addr_o(mb_task_audio_desc_addr_o),
    .task_audio_desc_bytes_o(mb_task_audio_desc_bytes_o),
    .abort_req_o(mb_abort_req_o),
    .abort_ack_i(cu_abort_ack_o),
    .result_valid_i(cu_result_valid_o),
    .result_ready_o(mb_result_ready_o),
    .result_seq_i(cu_result_seq_o),
    .result_id_i(cu_result_id_o),
    .result_error_i(cu_result_error_o),
    .result_bytes_i(cu_result_bytes_o),
    .result_fault_addr_i(cu_result_fault_addr_o)
  );


  str1_i2s_device u_audio(
    .sys_clk_i(clk_i),.rst_ni(rst_ni),.managed_i(managed_mask[4]),.stop_req_i(stop_mask[4]),
    .cfg_valid_i(cfg_valid),.cfg_rwn_i(cfg_rwn),.cfg_addr_i(cfg_addr),.cfg_data_i(cfg_wdata),.cfg_be_i(cfg_be),
    .cfg_ready_o(cfg_ready),.cfg_error_o(cfg_error),.cfg_data_o(cfg_rdata),
    .stream_available_i(i2s_attached_o),.stream_ready_i(i2s_ready_o),.stream_clk_o(i2s_clk_i),
    .stream_data_o(i2s_data_i),.stream_seq_o(i2s_seq_i),.stream_valid_o(i2s_valid_i),
    .stream_channel_o(i2s_channel_i),.stream_active_o(i2s_active_i),.stream_fault_o(i2s_fault_i),
    .idle_o(i2s_idle),.supported_o(i2s_supported),.stop_ack_o(i2s_stop_ack),.fault_o(i2s_leaf_fault),
    .serial_word_count_o(serial_words),.source_count_o(source_count));

  abi2_cim_macro_model u_macro_model (
    .clk_i(clk_i), .rst_ni(rst_ni),
    .cim_en_i(macro_cim_en_o),
    .cim_row_addr_i(macro_cim_row_addr_o), .xin_i(macro_xin_o),
    .wsignd_cfg_i(macro_wsignd_cfg_o),
    .reuse_count_cfg_i(macro_reuse_count_cfg_o),
    .compute_ready_o(macro_compute_ready_i),
    .acc_out_o(macro_acc_out_i), .acc_valid_o(macro_acc_valid_i),
    .global_rw_en_i(macro_global_rw_en_o),
    .global_rw_mode_i(macro_global_rw_mode_o),
    .global_row_addr_i(macro_global_row_addr_o),
    .global_wdata_i(macro_global_wdata_o),
    .global_bwen_i(macro_global_bwen_o),
    .global_ready_o(macro_global_ready_i),
    .global_done_o(macro_global_done_i),
    .err_valid_o(macro_err_valid_i), .err_code_o(macro_err_code_i)
  );


  always #20 clk_i=~clk_i; // Declared simulation SYS=25MHz; not a board assumption.
  integer cancel_mode=0,active_cancel_mode=0,early_reclaim_deadline=-1,session_count=1,started_cycle,stop_cycle,first_pcm_cycle=-1,first_logit_cycle=-1,last_logit_cycle=-1;
  integer consumed_records=0,expected_frames=0;
  logic[31:0] expected_seq;
  logic cancellation_sent=0;
  wire active_arithmetic = u_dut.i_npu.u_core.fabric_busy ||
      u_dut.i_npu.u_session.u_frontend.u_fe.wbusy ||
      u_dut.i_npu.u_session.u_frontend.u_fe.fbusy ||
      u_dut.i_npu.u_session.u_frontend.u_fe.pbusy ||
      u_dut.i_npu.u_session.u_frontend.u_fe.lbusy;
  integer cycles=0,checks=0,sample_count=1200,pcm_index=0,feature_bytes=0,decision_count=0,mixed=0;
  logic [127:0] finite_descriptors[69];
  logic [7:0] finite_input[4040],finite_logits[12];
  logic [63:0] memory[0:8191];
  logic [31:0] weight0[512],weight1[512],weight2[512],weight3[512];
  logic [127:0] param0[512],param1[512],param2[512],param3[512];
  logic [7:0] lut[3072],features[12000],gold_logits[2400];
  logic [15:0] pcm_mem[48000];
  string fixture,mempath;
  logic aw_active=0,ar_active=0;
  logic [31:0] wa_q,ra_q;
  integer wi=0,ri=0,wn=0,rn=0,delay_b=0;
  logic cu_aw_seen=0,cu_w_seen=0;
  logic [31:0] cu_addr_q,cu_data_q,manager_seq=0,event_index=0,event_mask=0,source_seq=0;
  logic source_run=0,source_stop=0,source_finished=1;
  integer claim_count=0,release_count=0;
  logic [31:0] rd32;
  assign m_axi_awready=rst_ni&&!aw_active&&!m_axi_bvalid&&delay_b==0&&cycles%3==0;
  assign m_axi_wready=rst_ni&&aw_active&&cycles%5!=0;
  assign m_axi_arready=rst_ni&&!ar_active&&!m_axi_rvalid&&cycles%4==0;
  always @(posedge clk_i) if(rst_ni)begin
    cycles<=cycles+1;
    if(u_dut.i_npu.u_session.fmt_valid&&u_dut.i_npu.u_session.fe_pcm_ready&&!u_dut.i_npu.u_session.discard_pcm&&first_pcm_cycle<0)first_pcm_cycle<=cycles;
    if(u_dut.i_npu.logits_valid&&u_dut.i_npu.logits_ready&&u_dut.i_npu.logits_last)begin
      if(first_logit_cycle<0)first_logit_cycle<=cycles;
      if(last_logit_cycle>=0)$display("LOGIT_INTERVAL cycles=%0d",cycles-last_logit_cycle);
      last_logit_cycle<=cycles;
    end
    if(m_axi_awvalid&&m_axi_awready)begin
      if(m_axi_awaddr[63:32]!=0||m_axi_awaddr<64'h1c010000||m_axi_awaddr>=64'h1c020000||m_axi_awsize!=3||m_axi_awburst!=1)
        $fatal(1,"illegal AW %h",m_axi_awaddr);
      aw_active<=1;wa_q<=m_axi_awaddr[31:0];wi<=0;wn<=m_axi_awlen+1;
    end
    if(m_axi_wvalid&&m_axi_wready)begin
      for(integer b=0;b<8;b++)if(m_axi_wstrb[b])memory[((wa_q-32'h1c010000)>>3)+wi][8*b+:8]<=m_axi_wdata[8*b+:8];
      if(m_axi_wlast!=(wi==wn-1))$fatal(1,"WLAST");
      if(m_axi_wlast)begin aw_active<=0;delay_b<=7;end else wi<=wi+1;
    end
    if(delay_b>0)begin delay_b<=delay_b-1;if(delay_b==1)m_axi_bvalid<=1;end
    if(m_axi_bvalid&&m_axi_bready)m_axi_bvalid<=0;
    if(m_axi_arvalid&&m_axi_arready)begin
      if(m_axi_araddr[63:32]!=0||m_axi_araddr<64'h1c010000||m_axi_araddr>=64'h1c020000||m_axi_arsize!=3||m_axi_arburst!=1)
        $fatal(1,"illegal AR %h",m_axi_araddr);
      ar_active<=1;ra_q<=m_axi_araddr[31:0];ri<=0;rn<=m_axi_arlen+1;
    end
    if(ar_active&&!m_axi_rvalid&&cycles%3!=0)begin
      m_axi_rvalid<=1;m_axi_rdata<=memory[((ra_q-32'h1c010000)>>3)+ri];m_axi_rlast<=ri==rn-1;
    end
    if(m_axi_rvalid&&m_axi_rready)begin m_axi_rvalid<=0;if(m_axi_rlast)ar_active<=0;else ri<=ri+1;end
    if(u_dut.i_npu.backend_input_valid_o&&u_dut.i_npu.backend_input_ready_i)begin
      for(integer b=0;b<8;b++)if(u_dut.i_npu.backend_input_data_o[b*8+:8]!==features[feature_bytes+b])
        $fatal(1,"feature mismatch byte=%0d got=%h expected=%h",feature_bytes+b,u_dut.i_npu.backend_input_data_o[b*8+:8],features[feature_bytes+b]);
      feature_bytes<=feature_bytes+8;
    end
  end
  task automatic check(input logic condition,input string message);
    if(condition!==1'b1)$fatal(1,"%s",message);checks++;
  endtask
  task automatic write32(input logic [11:0] address,input logic [31:0] value,input logic [1:0] response=0);
    @(negedge clk_i);s_axil_awaddr=address;s_axil_awvalid=1;
    do @(posedge clk_i);while(!s_axil_awready);
    @(negedge clk_i);s_axil_awvalid=0;
    repeat(2)@(negedge clk_i);s_axil_wdata=value;s_axil_wvalid=1;
    do @(posedge clk_i);while(!s_axil_wready);
    @(negedge clk_i);s_axil_wvalid=0;s_axil_bready=1;
    do @(posedge clk_i);while(!s_axil_bvalid);
    if(s_axil_bresp!==response)$fatal(1,"CSR write addr=%h data=%h resp=%h expected=%h",address,value,s_axil_bresp,response);
    @(negedge clk_i);s_axil_bready=0;
  endtask
  task automatic read32(input logic [11:0] address,output logic [31:0] value);
    @(negedge clk_i);s_axil_araddr=address;s_axil_arvalid=1;
    do @(posedge clk_i);while(!s_axil_arready);
    @(negedge clk_i);s_axil_arvalid=0;s_axil_rready=1;
    do @(posedge clk_i);while(!s_axil_rvalid);
    if(s_axil_rresp!=0)$fatal(1,"CSR read %h",address);value=s_axil_rdata;
    @(negedge clk_i);s_axil_rready=0;
  endtask
  task automatic load_model;
    logic [31:0] w;logic [127:0] p;
    mempath=$sformatf("%s/model/weight_bank0.mem",fixture);$readmemh(mempath,weight0);mempath=$sformatf("%s/model/weight_bank1.mem",fixture);$readmemh(mempath,weight1);
    mempath=$sformatf("%s/model/weight_bank2.mem",fixture);$readmemh(mempath,weight2);mempath=$sformatf("%s/model/weight_bank3.mem",fixture);$readmemh(mempath,weight3);
    mempath=$sformatf("%s/model/param_bank0.mem",fixture);$readmemh(mempath,param0);mempath=$sformatf("%s/model/param_bank1.mem",fixture);$readmemh(mempath,param1);
    mempath=$sformatf("%s/model/param_bank2.mem",fixture);$readmemh(mempath,param2);mempath=$sformatf("%s/model/param_bank3.mem",fixture);$readmemh(mempath,param3);
    mempath=$sformatf("%s/model/lut.mem",fixture);$readmemh(mempath,lut);
    write32(12'h800,1);write32(CSR_MODEL_CONTROL,CSR_MODEL_BEGIN);
    write32(CSR_MODEL_CONTROL,CSR_MODEL_PUBLISH,2);
    write32(12'h808,MODEL_ID);write32(12'h80c,kws_npu_abi2_pkg::NUMERIC_PROFILE_W8A8_SYM_RNE);write32(12'h810,1700);write32(12'h814,3072);write32(12'h828,15);
    for(integer row=0;row<512;row++)for(integer bank=0;bank<4;bank++)begin
      case(bank)0:begin w=weight0[row];p=param0[row];end 1:begin w=weight1[row];p=param1[row];end
        2:begin w=weight2[row];p=param2[row];end 3:begin w=weight3[row];p=param3[row];end endcase
      write32(12'h820,row*4+bank);write32(12'h824,w);write32(12'h82c,1);
      if(row*4+bank<1700)begin
        write32(12'h830,row*4+bank);
        for(integer j=0;j<4;j++)write32(12'h834+j*4,p[j*32+:32]);
        write32(12'h844,1);
      end
    end
    for(integer i=0;i<3072;i++)begin write32(12'h848,i);write32(12'h84c,{24'b0,lut[i]});write32(12'h850,1);end
    write32(12'h800,2);
    for(integer i=0;i<8;i++)write32(CSR_IMAGE_SHA_BASE+i*4,CAF1_IMAGE_SHA256[i*32+:32]);
    write32(CSR_MODEL_CONTROL,CSR_MODEL_PUBLISH);
    read32(CSR_MODEL_STATUS,rd32);check(rd32[0]&&rd32[2],"full loader coverage and publication");
    check(cu_model_generation_o==1,"generation publish");
    $display("MODEL_PORTAL PASS cycles=%0d",cycles);
  endtask
  task automatic finite_job(input integer seq);
    mb_write(MB_AUDIO_MODE,0);mb_write(MB_AUDIO_DESC_LO,0);mb_write(MB_AUDIO_DESC_HI,0);mb_write(MB_AUDIO_DESC_BYTES,0);
    if(seq==101)begin
      mempath=$sformatf("%s/finite/descriptors.mem",fixture);$readmemh(mempath,finite_descriptors);
      mempath=$sformatf("%s/finite/input_whc.mem",fixture);$readmemh(mempath,finite_input);
      mempath=$sformatf("%s/finite/logits.mem",fixture);$readmemh(mempath,finite_logits);
      write32(12'h700,1);
      for(integer i=0;i<69;i++)for(integer w=0;w<4;w++)write32(12'h100+i*16+w*4,finite_descriptors[i][w*32+:32]);
      write32(12'h704,69);write32(12'h708,PROGRAM_ID);write32(12'h70c,MODEL_ID);
      write32(12'h710,kws_npu_abi2_pkg::NUMERIC_PROFILE_W8A8_SYM_RNE);write32(12'h700,2);
    end
    for(integer i=0;i<4040;i++)memory[2048+i/8][(i%8)*8+:8]=finite_input[i];
    cu_task_seq_i=seq;cu_task_id_i=seq+10;cu_task_generation_i=1;cu_task_flags_i=0;
    cu_task_audio_valid_i=0;cu_task_resource_mask_i=0;cu_task_input_bytes_i=4040;cu_task_output_capacity_i=16;
    cu_task_input_addr_i=64'h1c014000;cu_task_output_addr_i=64'h1c015000;
    submit();consume(0);
    for(integer i=0;i<12;i++)check(memory[2560+i/8][(i%8)*8+:8]===finite_logits[i],"finite logits");
    $display("MIXED_FINITE PASS seq=%0d cycles=%0d",seq,cycles);
  endtask

  task automatic cpu_access(input logic wr,input logic [31:0] addr,input logic [31:0] value,
      output logic [31:0] result,input logic expected_error=0);
    @(negedge clk_i);cpu_valid=1;cpu_write=wr;cpu_addr=addr;cpu_wdata=value;
    do @(posedge clk_i);while(!cpu_ready);
    if(cpu_error!==expected_error)$fatal(1,"CPU access addr=%h wr=%b data=%h err=%b expected=%b",addr,wr,value,cpu_error,expected_error);
    result=cpu_rdata;
    @(negedge clk_i);cpu_valid=0;
    @(negedge clk_i);
  endtask
  task automatic mb_write(input logic [7:0] address,input logic [31:0] value,input logic expected_error=0);
    logic [31:0] unused;
    cpu_access(1,32'h1a107800+address,value,unused,expected_error);
  endtask
  task automatic mb_read(input logic [7:0] address,output logic [31:0] value);
    cpu_access(0,32'h1a107800+address,0,value);
  endtask
  task automatic resource_command(input logic[31:0] offset,input logic[31:0] mask);
    logic[31:0] value;
    cpu_access(1,32'h1a107000+offset,mask,value);
    do cpu_access(0,32'h1a107050,0,value);while(value==1);
    check(value==0,"resource command accepted and completed");
  endtask
  task automatic submit;
    mb_write(8'h10,cu_task_input_addr_i[31:0]);mb_write(8'h14,cu_task_input_addr_i[63:32]);
    mb_write(8'h18,cu_task_output_addr_i[31:0]);mb_write(8'h1c,cu_task_output_addr_i[63:32]);
    mb_write(8'h20,cu_task_input_bytes_i);mb_write(8'h24,cu_task_output_capacity_i);
    mb_write(8'h28,cu_task_id_i);mb_write(8'h2c,cu_task_resource_mask_i);mb_write(8'h30,cu_task_flags_i);
    mb_write(8'h0c,1);
  endtask
  task automatic consume(input logic [31:0] expected);
    logic [31:0] status,err,seq,bytes;
    do begin repeat(1000)@(negedge clk_i);mb_read(8'h34,status);end while(!status[1]);
    mb_read(8'h48,err);mb_read(8'h3c,seq);mb_read(8'h44,bytes);
    check(err==expected&&bytes==16,"actual SoC mailbox final result");
    check(cu_idle_o&&adapter_dma_idle&&!adapter_dma_fault,"adapter native DMA retired without fault");
    mb_write(8'h60,seq);mb_write(8'h0c,4);
  endtask

  // CPU behavior model on coherent L2: read only published records, then
  // advance the CPU-owned consumer word. Exercise physical ring-slot wrap.
  task automatic consume_ring;
    integer slot;
    while(consumed_records<memory[18][31:0])begin
      slot=consumed_records%16;
      check(memory[512+4*slot]=={32'd1,expected_seq},"record generation and mailbox sequence");
      check(memory[513+4*slot][31:0]==100+consumed_records,"exact window-end tag");
      check(memory[513+4*slot][63:32]==(consumed_records<116?32'd1:32'd0),"startup-context flag");
      check(memory[515+4*slot][63:32]==0,"reserved record word zero");
      for(integer b=0;b<12;b++)check(memory[514+4*slot+b/8][(b%8)*8+:8]===gold_logits[consumed_records*12+b],"golden logits");
      consumed_records++;
      memory[17][31:0]=consumed_records;
    end
  endtask

  initial begin
    rst_ni='0;
    flush_i='0;
    s_axil_awaddr='0;
    s_axil_awprot='0;
    s_axil_awvalid='0;
    s_axil_wdata='0;
    s_axil_wstrb='0;
    s_axil_wvalid='0;
    s_axil_bready='0;
    s_axil_araddr='0;
    s_axil_arprot='0;
    s_axil_arvalid='0;
    s_axil_rready='0;
    m_axi_rid='0;
    m_axi_rdata='0;
    m_axi_rresp='0;
    m_axi_rlast='0;
    m_axi_rvalid='0;
    m_axi_bid='0;
    m_axi_bresp='0;
    m_axi_bvalid='0;
    cu_result_ready_i='0;
    cu_task_active_i='0;
    cu_task_valid_i='0;
    cu_task_seq_i='0;
    cu_task_id_i='0;
    cu_task_input_addr_i='0;
    cu_task_output_addr_i='0;
    cu_task_input_bytes_i='0;
    cu_task_output_capacity_i='0;
    cu_task_resource_mask_i='0;
    cu_task_flags_i='0;
    cu_task_generation_i='0;
    cu_task_audio_valid_i='0;
    cu_task_audio_desc_addr_i='0;
    cu_task_audio_desc_bytes_i='0;
    cu_abort_req_i='0;
    clk_i=0;s_axil_wstrb=15;
    for(integer i=0;i<8192;i++)memory[i]=0;
    if(!$value$plusargs("FIXTURE=%s",fixture))$fatal(1,"fixture required");
    if($value$plusargs("SAMPLES=%d",sample_count))begin end
    if($value$plusargs("MIXED=%d",mixed))begin end
    if($value$plusargs("CANCEL=%d",cancel_mode))begin end
    if($value$plusargs("SESSIONS=%d",session_count))begin end
    mempath=$sformatf("%s/pcm_fixture/pcm.mem",fixture);$readmemh(mempath,pcm_mem);
    mempath=$sformatf("%s/pcm_fixture/feature.mem",fixture);$readmemh(mempath,features);
    mempath=$sformatf("%s/pcm_fixture/logits.mem",fixture);$readmemh(mempath,gold_logits);
    repeat(5)@(negedge clk_i);rst_ni=1;
    read32(CSR_VERSION,rd32);check(rd32==ABI_VERSION,"STR1 ABI");
    load_model();
    mb_write(MB_MODE,1);
    check(!cu_backend_ready_o&&cu_backend_audio_ready_o,"STR1 starts before finite program is loaded");
    mb_read(MB_AUDIO_CAP,rd32);check((rd32&AUDIO_CAP_STREAM)!=0,"all capability layers expose STR1");
    for(integer session=0;session<session_count;session++)begin
      active_cancel_mode=(cancel_mode==5&&session!=0)?0:cancel_mode;
      early_reclaim_deadline=-1;
      feature_bytes=0;decision_count=0;consumed_records=0;first_pcm_cycle=-1;first_logit_cycle=-1;last_logit_cycle=-1;
      if(session!=0)resource_command(RM_RECLAIM,I2S_RESOURCE_MASK);
      resource_command(RM_AUTHORIZE,I2S_RESOURCE_MASK);
      resource_command(RM_OFFER,I2S_RESOURCE_MASK);
      mb_read(MB_SEQUENCE,rd32);expected_seq=rd32+1;
      for(integer i=0;i<24;i++)memory[i]=0;
      memory[0]={ABI_VERSION,DESC_MAGIC};memory[1]={32'd0,DESC_BYTES};memory[2]={PROGRAM_ID,MODEL_ID};
      memory[3]={SAMPLE_RATE,32'd1};memory[4]=0;
      memory[5]=64'h1c011000;memory[6]={32'h1c010080,32'd16};memory[7]={32'(sample_count),32'd0};
      memory[16]={expected_seq,32'd1};memory[17]=0;
      mb_write(MB_INPUT_LO,0);mb_write(MB_INPUT_HI,0);mb_write(MB_OUTPUT_LO,0);mb_write(MB_OUTPUT_HI,0);
      mb_write(MB_INPUT_BYTES,0);mb_write(MB_OUTPUT_CAPACITY,0);mb_write(MB_TASK_ID,32+session);
      mb_write(MB_RESOURCE_MASK,I2S_RESOURCE_MASK);mb_write(MB_FLAGS,TASK_FLAG_STREAM);
      mb_write(MB_AUDIO_MODE,1);mb_write(MB_AUDIO_DESC_LO,32'h1c010000);mb_write(MB_AUDIO_DESC_HI,0);mb_write(MB_AUDIO_DESC_BYTES,DESC_BYTES);
      cancellation_sent=0;
      if(active_cancel_mode==5)begin
        // Backpressure the production CU bridge before the first CLAIM. Both
        // presented AXI channels must stay intact while CPU RECLAIM wins.
        force u_plane.i_bridge.s_awready_o=1'b0;
        force u_plane.i_bridge.s_wready_o=1'b0;
      end
      mb_write(MB_COMMAND,MB_CMD_START);started_cycle=cycles;
      mb_read(MB_SEQUENCE,rd32);check(rd32==expected_seq,"preinitialized task sequence matches accepted START");
      write32(12'h824,32'hdeadbeef,2); // Active-task model writes rejected at NPU CSR.
      if(active_cancel_mode==5)begin
        wait(soc_ctrl.aw_valid&&soc_ctrl.aw_addr==32'h1a107080&&soc_ctrl.w_valid);
        check(!owners[4]&&reserved_mask[4],"held CLAIM is still unowned and reserved");
        cancellation_sent=1;stop_cycle=cycles;
        cpu_access(1,32'h1a107048,I2S_RESOURCE_MASK,rd32);
        check(manager_reclaim&&freeze_mask[4]&&!owners[4],"early CPU reclaim precedes CLAIM acceptance");
        release u_plane.i_bridge.s_awready_o;
        release u_plane.i_bridge.s_wready_o;
        early_reclaim_deadline=cycles+10000;
      end
      do begin
        repeat(500)@(negedge clk_i);
        consume_ring();
        if(active_cancel_mode!=0&&!cancellation_sent&&
           ((active_cancel_mode==6&&u_dut.i_npu.stream_samples>=600&&active_arithmetic)||
            (active_cancel_mode!=6&&u_dut.i_npu.stream_samples>=300)))begin
          cancellation_sent=1;stop_cycle=cycles;
          if(active_cancel_mode==6)begin
            check(active_arithmetic&&feature_bytes>=40,"reclaim interrupts actual FE/core arithmetic after accepted features");
            $display("ACTIVE_RECLAIM_TRIGGER samples=%0d features=%0d fe_state=%0d fe_op=%0d window_busy=%b fft_busy=%b power_busy=%b log_busy=%b core_phase=%0d fabric_busy=%b",
              u_dut.i_npu.stream_samples,feature_bytes,
              u_dut.i_npu.u_session.u_frontend.u_fe.state_q,u_dut.i_npu.u_session.u_frontend.u_fe.opcode_q,
              u_dut.i_npu.u_session.u_frontend.u_fe.wbusy,u_dut.i_npu.u_session.u_frontend.u_fe.fbusy,
              u_dut.i_npu.u_session.u_frontend.u_fe.pbusy,u_dut.i_npu.u_session.u_frontend.u_fe.lbusy,
              u_dut.i_npu.backend_phase_i,u_dut.i_npu.u_core.fabric_busy);
          end
          case(active_cancel_mode)
            1: mb_write(MB_COMMAND,MB_CMD_ABORT);
            2,6: begin cpu_access(1,32'h1a107048,I2S_RESOURCE_MASK,rd32);end
            3: memory[17][63:32]=1; // CPU-owned graceful STOP word, no CSR access.
            4: external_quiesce=1;
          endcase
        end
        mb_read(MB_STATUS,rd32);
      end while(!rd32[1]);
      mb_read(MB_COMPLETE_ERROR,rd32);
      check(rd32==((active_cancel_mode==1||active_cancel_mode==2||active_cancel_mode==4||active_cancel_mode==5||active_cancel_mode==6)?MB_ERR_ABORTED:0),"one final session error");
      mb_read(MB_COMPLETE_BYTES,rd32);check(rd32==0,"STR1 mailbox bytes zero");
      check(cu_idle_o&&adapter_dma_idle&&control_idle&&guard_idle,"all transactions retired before mailbox result");
      check(grant==0&&freeze_mask==0&&fault_mask==0&&!cu_soc_fault_i,"resource ownership released without isolation fault");
      if(active_cancel_mode==2||active_cancel_mode==5||active_cancel_mode==6)check(cpu_owners[4],"CPU reclaim completed after backend ACK");
      check(memory[18][63:32]==((active_cancel_mode==1||active_cancel_mode==2||active_cancel_mode==4||active_cancel_mode==5||active_cancel_mode==6)?STATUS_ABORTED:STATUS_STOPPED),"terminal status class");
      check(memory[21][63:32]==((active_cancel_mode==1||active_cancel_mode==2||active_cancel_mode==4||active_cancel_mode==5||active_cancel_mode==6)?ERR_ABORTED:0),"terminal first cause");
      check({memory[21][31:0],memory[20][63:32]}==source_count,"frozen source count equals retired slots");
      check(source_count==serial_words,"every source slot crossed FIFO exactly once");
      check(memory[20][31:0]==0,"sample high count");
      if(active_cancel_mode==0)check(memory[19][31:0]==sample_count,"exact PCM sample limit");
      else if(active_cancel_mode==5)check(memory[19][31:0]==0&&source_count==0&&feature_bytes==0,"early reclaim starts no audio or computation");
      else if(active_cancel_mode==6)check(cancellation_sent&&memory[19][31:0]>=600&&memory[19][31:0]<sample_count,"active arithmetic reclaim completed within sample bound");
      else check(memory[19][31:0]>=300&&memory[19][31:0]<sample_count,"explicit stop bounded selected samples");
      decision_count=memory[18][31:0];
      consume_ring();
      check(consumed_records==decision_count,"all published records consumed exactly once");
      if(active_cancel_mode==0)begin
        expected_frames=sample_count<257?0:((sample_count-224)/160+1);
        check(feature_bytes==40*expected_frames,"no missing or duplicate FE frames");
        check(decision_count==(expected_frames>100?expected_frames-100:0),"exact sliding-window decision count");
      end
      if(active_cancel_mode==4)begin check(total_quiesce_ack,"external quiesce releases ownership and acknowledges");external_quiesce=0;repeat(4)@(negedge clk_i);end
      mb_write(MB_ACK_SEQUENCE,expected_seq);mb_write(MB_COMMAND,MB_CMD_ACK);
      $display("SESSION PASS index=%0d cancel=%0d samples=%0d slots=%0d features=%0d records=%0d first_pcm_cycle=%0d first_logit_cycle=%0d stop_to_completion=%0d",session,active_cancel_mode,memory[19][31:0],source_count,feature_bytes,decision_count,first_pcm_cycle,first_logit_cycle,cancellation_sent?cycles-stop_cycle:0);
    end
    if(mixed!=0)begin finite_job(101);finite_job(102);end
    $display("soc_str1_system_tb PASS sessions=%0d samples=%0d cancel=%0d feature_bytes=%0d decisions=%0d checks=%0d cycles=%0d",session_count,sample_count,cancel_mode,feature_bytes,decision_count,checks,cycles);$finish;

  end
  always @(posedge clk_i)if(rst_ni&&early_reclaim_deadline>=0&&
      cycles>early_reclaim_deadline&&mb_task_active_o)
    $fatal(1,"early reclaim did not drain: resource_step=%0d manager=%0d owned=%h freeze=%h fault=%b",
      u_dut.i_npu.u_session.u_resource.step_q,u_plane.i_resource_mgr.state_current,owners,freeze_mask,cu_soc_fault_i);
  initial begin
    #1; repeat(sample_count*1563*session_count+(mixed!=0?12000000:2000000))@(posedge clk_i);
    $fatal(1,"watchdog task=%d session=%d resource=%d fe=%d core=%d slots=%d count=%d sample=%d err=%h cpuvalid=%b cpuready=%b cpuguard=%d manager=%d",u_dut.i_npu.task_state_q,u_dut.i_npu.u_session.state_q,u_dut.i_npu.u_session.u_resource.step_q,u_dut.i_npu.u_session.fe_phase,u_dut.i_npu.backend_phase_i,u_dut.i_npu.u_session.fmt_slots,source_count,u_dut.i_npu.stream_samples,u_dut.i_npu.stream_error,cpu_valid,cpu_ready,u_plane.i_cpu_guard.state_current,u_plane.i_resource_mgr.state_current);
  end
endmodule
