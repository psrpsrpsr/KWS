`timescale 1ns/1ps
`include "tb/v1/models/abi2_cim_macro_model.sv"
module kws_soc_boundary_tb;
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

  logic [31:0] grant=0;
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
  assign cu_awaddr_o=soc_ctrl.aw_addr;
  assign cu_awvalid_o=soc_ctrl.aw_valid;
  assign soc_ctrl.aw_ready=cu_awready_i;
  assign cu_wdata_o=soc_ctrl.w_data;
  assign cu_wstrb_o=soc_ctrl.w_strb;
  assign cu_wvalid_o=soc_ctrl.w_valid;
  assign soc_ctrl.w_ready=cu_wready_i;
  assign soc_ctrl.b_resp=cu_bresp_i;
  assign soc_ctrl.b_valid=cu_bvalid_i;
  assign cu_bready_o=soc_ctrl.b_ready;
  assign cu_araddr_o=soc_ctrl.ar_addr;
  assign cu_arvalid_o=soc_ctrl.ar_valid;
  assign soc_ctrl.ar_ready=cu_arready_i;
  assign soc_ctrl.r_data=cu_rdata_i;
  assign soc_ctrl.r_resp=cu_rresp_i;
  assign soc_ctrl.r_valid=cu_rvalid_i;
  assign cu_rready_o=soc_ctrl.r_ready;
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
    .reclaim_req_i(1'b0),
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
  soc_task_mailbox #(.NPU_AUDIO_TASK_ENABLE(1)) u_mailbox(
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .cfg_valid_i(mb_cfg_valid),
    .cfg_write_i(mb_cfg_write),
    .cfg_addr_i(mb_cfg_addr),
    .cfg_wdata_i(mb_cfg_data),
    .cfg_be_i(4'hf),
    .cfg_ready_o(mb_cfg_ready),
    .cfg_rdata_o(mb_cfg_read),
    .cfg_error_o(mb_cfg_error),
    .supported_resources_i(16'h10),
    .offered_resources_i(16'h10),
    .drain_done_i(cu_idle_o&&adapter_dma_idle),
    .resources_released_i(grant==0),
    .external_fault_i(adapter_dma_fault),
    .external_fault_addr_i(adapter_dma_fault_addr),
    .quiesce_req_i(cu_quiesce_req_i),
    .backend_ready_i(cu_backend_ready_o),
    .backend_cap_i(cu_backend_cap_o),
    .backend_audio_ready_i(cu_backend_audio_ready_o),
    .backend_audio_cap_i(cu_backend_audio_cap_o),
    .model_generation_i(cu_model_generation_o),
    .quiesce_ack_o(),
    .task_active_o(mb_task_active_o),
    .config_protect_o(),
    .irq_o(),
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


  always #5 clk_i=~clk_i;
  always #7 i2s_clk_i=~i2s_clk_i;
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
  integer source_count=0,claim_count=0,release_count=0;
  logic [31:0] rd32;
  assign m_axi_awready=rst_ni&&!aw_active&&!m_axi_bvalid&&delay_b==0&&cycles%3==0;
  assign m_axi_wready=rst_ni&&aw_active&&cycles%5!=0;
  assign m_axi_arready=rst_ni&&!ar_active&&!m_axi_rvalid&&cycles%4==0;
  assign cu_awready_i=rst_ni&&!cu_aw_seen&&!cu_bvalid_i&&cycles%3==0;
  assign cu_wready_i=rst_ni&&!cu_w_seen&&!cu_bvalid_i&&cycles%5==0;
  assign cu_arready_i=rst_ni&&!cu_rvalid_i&&cycles%4==0;
  always @(posedge clk_i) if(rst_ni)begin
    cycles<=cycles+1;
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
    if(cu_awvalid_o&&cu_awready_i)begin cu_aw_seen<=1;cu_addr_q<=cu_awaddr_o;end
    if(cu_wvalid_o&&cu_wready_i)begin cu_w_seen<=1;cu_data_q<=cu_wdata_o;end
    if(cu_aw_seen&&cu_w_seen&&!cu_bvalid_i)begin
      cu_aw_seen<=0;cu_w_seen<=0;cu_bvalid_i<=1;
      case(cu_addr_q)
        32'h1a107080:begin if(cu_data_q!=16||grant!=0)$fatal(1,"CLAIM");grant<=16;manager_seq<=manager_seq+1;claim_count<=claim_count+1;end
        32'h1a107084:begin if(i2s_active_i||event_mask!=0)$fatal(1,"RELEASE before drain");grant<=0;release_count<=release_count+1;end
        32'h1a107200:event_index<=cu_data_q;
        32'h1a107208:begin
          if(event_index<12||event_index>15)$fatal(1,"event ID");
          if(cu_data_q==1)event_mask[event_index-12]<=1;
          else if(cu_data_q==2)event_mask[event_index-12]<=0;
          else $fatal(1,"event command");
        end
        32'h1a102254: $fatal(1,"write read-only status");
        32'h1a102250:begin source_run<=1;source_stop<=0;source_seq<=source_seq+1;i2s_active_i<=1;end
        32'h1a102248:source_stop<=1;
        default:begin end
      endcase
    end
    if(cu_bvalid_i&&cu_bready_o)cu_bvalid_i<=0;
    if(cu_arvalid_o&&cu_arready_i)begin
      cu_rvalid_i<=1;cu_rdata_i<=0;
      case(cu_araddr_o)
        32'h1a107090:cu_rdata_i<=manager_seq;
        32'h1a107088:cu_rdata_i<=grant;
        32'h1a10708c,32'h1a10720c:cu_rdata_i<=0;
        32'h1a107204:cu_rdata_i<=32'h400|(event_mask[event_index-12]?32'h200:0);
        32'h1a102254:cu_rdata_i<={31'b0,i2s_active_i};
        32'h1a102258:cu_rdata_i<=source_count;
        32'h1a102260:cu_rdata_i<=0;
        32'h1a10225c:cu_rdata_i<=source_seq;
        default:$fatal(1,"unexpected CU read %h",cu_araddr_o);
      endcase
    end
    if(cu_rvalid_i&&cu_rready_o)cu_rvalid_i<=0;
    if(source_stop&&source_finished)i2s_active_i<=0;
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

  task automatic mb_write(input logic [7:0] address,input logic [31:0] value,input logic expected_error=0);
    @(negedge clk_i);mb_cfg_valid=1;mb_cfg_write=1;mb_cfg_addr=address;mb_cfg_data=value;
    @(posedge clk_i);if(mb_cfg_error!==expected_error)$fatal(1,"mailbox write %h expected error=%d got=%b",address,expected_error,mb_cfg_error);
    @(negedge clk_i);mb_cfg_valid=0;
  endtask
  task automatic mb_read(input logic [7:0] address,output logic [31:0] value);
    @(negedge clk_i);mb_cfg_valid=1;mb_cfg_write=0;mb_cfg_addr=address;
    @(posedge clk_i);if(mb_cfg_error)$fatal(1,"mailbox read %h",address);value=mb_cfg_read;
    @(negedge clk_i);mb_cfg_valid=0;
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
    do mb_read(8'h34,status);while(!status[1]);
    mb_read(8'h48,err);mb_read(8'h3c,seq);mb_read(8'h44,bytes);
    check(err==expected&&bytes==16,"actual SoC mailbox final result");
    check(cu_idle_o&&adapter_dma_idle&&!adapter_dma_fault,"adapter native DMA retired without fault");
    mb_write(8'h60,seq);mb_write(8'h0c,4);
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
    cu_bresp_i='0;
    cu_bvalid_i='0;
    cu_rdata_i='0;
    cu_rresp_i='0;
    cu_rvalid_i='0;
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
    cu_evt_valid_i='0;
    cu_evt_id_i='0;
    cu_quiesce_req_i='0;
    cu_abort_req_i='0;
    cu_soc_fault_i='0;
    i2s_data_i='0;
    i2s_channel_i='0;
    i2s_seq_i='0;
    i2s_valid_i='0;
    i2s_active_i='0;
    i2s_fault_i='0;
    clk_i=0;i2s_clk_i=0;s_axil_wstrb=15;
    for(integer i=0;i<8192;i++)memory[i]=0;
    if(!$value$plusargs("FIXTURE=%s",fixture))$fatal(1,"fixture required");
    if($value$plusargs("SAMPLES=%d",sample_count))begin end
    if($value$plusargs("MIXED=%d",mixed))begin end
    mempath=$sformatf("%s/pcm_fixture/pcm.mem",fixture);$readmemh(mempath,pcm_mem);
    mempath=$sformatf("%s/pcm_fixture/feature.mem",fixture);$readmemh(mempath,features);
    mempath=$sformatf("%s/pcm_fixture/logits.mem",fixture);$readmemh(mempath,gold_logits);
    repeat(5)@(negedge clk_i);rst_ni=1;
    read32(CSR_VERSION,rd32);check(rd32==ABI_VERSION,"STR1 ABI");
    load_model();
    mb_write(8'h08,1);
    finite_job(101);finite_job(102);
    // Malformed STREAM remains rejected; complete STR1 runs in soc_str1_system_tb.
    mb_write(8'h30,TASK_FLAG_STREAM);mb_write(8'h20,0);mb_write(8'h24,0);
    mb_write(8'h0c,1,1);mb_read(8'h5c,rd32);check(rd32[31:16]==6,"STR1 requires audio-mode descriptor");
    mb_write(8'h20,4040);mb_write(8'h24,16);
    mb_write(8'h0c,1,1);mb_read(8'h5c,rd32);check(rd32[31:16]==6,"SoC rejects STREAM flag");
    check(!mb_task_active_o&&!mb_task_valid_o,"rejected stream had no dispatch");
    check(cu_backend_audio_cap_o==AUDIO_CAP_STREAM,"actual adapter preserves STREAM capability");
    $display("kws_soc_boundary_tb PASS real_mailbox_tensor_jobs=2 rejected_stream_cases=2 checks=%0d cycles=%0d",checks,cycles);$finish;

  end
  initial begin #300000000;$fatal(1,"watchdog task=%d session=%d resource=%d fe=%d core=%d slots=%d count=%d sample=%d err=%h",u_dut.i_npu.task_state_q,u_dut.i_npu.u_session.state_q,u_dut.i_npu.u_session.u_resource.step_q,u_dut.i_npu.u_session.fe_phase,u_dut.i_npu.backend_phase_i,u_dut.i_npu.u_session.fmt_slots,source_count,u_dut.i_npu.stream_samples,u_dut.i_npu.stream_error);end
endmodule
