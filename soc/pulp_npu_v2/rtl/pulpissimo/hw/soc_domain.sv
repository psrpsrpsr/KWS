//-----------------------------------------------------------------------------
// Title         : soc_domain
//-----------------------------------------------------------------------------
// File          : soc_domain.sv
// Author        : Manuel Eggimann  <meggimann@iis.ee.ethz.ch>
// Created       : 19.04.2022
//-----------------------------------------------------------------------------
// Description :
//
// PULP SoC Wrapper for PULPissimo. Since `pulp_soc` is shared between the
// single-core SoC variant PULPissimo and the multi-core pulp-open we need a
// pulpissimo specific wrapper that ties of uneccesarry signals and exposes only
// the signals required for pulpissimo.
//
//-----------------------------------------------------------------------------
// Copyright (C) 2022 ETH Zurich, University of Bologna
// Copyright and related rights are licensed under the Solderpad Hardware
// License, Version 0.51 (the "License"); you may not use this file except in
// compliance with the License. You may obtain a copy of the License at
// http://solderpad.org/licenses/SHL-0.51. Unless required by applicable law
// or agreed to in writing, software, hardware and materials distributed under
// this License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR
// CONDITIONS OF ANY KIND, either express or implied. See the License for the
// specific language governing permissions and limitations under the License.
// SPDX-License-Identifier: SHL-0.51
//-----------------------------------------------------------------------------

`include "pulp_soc_defines.sv"

module soc_domain #(
// SOC_CHANGE BEGIN F030_B001 | source lines 31-33 | annotated lines 33-35 | base insertion anchor after line 30
// SOC_CHANGE NOTE F030_B001 | Pass autonomy parameters, optional pad interfaces and quiesce signals through the domain wrapper.
  parameter bit NPU_CU_ENABLE = 1'b0,
  parameter bit NPU_AUDIO_TASK_ENABLE = 1'b0,
  parameter bit NPU_I2S_STREAM_ENABLE = 1'b0,
  parameter int unsigned NPU_RECLAIM_TIMEOUT_CYCLES = 65535,
// SOC_CHANGE END F030_B001 | annotated lines 33-35
    parameter CORE_TYPE            = 0,
    parameter USE_XPULP            = 1,
    parameter USE_FPU              = 1,
    parameter USE_ZFINX            = 1,
    parameter USE_HWPE             = 1,
    parameter SIM_STDOUT           = 1,
    localparam NGPIO = gpio_reg_pkg::GPIOCount // Have a look at the README in
                                               // the GPIO repo in order to
                                               // change the number of GPIOs.
)(
    // Clock and reset signals
    input logic                 slow_clk_i,
    input logic                 slow_clk_rstn_synced_i,
    input logic                 soc_clk_i,
    input logic                 soc_rstn_synced_i,
    input logic                 per_clk_i,
    input logic                 per_rstn_synced_i,

    // DFT signals
    input logic                 dft_test_mode_i,
    input logic                 dft_cg_enable_i,
    // Boot mode selection (check bootcode repo for documentation what bootmodes
    // are available and how they are mapped)
    input logic [1:0]           bootsel_i,

    // Timer PWM output signals (4 channels per timer)
    output logic [3:0]          timer_ch0_o,
    output logic [3:0]          timer_ch1_o,
    output logic [3:0]          timer_ch2_o,
    output logic [3:0]          timer_ch3_o,

    // GPIO
    input logic [NGPIO-1:0]     gpio_i,
    output logic [NGPIO-1:0]    gpio_o,
    output logic [NGPIO-1:0]    gpio_tx_en_o,

    // uDMA Peripherals
    // UART
    output                      uart_pkg::uart_to_pad_t [udma_cfg_pkg::N_UART-1:0] uart_to_pad_o,
    input                       uart_pkg::pad_to_uart_t [udma_cfg_pkg::N_UART-1:0] pad_to_uart_i,
    // I2C
// SOC_CHANGE BEGIN F030_B002 | source lines 75-82 | annotated lines 80-87 | base lines 72-79
// SOC_CHANGE NOTE F030_B002 | Pass autonomy parameters, optional pad interfaces and quiesce signals through the domain wrapper.
    output                      i2c_pkg::i2c_to_pad_t [udma_cfg_pkg::N_I2C_PAD-1:0] i2c_to_pad_o,
    input                       i2c_pkg::pad_to_i2c_t [udma_cfg_pkg::N_I2C_PAD-1:0] pad_to_i2c_i,
    // SDIO
    output                      sdio_pkg::sdio_to_pad_t [udma_cfg_pkg::N_SDIO-1:0] sdio_to_pad_o,
    input                       sdio_pkg::pad_to_sdio_t [udma_cfg_pkg::N_SDIO-1:0] pad_to_sdio_i,
    // I2S
    output                      i2s_pkg::i2s_to_pad_t [udma_cfg_pkg::N_I2S_PAD-1:0] i2s_to_pad_o,
    input                       i2s_pkg::pad_to_i2s_t [udma_cfg_pkg::N_I2S_PAD-1:0] pad_to_i2s_i,
// SOC_CHANGE END F030_B002 | annotated lines 80-87
    // QSPI
    output                      qspi_pkg::qspi_to_pad_t [udma_cfg_pkg::N_QSPIM-1:0] qspi_to_pad_o,
    input                       qspi_pkg::pad_to_qspi_t [udma_cfg_pkg::N_QSPIM-1:0] pad_to_qspi_i,
    // CPI
    input                       cpi_pkg::pad_to_cpi_t [udma_cfg_pkg::N_CPI-1:0] pad_to_cpi_i,
    // HYPER
    output                      hyper_pkg::hyper_to_pad_t [udma_cfg_pkg::N_HYPER-1:0] hyper_to_pad_o,
    input                       hyper_pkg::pad_to_hyper_t [udma_cfg_pkg::N_HYPER-1:0] pad_to_hyper_i,
    // fll bypass bit in legacy pulp JTAG TAP. Can be used to control FLL
    // bypassing via JTAG instead of dedicated pad
    output logic                jtag_tap_bypass_fll_clk_o,
    // APB port to control various aspects of PULPissimo which are platform
    // dependent (e.g. pad multiplexer, clock generation etc.). Check
    // soc_mem_map.svh for the global address space region which is mapped to
    // this port.
    APB.Master                  apb_chip_ctrl_master,

    // JTAG signals (connets to risc-v debug unit legacy pulp debug TAP)
    input logic                 jtag_tck_i,
    input logic                 jtag_trst_ni,
    input logic                 jtag_tms_i,
    input logic                 jtag_tdi_i,
    output logic                jtag_tdo_o, // NPU 接入修改：追加端口，原末项增加逗号。

    // NPU 接入修改 BEGIN：透传 Macro-CIM、状态及 trace，不映射到现有 PAD。
    // 响应输入必须由实际 Macro-CIM/模型驱动，接口与 SoC 时钟及复位同域。
// SOC_CHANGE BEGIN F030_B003 | source lines 109-113 | annotated lines 117-121 | base insertion anchor after line 105
// SOC_CHANGE NOTE F030_B003 | Pass autonomy parameters, optional pad interfaces and quiesce signals through the domain wrapper.

  // CU and I2S endpoints are internal to the NPU top.

  input logic  npu_quiesce_req_i,
  output logic  npu_quiesce_ack_o,
// SOC_CHANGE END F030_B003 | annotated lines 117-121
    output logic npu_irq_o,
    output logic npu_busy_o,
    output logic [3:0] npu_phase_o,
    output logic npu_trace_exec_write_valid_o,
    output abi2_runtime_pkg::abi2_desc_index_t npu_trace_descriptor_index_o,
    output kws_npu_abi2_pkg::abi2_buffer_e npu_trace_buffer_o,
    output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0] npu_trace_lane_valid_o,
    output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][12:0] npu_trace_addr_o,
    output logic [kws_npu_abi2_pkg::SPAD_BANK_COUNT-1:0][7:0] npu_trace_data_o,
    output logic npu_macro_cim_en_o,
    output logic [kws_macro_profile_pkg::COMPUTE_ROW_W-1:0] npu_macro_cim_row_addr_o,
    output logic [kws_macro_profile_pkg::XIN_WIDTH-1:0] npu_macro_xin_o,
    output logic npu_macro_wsignd_cfg_o,
    output logic [7:0] npu_macro_reuse_count_cfg_o,
    input logic npu_macro_compute_ready_i,
    input logic [kws_macro_profile_pkg::ACC_OUT_WIDTH-1:0] npu_macro_acc_out_i,
    input logic npu_macro_acc_valid_i,
    output logic npu_macro_global_rw_en_o,
    output logic npu_macro_global_rw_mode_o,
    output logic [kws_macro_profile_pkg::GLOBAL_ADDR_W-1:0] npu_macro_global_row_addr_o,
    output logic [kws_macro_profile_pkg::GLOBAL_DATA_W-1:0] npu_macro_global_wdata_o,
    output logic [kws_macro_profile_pkg::GLOBAL_BWEN_W-1:0] npu_macro_global_bwen_o,
    input logic npu_macro_global_ready_i,
    input logic npu_macro_global_done_i,
    input logic npu_macro_err_valid_i,
    input logic [3:0] npu_macro_err_code_i
    // NPU 接入修改 END
);

    pulp_soc #(
// SOC_CHANGE BEGIN F030_B004 | source lines 144-146 | annotated lines 155-157 | base insertion anchor after line 135
// SOC_CHANGE NOTE F030_B004 | Pass autonomy parameters, optional pad interfaces and quiesce signals through the domain wrapper.
    .NPU_CU_ENABLE(NPU_CU_ENABLE),
    .NPU_RECLAIM_TIMEOUT_CYCLES(NPU_RECLAIM_TIMEOUT_CYCLES),
    .NPU_I2S_STREAM_ENABLE(NPU_I2S_STREAM_ENABLE),
    .NPU_AUDIO_TASK_ENABLE(NPU_AUDIO_TASK_ENABLE),
// SOC_CHANGE END F030_B004 | annotated lines 155-157
      .CORE_TYPE           ( CORE_TYPE  ),
      .USE_XPULP           ( USE_XPULP  ),
      .USE_FPU             ( USE_FPU    ),
      .USE_HWPE            ( USE_HWPE   ),
      .SIM_STDOUT          ( SIM_STDOUT ),
      .USE_ZFINX           ( USE_ZFINX  ),
      // We don't really care about the following parameter since they are only
      // relevant if you were to attach a cluster to the SoC
      .AXI_ADDR_WIDTH      ( 32         ),
      .AXI_DATA_IN_WIDTH   ( 64         ),
      .AXI_DATA_OUT_WIDTH  ( 32         ),
      .AXI_ID_IN_WIDTH     ( 6          ),
      .AXI_USER_WIDTH      ( 6          ),
      .CDC_FIFOS_LOG_DEPTH ( 3          ),
      .EVNT_WIDTH          ( 8          ),
      .NB_CORES            ( 8          )
    ) i_pulp_soc (
      .slow_clk_i,
      .slow_clk_rstn_synced_i,
      .soc_clk_i,
      .soc_rstn_synced_i,
      .per_clk_i,
      .per_rstn_synced_i,
      .soc_cluster_cdc_rst_ni(soc_rstn_synced_i), // There is no cluster in
                                // PULPissimo, therefore we are allowed to use
                                // the same reset for the CDCs and the
                                // soc_domain itself. DON'T DO THIS IF YOU
                                // ATTACH SOMETHING TO THE ASYNC CLUSTER PORT! 
      .dft_test_mode_i,
      .dft_cg_enable_i,
      .bootsel_i,
      // Start booting from bootrom immediately
      // after reset
      .fc_fetch_en_valid_i(1'b1),
      .fc_fetch_en_i(1'b1),
      .cluster_rstn_req_o          (    ), // PULPissimo doesn't have a cluster
      .async_data_slave_aw_wptr_i  ( '0 ), // PULPissimo doesn't have a cluster
      .async_data_slave_aw_data_i  ( '0 ), // PULPissimo doesn't have a cluster
      .async_data_slave_aw_rptr_o  (    ), // PULPissimo doesn't have a cluster
      .async_data_slave_ar_wptr_i  ( '0 ), // PULPissimo doesn't have a cluster
      .async_data_slave_ar_data_i  ( '0 ), // PULPissimo doesn't have a cluster
      .async_data_slave_ar_rptr_o  (    ), // PULPissimo doesn't have a cluster
      .async_data_slave_w_wptr_i   ( '0 ), // PULPissimo doesn't have a cluster
      .async_data_slave_w_data_i   ( '0 ), // PULPissimo doesn't have a cluster
      .async_data_slave_w_rptr_o   (    ), // PULPissimo doesn't have a cluster
      .async_data_slave_r_wptr_o   (    ), // PULPissimo doesn't have a cluster
      .async_data_slave_r_data_o   (    ), // PULPissimo doesn't have a cluster
      .async_data_slave_r_rptr_i   ( '0 ), // PULPissimo doesn't have a cluster
      .async_data_slave_b_wptr_o   (    ), // PULPissimo doesn't have a cluster
      .async_data_slave_b_data_o   (    ), // PULPissimo doesn't have a cluster
      .async_data_slave_b_rptr_i   ( '0 ), // PULPissimo doesn't have a cluster
      .async_data_master_aw_wptr_o (    ), // PULPissimo doesn't have a cluster
      .async_data_master_aw_data_o (    ), // PULPissimo doesn't have a cluster
      .async_data_master_aw_rptr_i ( '0 ), // PULPissimo doesn't have a cluster
      .async_data_master_ar_wptr_o (    ), // PULPissimo doesn't have a cluster
      .async_data_master_ar_data_o (    ), // PULPissimo doesn't have a cluster
      .async_data_master_ar_rptr_i ( '0 ), // PULPissimo doesn't have a cluster
      .async_data_master_w_wptr_o  (    ), // PULPissimo doesn't have a cluster
      .async_data_master_w_data_o  (    ), // PULPissimo doesn't have a cluster
      .async_data_master_w_rptr_i  ( '0 ), // PULPissimo doesn't have a cluster
      .async_data_master_r_wptr_i  ( '0 ), // PULPissimo doesn't have a cluster
      .async_data_master_r_data_i  ( '0 ), // PULPissimo doesn't have a cluster
      .async_data_master_r_rptr_o  (    ), // PULPissimo doesn't have a cluster
      .async_data_master_b_wptr_i  ( '0 ), // PULPissimo doesn't have a cluster
      .async_data_master_b_data_i  ( '0 ), // PULPissimo doesn't have a cluster
      .async_data_master_b_rptr_o  (    ), // PULPissimo doesn't have a cluster
      .async_cluster_events_wptr_o (    ), // PULPissimo doesn't have a cluster
      .async_cluster_events_rptr_i ( '0 ), // PULPissimo doesn't have a cluster
      .async_cluster_events_data_o (    ), // PULPissimo doesn't have a cluster
      .cluster_busy_i              ( '0 ), // PULPissimo doesn't have a cluster
      .dma_pe_evt_ack_o            (    ), // PULPissimo doesn't have a cluster
      .dma_pe_evt_valid_i          ( '0 ), // PULPissimo doesn't have a cluster
      .dma_pe_irq_ack_o            (    ), // PULPissimo doesn't have a cluster
      .dma_pe_irq_valid_i          ( '0 ), // PULPissimo doesn't have a cluster
      .pf_evt_ack_o                (    ), // PULPissimo doesn't have a cluster
      .pf_evt_valid_i              ( '0 ), // PULPissimo doesn't have a cluster
      .timer_ch0_o,
      .timer_ch1_o,
      .timer_ch2_o,
      .timer_ch3_o,
      .uart_to_pad_o,
      .pad_to_uart_i,
      .i2c_to_pad_o,
      .pad_to_i2c_i,
      .sdio_to_pad_o,
      .pad_to_sdio_i,
      .i2s_to_pad_o,
      .pad_to_i2s_i,
      .qspi_to_pad_o,
      .pad_to_qspi_i,
      .pad_to_cpi_i,
      .hyper_to_pad_o,
      .pad_to_hyper_i,
      .gpio_i,
      .gpio_o,
      .gpio_tx_en_o,
      .jtag_tap_bypass_fll_clk_o,
      .apb_chip_ctrl_master_paddr_o   ( apb_chip_ctrl_master.paddr   ),
      .apb_chip_ctrl_master_pprot_o   ( apb_chip_ctrl_master.pprot   ),
      .apb_chip_ctrl_master_psel_o    ( apb_chip_ctrl_master.psel    ),
      .apb_chip_ctrl_master_penable_o ( apb_chip_ctrl_master.penable ),
      .apb_chip_ctrl_master_pwrite_o  ( apb_chip_ctrl_master.pwrite  ),
      .apb_chip_ctrl_master_pwdata_o  ( apb_chip_ctrl_master.pwdata  ),
      .apb_chip_ctrl_master_pstrb_o   ( apb_chip_ctrl_master.pstrb   ),
      .apb_chip_ctrl_master_prdata_i  ( apb_chip_ctrl_master.prdata  ),
      .apb_chip_ctrl_master_pready_i  ( apb_chip_ctrl_master.pready  ),
      .apb_chip_ctrl_master_pslverr_i ( apb_chip_ctrl_master.pslverr ),
      .jtag_tck_i,
      .jtag_trst_ni,
      .jtag_tms_i,
      .jtag_tdi_i,
      .jtag_tdo_o,
      .cluster_dbg_irq_valid_o (), // PULPissimo doesn't have a cluster // NPU 接入修改：原末项增加逗号。
      // NPU 接入修改 BEGIN：与下层同名端口逐一连接，不作常量绑接。
// SOC_CHANGE BEGIN F030_B005 | source lines 261-264 | annotated lines 275-278 | base lines 250-250
// SOC_CHANGE NOTE F030_B005 | Pass autonomy parameters, optional pad interfaces and quiesce signals through the domain wrapper.

    .npu_quiesce_req_i(npu_quiesce_req_i),
    .npu_quiesce_ack_o(npu_quiesce_ack_o),
    .npu_irq_o(npu_irq_o),
// SOC_CHANGE END F030_B005 | annotated lines 275-278
      .npu_busy_o(npu_busy_o),
      .npu_phase_o(npu_phase_o),
      .npu_trace_exec_write_valid_o(npu_trace_exec_write_valid_o),
      .npu_trace_descriptor_index_o(npu_trace_descriptor_index_o),
      .npu_trace_buffer_o(npu_trace_buffer_o),
      .npu_trace_lane_valid_o(npu_trace_lane_valid_o),
      .npu_trace_addr_o(npu_trace_addr_o),
      .npu_trace_data_o(npu_trace_data_o),
      .npu_macro_cim_en_o(npu_macro_cim_en_o),
      .npu_macro_cim_row_addr_o(npu_macro_cim_row_addr_o),
      .npu_macro_xin_o(npu_macro_xin_o),
      .npu_macro_wsignd_cfg_o(npu_macro_wsignd_cfg_o),
      .npu_macro_reuse_count_cfg_o(npu_macro_reuse_count_cfg_o),
      .npu_macro_compute_ready_i(npu_macro_compute_ready_i),
      .npu_macro_acc_out_i(npu_macro_acc_out_i),
      .npu_macro_acc_valid_i(npu_macro_acc_valid_i),
      .npu_macro_global_rw_en_o(npu_macro_global_rw_en_o),
      .npu_macro_global_rw_mode_o(npu_macro_global_rw_mode_o),
      .npu_macro_global_row_addr_o(npu_macro_global_row_addr_o),
      .npu_macro_global_wdata_o(npu_macro_global_wdata_o),
      .npu_macro_global_bwen_o(npu_macro_global_bwen_o),
      .npu_macro_global_ready_i(npu_macro_global_ready_i),
      .npu_macro_global_done_i(npu_macro_global_done_i),
      .npu_macro_err_valid_i(npu_macro_err_valid_i),
      .npu_macro_err_code_i(npu_macro_err_code_i)
      // NPU 接入修改 END
    );

endmodule
