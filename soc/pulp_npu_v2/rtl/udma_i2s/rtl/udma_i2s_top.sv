// Copyright 2018 ETH Zurich and University of Bologna.
// Copyright and related rights are licensed under the Solderpad Hardware
// License, Version 0.51 (the "License"); you may not use this file except in
// compliance with the License.  You may obtain a copy of the License at
// http://solderpad.org/licenses/SHL-0.51. Unless required by applicable law
// or agreed to in writing, software, hardware and materials distributed under
// this License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR
// CONDITIONS OF ANY KIND, either express or implied. See the License for the
// specific language governing permissions and limitations under the License.

///////////////////////////////////////////////////////////////////////////////
//
// Description: I2S 2 channels implementation
//
///////////////////////////////////////////////////////////////////////////////
//
// Authors    : Antonio Pullini (pullinia@iis.ee.ethz.ch)
//
///////////////////////////////////////////////////////////////////////////////

`define CFG_USE_CLK0         2'b00
`define CFG_USE_CLK1         2'b01
`define CFG_USE_EXTCLK_INTWS 2'b10
`define CFG_USE_EXTCLK_EXTWS 2'b11

module udma_i2s_top
#(
    parameter L2_AWIDTH_NOAL = 12,
    parameter TRANS_SIZE     = 16,
    parameter EXT_BCLK_TIMEOUT_CYCLES = 65536,
    parameter BUFFER_WIDTH   = 4
)
(
// SOC_CHANGE BEGIN F048_B001 | source lines 33-47 | annotated lines 35-49 | base insertion anchor after line 32 | historical snapshot line anchors; not current source coordinates
// SOC_CHANGE NOTE F048_B001 | Implement finite/direct RX lifecycle, configuration guards and complete-word STOP draining.
    input logic stream_available_i, stream_ready_i,
    output logic [31:0] stream_data_o, stream_seq_o,
    output logic stream_clk_o,
    output logic stream_valid_o, stream_channel_o, stream_active_o, stream_fault_o,
    input  logic                      managed_i,
    input logic [3:0] cfg_be_i,
    input logic rx_window_done_i, rx_window_error_i, rx_path_idle_i, rx_cancel_ack_i,
    input logic [31:0] rx_commit_count_i,
    output logic rx_cancel_req_o,
    output logic                      cfg_error_o,
    input  logic                      stop_req_i,
    output logic                      supported_o,
    output logic                      idle_o,
    output logic                      stop_ack_o,
    output logic                      fault_o,
// SOC_CHANGE END F048_B001 | annotated lines 35-49 | historical snapshot line anchors; not current source coordinates
    input  logic                      sys_clk_i,
    input  logic                      periph_clk_i,
    input  logic                      rstn_i,

    input  logic                      dft_test_mode_i,
    input  logic                      dft_cg_enable_i,

    input  logic                      pad_slave_sd0_i,
    input  logic                      pad_slave_sd1_i,
    input  logic                      pad_slave_sck_i,
    output logic                      pad_slave_sck_o,
    output logic                      pad_slave_sck_oe,
    input  logic                      pad_slave_ws_i,
    output logic                      pad_slave_ws_o,
    output logic                      pad_slave_ws_oe,

    output logic                      pad_master_sd0_o,
    output logic                      pad_master_sd1_o,
    input  logic                      pad_master_sck_i,
    output logic                      pad_master_sck_o,
    output logic                      pad_master_sck_oe,
    input  logic                      pad_master_ws_i,
    output logic                      pad_master_ws_o,
    output logic                      pad_master_ws_oe,

    input  logic               [31:0] cfg_data_i,
    input  logic                [4:0] cfg_addr_i,
    input  logic                      cfg_valid_i,
    input  logic                      cfg_rwn_i,
    output logic                      cfg_ready_o,
    output logic               [31:0] cfg_data_o,

    output logic [L2_AWIDTH_NOAL-1:0] cfg_rx_startaddr_o,
    output logic     [TRANS_SIZE-1:0] cfg_rx_size_o,
    output logic                      cfg_rx_continuous_o,
    output logic                      cfg_rx_en_o,
    output logic                      cfg_rx_clr_o,
    input  logic                      cfg_rx_en_i,
    input  logic                      cfg_rx_pending_i,
    input  logic [L2_AWIDTH_NOAL-1:0] cfg_rx_curr_addr_i,
    input  logic     [TRANS_SIZE-1:0] cfg_rx_bytes_left_i,

    output logic [L2_AWIDTH_NOAL-1:0] cfg_tx_startaddr_o,
    output logic     [TRANS_SIZE-1:0] cfg_tx_size_o,
    output logic                      cfg_tx_continuous_o,
    output logic                      cfg_tx_en_o,
    output logic                      cfg_tx_clr_o,
    input  logic                      cfg_tx_en_i,
    input  logic                      cfg_tx_pending_i,
    input  logic [L2_AWIDTH_NOAL-1:0] cfg_tx_curr_addr_i,
    input  logic     [TRANS_SIZE-1:0] cfg_tx_bytes_left_i,

    output logic                [1:0] data_rx_datasize_o,
    output logic               [31:0] data_rx_o,
    output logic                      data_rx_valid_o,
    input  logic                      data_rx_ready_i,

    output logic                      data_tx_req_o,
    input  logic                      data_tx_gnt_i,
    output logic                [1:0] data_tx_datasize_o,
    input  logic               [31:0] data_tx_i,
    input  logic                      data_tx_valid_i,
    output logic                      data_tx_ready_o            

);

    logic                [1:0] s_slave_mode;
// SOC_CHANGE BEGIN F048_B002 | source lines 115-119 | annotated lines 120-124 | base insertion anchor after line 99 | historical snapshot line anchors; not current source coordinates
// SOC_CHANGE NOTE F048_B002 | Implement finite/direct RX lifecycle, configuration guards and complete-word STOP draining.
    logic s_master_clk_en, s_slave_clk_en, s_pdm_clk_en;
    logic s_slave_i2s_en, s_slave_i2s_2ch, s_slave_pdm_en;
    logic s_master_i2s_en, s_master_i2s_2ch;
    logic s_i2s_pdm_clk, s_i2s_master_clk, s_i2s_master_ws;
    logic s_i2s_slave_clk, s_i2s_slave_ws, s_pdm_clk;
// SOC_CHANGE END F048_B002 | annotated lines 120-124 | historical snapshot line anchors; not current source coordinates

    logic                [1:0] s_slave_i2s_mode;
    logic                      s_slave_i2s_lsb_first;
    logic                [4:0] s_slave_i2s_bits_word;
    logic                [3:0] s_slave_i2s_words;

    logic                [1:0] s_slave_pdm_mode;
    logic                [9:0] s_slave_pdm_decimation;
    logic                [2:0] s_slave_pdm_shift;
    
    
    //I2S DSP
    logic                      s_slave_dsp_en;
    logic               [15:0] s_slave_dsp_setup_time;
    logic                      s_slave_dsp_mode;
    logic                [8:0] s_slave_dsp_offset;

    logic                      s_master_dsp_en;
    logic               [15:0] s_master_dsp_setup_time;
    logic                      s_master_dsp_mode;
    logic                [8:0] s_master_dsp_offset;

    logic                      s_cfg_rx_continuous;
    
    logic                [1:0] s_master_i2s_mode;
    logic                      s_master_i2s_lsb_first;
    logic                [4:0] s_master_i2s_bits_word;
    logic                [3:0] s_master_i2s_words;

    logic                      s_slave_gen_clk_eni;
    logic                      s_slave_gen_clk_eno;
    logic               [15:0] s_slave_gen_clk_div;

    logic                      s_master_gen_clk_eni;
    logic                      s_master_gen_clk_eno;
    logic               [15:0] s_master_gen_clk_div;
    logic                      s_master_ready_to_send;
// SOC_CHANGE BEGIN F048_B003 | source lines 157-158 | annotated lines 165-166 | base insertion anchor after line 136 | historical snapshot line anchors; not current source coordinates
// SOC_CHANGE NOTE F048_B003 | Implement finite/direct RX lifecycle, configuration guards and complete-word STOP draining.
    assign s_master_gen_clk_eni = s_master_gen_clk_eno;
    assign s_slave_gen_clk_eni = s_slave_gen_clk_eno;
// SOC_CHANGE END F048_B003 | annotated lines 165-166 | historical snapshot line anchors; not current source coordinates


    logic               [31:0] s_fifo_data;
    logic                      s_fifo_valid;
    logic                      s_fifo_ready;

    logic               [31:0] s_data_tx;
    logic                      s_data_tx_valid;
    logic                      s_data_tx_ready;

    logic               [31:0] s_data_rx_dc;
    logic                      s_data_rx_dc_valid;
    logic                      s_data_rx_dc_ready;

    logic               [31:0] s_data_tx_dc;
    logic                      s_data_tx_dc_valid;
    logic                      s_data_tx_dc_ready;


    logic                [4:0] s_cfg_word_size_0;
    logic                [2:0] s_cfg_word_num_0;
    logic                [4:0] s_cfg_word_size_1;
    logic                [2:0] s_cfg_word_num_1;
    logic                      s_sel_master_num;
    logic                      s_sel_master_ext;
    logic                      s_sel_slave_num;
    logic                      s_sel_slave_ext;

// SOC_CHANGE BEGIN F048_B004 | source lines 187-433 | annotated lines 198-444 | base lines 165-166 | historical snapshot line anchors; not current source coordinates
// SOC_CHANGE NOTE F048_B004 | Implement finite/direct RX lifecycle, configuration guards and complete-word STOP draining.
    logic tx_fifo_empty, tx_dc_empty_sys, tx_dc_empty_serial;
    logic rx_dc_empty_sys, rx_dc_empty_serial;
    logic [1:0] rx_empty_sys_sync;
    logic tx_serial_idle, tx_serial_fault, clock_idle_per;
    logic r_stop_latched;
    logic [1:0] stop_serial_sync;
    logic [1:0] serial_idle_per_sync;
    logic [1:0] stop_per_sync;
    logic [1:0] stop_latched_per_sync;
    logic [1:0] clock_stopped_sys_sync;
    logic [1:0] fault_sys_sync;
    logic r_clock_stopped;
    logic stop_serial_request;
    logic tx_continuous, tx_enable, rx_enable;
    logic clk_stopped_per;
    logic                      reset_tx;
    logic                      reset_rx;

    logic tx_supported, rx_supported;
    logic rx_internal_profile, rx_external_profile, managed_external_rx;
    logic managed_clock_idle;
    logic [31:0] reg_data, rx_accepted, rx_seq, rx_budget;
    logic [2:0] rx_phase;
    logic rx_arm_toggle, rx_serial_ack, rx_serial_stopped, rx_serial_fault;
    logic rx_stop, rx_cancelled, rx_fault, rx_complete, rx_clock_run;
    logic [1:0] rx_ack_sync, rx_drained_sync, rx_stopped_sync, rx_fault_sync, rx_clock_per;
    logic [63:0] rx_produced, rx_produced_sys;
    logic rx_drain_toggle, rx_drain_ack, rx_serial_drained, rx_snapshot_valid;
    logic [1:0] rx_drain_toggle_sync;
    logic rx_range_legal;
    logic [32:0] rx_endaddr;
    assign rx_endaddr={1'b0,cfg_rx_startaddr_o}+cfg_rx_size_o;
    assign rx_range_legal =
        (cfg_rx_startaddr_o < 21'h08000 && rx_endaddr <= 33'h08000) ||
        (cfg_rx_startaddr_o >= 21'h08000 && cfg_rx_startaddr_o < 21'h10000 && rx_endaddr <= 33'h10000) ||
        (cfg_rx_startaddr_o >= 21'h10000 && cfg_rx_startaddr_o < 21'h90000 && rx_endaddr <= 33'h90000);
    logic [31:0] managed_rx_data, legacy_rx_data;
    logic managed_rx_valid, legacy_rx_valid, managed_rx_ready;
    logic rx_busy, rx_arm_write, rx_stop_write, rx_terminal;
    logic stream_start_write, stream_mode, serial_stream_channel;
    logic [31:0] serial_stream_seq;
    assign stream_clk_o=s_i2s_slave_clk;
    logic [63:0] stream_count;
    logic [31:0] stream_seq, rx_fifo_data;
    logic rx_fifo_valid, rx_fifo_ready;
    assign stream_active_o=stream_mode && rx_busy;
    assign stream_fault_o=stream_mode && rx_fault;
    assign stream_data_o=stream_mode ? managed_rx_data : 32'b0;
    assign stream_valid_o=stream_mode && managed_rx_valid;
    assign stream_channel_o=stream_mode && serial_stream_channel;
    assign stream_seq_o=stream_mode ? serial_stream_seq : 32'b0;
    assign data_rx_o=rx_fifo_data;
    assign data_rx_valid_o=rx_fifo_valid && !stream_mode;
    assign rx_fifo_ready=!stream_mode && data_rx_ready_i;
    assign stream_start_write=managed_i && cfg_valid_i && !cfg_rwn_i &&
                             cfg_addr_i==5'h14 && !cfg_error_o;
    logic rx_retired_hold, rx_source_managed, rx_cpu_resume_write;
    assign rx_cpu_resume_write = !managed_i && cfg_valid_i && !cfg_rwn_i &&
        cfg_be_i==4'hf && !cfg_error_o &&
        (((cfg_addr_i==5'h09 || cfg_addr_i==5'h0b || cfg_addr_i==5'h0c) && cfg_data_i[31]) ||
         (cfg_addr_i==5'h08 && (cfg_data_i[24] || cfg_data_i[26])));
    // Owner handback must not revive retained CPU RX enables. Only an explicit
    // CPU RX enable write releases the retired managed source/clock selection.
    assign rx_source_managed = managed_i || rx_retired_hold;
    always_ff @(posedge sys_clk_i or negedge rstn_i) begin
      if(!rstn_i) rx_retired_hold<=0;
      else begin
        if(rx_cpu_resume_write && (!stream_mode || rx_phase==4)) rx_retired_hold<=0;
        if(rx_arm_write || stream_start_write) rx_retired_hold<=1;
      end
    end
    assign rx_busy = (rx_phase != 0) && (rx_phase != 4);
    // SYS must sample external BCLK faster than twice its frequency.
    // Timeout reports a fault; it NEVER fabricates drain, idle or ownership ACK.
    localparam integer EXT_W = $clog2(EXT_BCLK_TIMEOUT_CYCLES+1);
    (* ASYNC_REG = "TRUE" *) logic [1:0] ext_bclk_sync;
    logic ext_bclk_previous;
    logic [EXT_W-1:0] ext_quiet_cycles;
    logic ext_bclk_lost;
    assign ext_bclk_lost = managed_external_rx && rx_busy && rx_phase<3 &&
                          ext_quiet_cycles == EXT_BCLK_TIMEOUT_CYCLES;
    always_ff @(posedge sys_clk_i or negedge rstn_i) begin
      if(!rstn_i) begin
        ext_bclk_sync<=0; ext_bclk_previous<=0; ext_quiet_cycles<=0;
      end else begin
        ext_bclk_sync<={ext_bclk_sync[0],s_i2s_slave_clk};
        ext_bclk_previous<=ext_bclk_sync[1];
        if(!managed_external_rx || !rx_busy || rx_phase>=3 ||
           ext_bclk_sync[1]!=ext_bclk_previous) ext_quiet_cycles<=0;
        else if(ext_quiet_cycles<EXT_BCLK_TIMEOUT_CYCLES)
          ext_quiet_cycles<=ext_quiet_cycles+1'b1;
      end
    end

    assign rx_arm_write = managed_i && cfg_valid_i && !cfg_rwn_i &&
                         cfg_addr_i == 5'h02 && cfg_data_i[4] && !cfg_error_o;
    assign rx_stop_write = managed_i && cfg_valid_i && !cfg_rwn_i &&
                          cfg_addr_i == 5'h12 && !cfg_error_o;
    // RX_P0 keeps clock zero. EXT_RX_P0 selects slave-pad BCLK and WS together.
    assign rx_internal_profile = !s_sel_slave_ext && !s_sel_slave_num;
    assign rx_external_profile = s_sel_slave_ext && s_sel_slave_num &&
                                 !s_sel_master_ext && !s_sel_master_num;
    assign managed_external_rx = rx_source_managed && rx_supported && rx_external_profile;
    // External BCLK need not stop for receiver retirement. The serial drain
    // handshake still proves that complete pending words have been consumed.
    assign managed_clock_idle = managed_external_rx || clock_stopped_sys_sync[1];
    assign rx_supported = s_slave_i2s_en && !s_slave_i2s_2ch &&
        !s_slave_i2s_lsb_first && s_slave_i2s_bits_word == 31 && s_slave_i2s_words == 0 &&
        !s_slave_pdm_en && !s_slave_dsp_en && !s_master_dsp_en && !s_master_i2s_en &&
        (rx_internal_profile || rx_external_profile) && !s_master_clk_en && !s_pdm_clk_en &&
        !cfg_tx_en_i && !cfg_tx_pending_i && tx_fifo_empty && tx_dc_empty_sys;
    // An idle peripheral can be handed to the NPU for safe configuration,
    // including reset where word-size registers are not initialized yet.
    // ARM/STREAM_START still require the complete supported RX profile.
    assign supported_o = tx_supported || rx_supported || idle_o;
    assign rx_cancel_req_o = !stream_mode && rx_busy && (rx_cancelled || rx_fault) &&
        rx_ack_sync[1] == rx_arm_toggle && rx_drained_sync[1] &&
        rx_dc_empty_sys && rx_snapshot_valid && rx_accepted == rx_produced_sys;
    assign rx_terminal = stream_mode || (rx_path_idle_i && !cfg_rx_en_i && !cfg_rx_pending_i &&
                         ((rx_cancelled || rx_fault) ? rx_cancel_ack_i : rx_complete));
    assign managed_rx_ready = (stream_mode ? stream_ready_i : s_data_rx_dc_ready) && rx_source_managed && rx_supported;
    i2s_rx_lifecycle i_managed_rx (
        .sck_i(s_i2s_slave_clk), .rstn_i(rstn_i), .sd_i(pad_slave_sd0_i), .ws_i(s_i2s_slave_ws),
        .arm_toggle_i(rx_arm_toggle), .budget_i(rx_budget), .continuous_i(stream_mode),
        .seq_i(stream_seq), .channel_o(serial_stream_channel), .seq_o(serial_stream_seq), .stop_i(rx_stop),
        .fifo_empty_i(stream_mode ? 1'b1 : rx_dc_empty_serial), .drain_ack_i(rx_drain_ack),
        .drain_toggle_o(rx_drain_toggle), .drained_o(rx_serial_drained),
        .arm_ack_o(rx_serial_ack), .stopped_o(rx_serial_stopped), .fault_o(rx_serial_fault),
        .produced_o(rx_produced), .data_o(managed_rx_data), .valid_o(managed_rx_valid),
        .ready_i(managed_rx_ready)
    );
    assign s_data_rx_dc = rx_source_managed ? managed_rx_data : legacy_rx_data;
    assign s_data_rx_dc_valid = !stream_mode && (rx_source_managed ? managed_rx_valid : legacy_rx_valid);
    always_comb begin
      cfg_data_o=reg_data;
      case(cfg_addr_i)
        5'h0e: cfg_data_o={26'b0, idle_o, rx_fault, rx_cancelled, rx_complete,
                         rx_stopped_sync[1], rx_busy};
        5'h0f: cfg_data_o=rx_accepted;
        5'h10: cfg_data_o=rx_commit_count_i;
        5'h11: cfg_data_o=rx_seq;
        5'h12: cfg_data_o=0;
        5'h13: cfg_data_o=1;
        5'h14: cfg_data_o=0;
        5'h15: cfg_data_o={28'b0,stream_available_i,!stream_active_o,stream_fault_o,stream_active_o};
        5'h16: cfg_data_o=stream_count[31:0];
        5'h17: cfg_data_o=stream_seq;
        5'h18: cfg_data_o=stream_count[63:32];
        default: ;
      endcase
    end
    always_ff @(posedge sys_clk_i or negedge rstn_i) begin
      if(!rstn_i) begin
        stream_mode<=0; stream_count<=0; stream_seq<=0;
        rx_phase<=0; rx_arm_toggle<=0; rx_budget<=0; rx_accepted<=0; rx_seq<=0;
        rx_stop<=0; rx_cancelled<=0; rx_fault<=0; rx_complete<=0; rx_clock_run<=0;
        rx_ack_sync<=0; rx_stopped_sync<=0; rx_drained_sync<=0; rx_fault_sync<=0;
        rx_produced_sys<=0; rx_drain_toggle_sync<=0; rx_drain_ack<=0; rx_snapshot_valid<=0;
      end else begin
        // Retired phase proves old direct drain even if a new CPU descriptor is active.
        if(rx_cpu_resume_write && rx_phase==4) stream_mode<=0;
        rx_ack_sync<={rx_ack_sync[0],rx_serial_ack};
        rx_stopped_sync<={rx_stopped_sync[0],rx_serial_stopped};
        rx_drained_sync<={rx_drained_sync[0],rx_serial_drained};
        rx_fault_sync<={rx_fault_sync[0],rx_serial_fault};
        rx_drain_toggle_sync<={rx_drain_toggle_sync[0],rx_drain_toggle};
        if(rx_drain_toggle_sync[1]!=rx_drain_ack) begin
          // Bundled-data CDC: source freezes the full 64-bit count before
          // toggling drain; both words remain stable through the ACK.
          rx_produced_sys<=rx_produced; rx_snapshot_valid<=1;
          if(stream_mode) stream_count<=rx_produced;
          rx_drain_ack<=rx_drain_toggle_sync[1];
        end
        if(rx_arm_write || stream_start_write) begin
          stream_mode<=stream_start_write;
          if(stream_start_write) begin stream_seq<=stream_seq+1; stream_count<=0; end
          rx_snapshot_valid<=0; rx_phase<=1; rx_budget<=cfg_rx_size_o >> 2; rx_accepted<=0; rx_seq<=rx_seq+1;
          rx_stop<=0; rx_cancelled<=0; rx_fault<=0; rx_complete<=0; rx_clock_run<=1;
        end
        if(rx_phase==1 && (stream_mode || cfg_rx_en_i || rx_stop)) begin rx_arm_toggle<=!rx_arm_toggle; rx_phase<=2; end
        if(rx_busy) begin
          if(ext_bclk_lost) begin rx_fault<=1; rx_stop<=1; rx_complete<=0; end
          if(rx_fifo_valid && rx_fifo_ready) begin
            if(rx_accepted!=32'hffff_ffff) rx_accepted<=rx_accepted+1;
          end
          if((stop_req_i || rx_stop_write || (stream_mode && !stream_available_i)) && !rx_complete && !rx_window_done_i) begin rx_stop<=1; end
          // Classify STOP after the frozen production snapshot: a fully produced
          // finite window still waits for its real last response and may succeed.
          if(!stream_mode && rx_stop && rx_snapshot_valid && rx_produced_sys < rx_budget) begin
            rx_cancelled<=1; rx_complete<=0;
          end
          if((!stream_mode && rx_phase!=1 && rx_window_error_i) || (rx_ack_sync[1]==rx_arm_toggle && rx_fault_sync[1] && rx_phase!=1)) begin
            rx_fault<=1; rx_stop<=1; rx_complete<=0;
          end
          if(!stream_mode && rx_window_done_i && !rx_cancelled && !rx_fault && !rx_window_error_i)
            rx_complete<=1;
          if(rx_phase==2 && rx_dc_empty_sys && rx_empty_sys_sync[1] && rx_ack_sync[1]==rx_arm_toggle && rx_drained_sync[1] && rx_snapshot_valid && (stream_mode || rx_accepted==rx_produced_sys))
            rx_phase<=3;
          if(rx_phase==3 && rx_terminal && rx_dc_empty_sys && rx_drained_sync[1]) rx_clock_run<=0;
          if(rx_phase==3 && !rx_clock_run && managed_clock_idle) rx_phase<=4;
        end
      end
    end
    always_ff @(posedge periph_clk_i or negedge rstn_i) begin
      if(!rstn_i) rx_clock_per<=0;
      else rx_clock_per<={rx_clock_per[0],rx_clock_run};
    end
    // Managed profile: ordinary mono TX, internal clock zero, one word per frame.
    assign tx_supported = !s_slave_i2s_en && !s_slave_pdm_en && !s_slave_dsp_en &&
        !s_master_dsp_en && !s_sel_master_ext && !s_sel_master_num &&
        !s_master_i2s_2ch && (s_master_i2s_words == 0) &&
        (s_master_i2s_bits_word >= 7) && !s_slave_clk_en && !s_pdm_clk_en &&
        !cfg_rx_en_i && !cfg_rx_pending_i && rx_dc_empty_sys && rx_empty_sys_sync[1];
    // Semantic checks precede leaf cfg_valid, so rejected APB writes have no effect.
    always_comb begin
      cfg_error_o = 1'b0;
      if (!cfg_rwn_i && cfg_addr_i>=5'h14 && cfg_addr_i<=5'h18 && !managed_i) cfg_error_o=1;
      if (managed_i && !cfg_rwn_i) begin
        if(stop_req_i && cfg_addr_i != 5'h12) cfg_error_o=1;
        else if(cfg_be_i != 4'hf) cfg_error_o=1;
        else case (cfg_addr_i)
          5'h00: cfg_error_o=rx_busy || cfg_rx_en_i || cfg_rx_pending_i ||
                              (cfg_data_i >> L2_AWIDTH_NOAL)!=0 || cfg_data_i[1:0]!=0;
          5'h01: cfg_error_o=rx_busy || cfg_rx_en_i || cfg_rx_pending_i ||
                              (cfg_data_i >> TRANS_SIZE)!=0 || cfg_data_i==0 || cfg_data_i[2:0]!=0;
          5'h02: cfg_error_o=rx_busy || cfg_rx_en_i || cfg_rx_pending_i || !rx_supported ||
                             cfg_data_i!=32'h14 || cfg_rx_size_o==0 || cfg_rx_size_o[2:0]!=0 ||
                             !rx_range_legal;
          5'h04, 5'h05: cfg_error_o=rx_busy;
          5'h06: cfg_error_o = rx_busy || cfg_data_i[6] || (cfg_data_i[2:1] != 2'b10);
          5'h08: cfg_error_o = rx_busy || !idle_o ||
                              (cfg_data_i & 32'hcc00_0000)!=0 ||
                              (cfg_data_i[29:28]!=2'b00 && cfg_data_i[29:28]!=2'b11) ||
                              (cfg_data_i[29:28]==2'b11 && cfg_data_i[25]) ||
                              (cfg_data_i[25] && cfg_data_i[24]);
          5'h09: cfg_error_o = rx_busy || !idle_o || (cfg_data_i & 32'h7fff_e0ff)!=0 ||
                              cfg_data_i[17] || cfg_data_i[16] || cfg_data_i[12:8]!=31;
          5'h0a: cfg_error_o = rx_busy || !idle_o || cfg_data_i[17] ||
                         (cfg_data_i[3:0] != 0) || (cfg_data_i[12:8] < 7);
          // Managed direct RX may clear retained CPU PDM/DSP modes while
          // idle. It may not enable these unsupported alternate datapaths.
          5'h0b, 5'h0c, 5'h0d: cfg_error_o = rx_busy || !idle_o || cfg_data_i!=0;
          5'h12: cfg_error_o=cfg_data_i!=1;
          5'h14: cfg_error_o=cfg_data_i!=1 || !stream_available_i || !rx_supported || !idle_o || rx_busy;
          default: cfg_error_o = 1'b1;
        endcase
      end
    end
    assign cfg_tx_continuous_o = tx_continuous && !stop_req_i;
    assign cfg_tx_en_o = tx_enable && !stop_req_i;
    assign cfg_rx_en_o = rx_enable && !stop_req_i;
    // End a finite TX burst cleanly even if the owner consumes its DMA event late.
    assign stop_serial_request = !cfg_tx_en_i &&
                                !cfg_tx_pending_i && tx_fifo_empty;
    assign clk_stopped_per = clock_idle_per && (!s_master_clk_en || r_clock_stopped) && !rx_clock_per[1];
    assign idle_o = !rx_busy && !rx_clock_run && managed_clock_idle &&
                    rx_dc_empty_sys && rx_empty_sys_sync[1] &&
                    tx_fifo_empty && tx_dc_empty_sys && !cfg_tx_en_i && !cfg_tx_pending_i &&
                    !cfg_rx_en_i && !cfg_rx_pending_i && (!managed_i || rx_path_idle_i);
    assign stop_ack_o = stop_req_i && idle_o;
    assign fault_o = fault_sys_sync[1] || rx_fault;
    always_ff @(posedge sys_clk_i or negedge rstn_i) begin
      if (!rstn_i) begin
        r_stop_latched <= 1'b0;
        clock_stopped_sys_sync <= '0;
        fault_sys_sync <= '0;
        rx_empty_sys_sync <= '0;
      end else begin
        if (stop_req_i) r_stop_latched <= 1'b1;
        else if (cfg_valid_i && !cfg_error_o && !cfg_rwn_i && cfg_addr_i == 5'h0a) r_stop_latched <= 1'b0;
        clock_stopped_sys_sync <= {clock_stopped_sys_sync[0], clk_stopped_per};
        fault_sys_sync <= {fault_sys_sync[0], tx_serial_fault};
        rx_empty_sys_sync <= {rx_empty_sys_sync[0], rx_dc_empty_serial};
      end
    end
    always_ff @(posedge s_i2s_master_clk or negedge rstn_i) begin
      if (!rstn_i) stop_serial_sync <= '0;
      else stop_serial_sync <= {stop_serial_sync[0], stop_serial_request};
    end
    always_ff @(posedge periph_clk_i or negedge rstn_i) begin
      if (!rstn_i) begin
        serial_idle_per_sync <= '0;
        stop_per_sync <= '0;
        stop_latched_per_sync <= '0;
        r_clock_stopped <= 1'b0;
      end else begin
        serial_idle_per_sync <= {serial_idle_per_sync[0], tx_serial_idle};
        stop_per_sync <= {stop_per_sync[0], stop_serial_request && tx_dc_empty_sys};
        stop_latched_per_sync <= {stop_latched_per_sync[0], r_stop_latched};
        if (!stop_latched_per_sync[1]) r_clock_stopped <= 1'b0;
        else if (stop_per_sync[1] && (serial_idle_per_sync[1] || !s_master_clk_en)) r_clock_stopped <= 1'b1;
      end
    end
// SOC_CHANGE END F048_B004 | annotated lines 198-444 | historical snapshot line anchors; not current source coordinates

    assign reset_tx = rstn_i==1'b0 ? rstn_i : cfg_tx_clr_o? 1'b0 : rstn_i;
    assign reset_rx = rstn_i==1'b0 ? rstn_i : cfg_rx_clr_o? 1'b0 : rstn_i;

    udma_i2s_reg_if #(
        .L2_AWIDTH_NOAL(L2_AWIDTH_NOAL),
        .TRANS_SIZE(TRANS_SIZE)
    ) u_reg_if (
        .clk_i                     ( sys_clk_i              ),
        .periph_clk_i              ( periph_clk_i           ),
        .rstn_i                    ( rstn_i                 ),

        .cfg_data_i                ( cfg_data_i             ),
        .cfg_addr_i                ( cfg_addr_i             ),
// SOC_CHANGE BEGIN F048_B005 | source lines 448-457 | annotated lines 462-471 | base lines 181-190 | historical snapshot line anchors; not current source coordinates
// SOC_CHANGE NOTE F048_B005 | Implement finite/direct RX lifecycle, configuration guards and complete-word STOP draining.
        .cfg_valid_i               ( cfg_valid_i && !cfg_error_o && (!stop_req_i || cfg_rwn_i) ),
        .cfg_rwn_i                 ( cfg_rwn_i              ),
        .cfg_ready_o               ( cfg_ready_o            ),
        .cfg_data_o                ( reg_data               ),

        .cfg_rx_startaddr_o        ( cfg_rx_startaddr_o     ),
        .cfg_rx_size_o             ( cfg_rx_size_o          ),
        .cfg_rx_datasize_o         ( data_rx_datasize_o     ),
        .cfg_rx_continuous_o       ( cfg_rx_continuous_o    ),
        .cfg_rx_en_o               ( rx_enable ),
// SOC_CHANGE END F048_B005 | annotated lines 462-471 | historical snapshot line anchors; not current source coordinates
        .cfg_rx_clr_o              ( cfg_rx_clr_o           ),
        .cfg_rx_en_i               ( cfg_rx_en_i            ),
        .cfg_rx_pending_i          ( cfg_rx_pending_i       ),
        .cfg_rx_curr_addr_i        ( cfg_rx_curr_addr_i     ),
        .cfg_rx_bytes_left_i       ( cfg_rx_bytes_left_i    ),

        .cfg_tx_startaddr_o        ( cfg_tx_startaddr_o     ),
        .cfg_tx_size_o             ( cfg_tx_size_o          ),
        .cfg_tx_datasize_o         ( data_tx_datasize_o     ),
// SOC_CHANGE BEGIN F048_B006 | source lines 467-468 | annotated lines 484-485 | base lines 200-201 | historical snapshot line anchors; not current source coordinates
// SOC_CHANGE NOTE F048_B006 | Implement finite/direct RX lifecycle, configuration guards and complete-word STOP draining.
        .cfg_tx_continuous_o       ( tx_continuous ),
        .cfg_tx_en_o               ( tx_enable ),
// SOC_CHANGE END F048_B006 | annotated lines 484-485 | historical snapshot line anchors; not current source coordinates
        .cfg_tx_clr_o              ( cfg_tx_clr_o           ),
        .cfg_tx_en_i               ( cfg_tx_en_i            ),
        .cfg_tx_pending_i          ( cfg_tx_pending_i       ),
        .cfg_tx_curr_addr_i        ( cfg_tx_curr_addr_i     ),
        .cfg_tx_bytes_left_i       ( cfg_tx_bytes_left_i    ),

        .cfg_master_clk_en_o       ( s_master_clk_en        ),
        .cfg_slave_clk_en_o        ( s_slave_clk_en         ), 

        .cfg_pdm_clk_en_o          ( s_pdm_clk_en           ), 
        
        //DSP reg slave
        .cfg_slave_dsp_en_o              ( s_slave_dsp_en               ),
        .cfg_slave_dsp_setup_time_o      ( s_slave_dsp_setup_time       ),
        .cfg_slave_dsp_mode_o            ( s_slave_dsp_mode             ),
        .cfg_slave_dsp_offset_o          ( s_slave_dsp_offset           ),

        //DSP reg master
        .cfg_master_dsp_en_o              ( s_master_dsp_en               ),
        .cfg_master_dsp_setup_time_o      ( s_master_dsp_setup_time       ),
        .cfg_master_dsp_mode_o            ( s_master_dsp_mode             ),
        .cfg_master_dsp_offset_o          ( s_master_dsp_offset           ),
        

        .cfg_master_sel_num_o      ( s_sel_master_num       ),
        .cfg_master_sel_ext_o      ( s_sel_master_ext       ),
        .cfg_slave_sel_num_o       ( s_sel_slave_num        ),
        .cfg_slave_sel_ext_o       ( s_sel_slave_ext        ),

        .cfg_slave_i2s_en_o        ( s_slave_i2s_en         ),
        .cfg_slave_i2s_lsb_first_o ( s_slave_i2s_lsb_first  ),
        .cfg_slave_i2s_2ch_o       ( s_slave_i2s_2ch        ),
        .cfg_slave_i2s_bits_word_o ( s_slave_i2s_bits_word  ),
        .cfg_slave_i2s_words_o     ( s_slave_i2s_words      ),

        .cfg_slave_pdm_en_o        ( s_slave_pdm_en         ),
        .cfg_slave_pdm_mode_o      ( s_slave_pdm_mode       ),
        .cfg_slave_pdm_decimation_o( s_slave_pdm_decimation ),
        .cfg_slave_pdm_shift_o     ( s_slave_pdm_shift      ),

        .cfg_master_i2s_en_o       ( s_master_i2s_en        ),
        .cfg_master_i2s_lsb_first_o( s_master_i2s_lsb_first ),
        .cfg_master_i2s_2ch_o      ( s_master_i2s_2ch       ),
        .cfg_master_i2s_bits_word_o( s_master_i2s_bits_word ),
        .cfg_master_i2s_words_o    ( s_master_i2s_words     ),

        .cfg_slave_gen_clk_en_o    ( s_slave_gen_clk_eno    ),
        .cfg_slave_gen_clk_en_i    ( s_slave_gen_clk_eni    ),
        .cfg_slave_gen_clk_div_o   ( s_slave_gen_clk_div    ),

        .cfg_master_gen_clk_en_o   ( s_master_gen_clk_eno   ),
        .cfg_master_gen_clk_en_i   ( s_master_gen_clk_eni   ),
        .cfg_master_gen_clk_div_o  ( s_master_gen_clk_div   )
    );

    io_tx_fifo #(
      .DATA_WIDTH(32),
      .BUFFER_DEPTH(2)
      ) u_fifo (
        .clk_i   ( sys_clk_i       ),
        .rstn_i  ( reset_tx        ),
        .clr_i   ( cfg_tx_clr_o    ),
// SOC_CHANGE BEGIN F048_B007 | source lines 531-531 | annotated lines 551-551 | base insertion anchor after line 263 | historical snapshot line anchors; not current source coordinates
// SOC_CHANGE NOTE F048_B007 | Implement finite/direct RX lifecycle, configuration guards and complete-word STOP draining.
        .empty_o ( tx_fifo_empty ),
// SOC_CHANGE END F048_B007 | annotated lines 551-551 | historical snapshot line anchors; not current source coordinates
        .data_o  ( s_data_tx       ),
        .valid_o ( s_data_tx_valid ),
        .ready_i ( s_data_tx_ready ),
        .req_o   ( data_tx_req_o   ),
        .gnt_i   ( data_tx_gnt_i   ),
        .valid_i ( data_tx_valid_i ),
        .data_i  ( data_tx_i       ),
        .ready_o ( data_tx_ready_o )
    );

    udma_dc_fifo #(32,4) u_dc_fifo_tx
    (
        .src_clk_i    ( sys_clk_i          ),  
        .src_rstn_i   ( reset_tx             ),  
// SOC_CHANGE BEGIN F048_B008 | source lines 546-547 | annotated lines 569-570 | base insertion anchor after line 277 | historical snapshot line anchors; not current source coordinates
// SOC_CHANGE NOTE F048_B008 | Implement finite/direct RX lifecycle, configuration guards and complete-word STOP draining.
        .src_empty_o(tx_dc_empty_sys),
        .dst_empty_o(tx_dc_empty_serial),
// SOC_CHANGE END F048_B008 | annotated lines 569-570 | historical snapshot line anchors; not current source coordinates
        .src_data_i   ( s_data_tx          ),
        .src_valid_i  ( s_data_tx_valid    ),
        .src_ready_o  ( s_data_tx_ready    ),
        .dst_clk_i    ( s_i2s_master_clk   ),
        .dst_rstn_i   ( reset_tx             ),
        .dst_data_o   ( s_data_tx_dc       ),
        .dst_valid_o  ( s_data_tx_dc_valid ),
        .dst_ready_i  ( s_data_tx_dc_ready )
    );

    udma_dc_fifo #(32,4) u_dc_fifo_rx
    (
        .src_clk_i    ( s_i2s_slave_clk    ),  
        .src_rstn_i   ( reset_rx             ),  
        .src_data_i   ( s_data_rx_dc       ),
// SOC_CHANGE BEGIN F048_B009 | source lines 563-575 | annotated lines 589-601 | base lines 293-302 | historical snapshot line anchors; not current source coordinates
// SOC_CHANGE NOTE F048_B009 | Implement finite/direct RX lifecycle, configuration guards and complete-word STOP draining.
        .src_empty_o  ( rx_dc_empty_serial ),
        .dst_empty_o  ( rx_dc_empty_sys    ),
        .src_valid_i  ( s_data_rx_dc_valid ),
        .src_ready_o  ( s_data_rx_dc_ready ),
        .dst_clk_i    ( sys_clk_i          ),
        .dst_rstn_i   ( reset_rx             ),
        .dst_data_o   ( rx_fifo_data       ),
        .dst_valid_o  ( rx_fifo_valid      ),
        .dst_ready_i  ( rx_fifo_ready      )
    );
 
    i2s_clkws_gen i_clkws_gen (
        .managed_rx_i(rx_source_managed && rx_supported),
// SOC_CHANGE END F048_B009 | annotated lines 589-601 | historical snapshot line anchors; not current source coordinates

        .clk_i             ( periph_clk_i         ),
        .rstn_i            ( rstn_i               ),

        .dft_test_mode_i   ( dft_test_mode_i      ),
        .dft_cg_enable_i   ( dft_cg_enable_i      ),

// SOC_CHANGE BEGIN F048_B010 | source lines 583-585 | annotated lines 612-614 | base lines 310-311 | historical snapshot line anchors; not current source coordinates
// SOC_CHANGE NOTE F048_B010 | Implement finite/direct RX lifecycle, configuration guards and complete-word STOP draining.
        .clocks_idle_o(clock_idle_per),
        .master_en_i       ( s_master_clk_en && !r_clock_stopped ),
        // Keep the external serial domain alive through STOP/drain even if PER
        // has paused. Configuration itself still requires the PER handshake.
        .slave_en_i        ( rx_source_managed ? (managed_external_rx || rx_clock_per[1]) : s_slave_clk_en ),
// SOC_CHANGE END F048_B010 | annotated lines 612-614 | historical snapshot line anchors; not current source coordinates
        .pdm_en_i          ( s_pdm_clk_en         ),

        .pdm_clk_i         ( s_pdm_clk            ),

        .pad_slave_sck_i   ( pad_slave_sck_i      ),
        .pad_slave_sck_o   ( pad_slave_sck_o      ),
        .pad_slave_sck_oe  ( pad_slave_sck_oe     ),
        .pad_slave_ws_i    ( pad_slave_ws_i       ),
        .pad_slave_ws_o    ( pad_slave_ws_o       ),
        .pad_slave_ws_oe   ( pad_slave_ws_oe      ),
        .pad_master_sck_i  ( pad_master_sck_i     ),
        .pad_master_sck_o  ( pad_master_sck_o     ),
        .pad_master_sck_oe ( pad_master_sck_oe    ),
        .pad_master_ws_i   ( pad_master_ws_i      ),
        .pad_master_ws_o   ( pad_master_ws_o      ),
        .pad_master_ws_oe  ( pad_master_ws_oe     ),

        .cfg_div_1_i       ( s_slave_gen_clk_div  ),
        .cfg_div_0_i       ( s_master_gen_clk_div ),
        
        //DSP reg slave
        .cfg_slave_dsp_en_i              ( s_slave_dsp_en               ),
        .cfg_slave_dsp_setup_time_i      ( s_slave_dsp_setup_time       ),
        .cfg_slave_dsp_mode_i            ( s_slave_dsp_mode             ),

        .cfg_master_dsp_en_i             ( s_master_dsp_en               ),
        .cfg_master_dsp_setup_time_i     ( s_master_dsp_setup_time       ),
        .cfg_master_dsp_mode_i           ( s_master_dsp_mode             ),
        .master_ready_to_send            ( s_master_ready_to_send        ),

        .cfg_word_size_0_i ( s_master_i2s_bits_word ),
        .cfg_word_num_0_i  ( s_master_i2s_words     ),
        .cfg_word_size_1_i ( s_slave_i2s_bits_word ),
        .cfg_word_num_1_i  ( s_slave_i2s_words     ),

        .sel_master_num_i  ( s_sel_master_num     ),
        .sel_master_ext_i  ( s_sel_master_ext     ),
        .sel_slave_num_i   ( s_sel_slave_num      ),
        .sel_slave_ext_i   ( s_sel_slave_ext      ),

        .clk_pdm_o         ( s_i2s_pdm_clk     ),
        .clk_master_o      ( s_i2s_master_clk     ),
        .ws_master_o       ( s_i2s_master_ws      ),
        .clk_slave_o       ( s_i2s_slave_clk      ),
        .ws_slave_o        ( s_i2s_slave_ws       )
    );

    
    i2s_txrx i_i2s_txrx (

// SOC_CHANGE BEGIN F048_B011 | source lines 636-638 | annotated lines 668-670 | base insertion anchor after line 361 | historical snapshot line anchors; not current source coordinates
// SOC_CHANGE NOTE F048_B011 | Implement finite/direct RX lifecycle, configuration guards and complete-word STOP draining.
        .tx_stop_req_i(stop_serial_sync[1]),
        .tx_idle_o(tx_serial_idle),
        .tx_fault_o(tx_serial_fault),
// SOC_CHANGE END F048_B011 | annotated lines 668-670 | historical snapshot line anchors; not current source coordinates
        .rstn_i                     ( rstn_i                 ),

        .dft_test_mode_i            ( dft_test_mode_i        ),
        .dft_cg_enable_i            ( dft_cg_enable_i        ),

        .pdm_clk_i                  ( s_i2s_pdm_clk          ),

        .slave_clk_i                ( s_i2s_slave_clk        ),
        .slave_ws_i                 ( s_i2s_slave_ws         ),

        .master_clk_i               ( s_i2s_master_clk       ),
        .master_ws_i                ( s_i2s_master_ws        ),

        .pad_pdm_clk_o              ( s_pdm_clk              ),

        .pad_slave_sd0_i            ( pad_slave_sd0_i        ),
        .pad_slave_sd1_i            ( pad_slave_sd1_i        ),

        .pad_master_sd0_o           ( pad_master_sd0_o       ),
        .pad_master_sd1_o           ( pad_master_sd1_o       ),

// SOC_CHANGE BEGIN F048_B012 | source lines 660-660 | annotated lines 695-695 | base lines 383-383 | historical snapshot line anchors; not current source coordinates
// SOC_CHANGE NOTE F048_B012 | Implement finite/direct RX lifecycle, configuration guards and complete-word STOP draining.
        .cfg_slave_en_i             ( s_slave_i2s_en && !rx_source_managed ),
// SOC_CHANGE END F048_B012 | annotated lines 695-695 | historical snapshot line anchors; not current source coordinates
        .cfg_master_en_i            ( s_master_i2s_en        ),
        
        //DSP reg
        .cfg_slave_dsp_en_i              ( s_slave_dsp_en               ),
        .cfg_slave_dsp_setup_time_i      ( s_slave_dsp_setup_time       ),
        .cfg_slave_dsp_mode_i            ( s_slave_dsp_mode             ),
        .cfg_slave_dsp_offset_i          ( s_slave_dsp_offset           ),

        .cfg_master_dsp_en_i             ( s_master_dsp_en             ),
        .cfg_master_dsp_setup_time_i     ( s_master_dsp_setup_time     ),
        .cfg_master_dsp_mode_i           ( s_master_dsp_mode           ),
        .cfg_master_dsp_offset_i         ( s_master_dsp_offset         ),
        .master_ready_to_send            ( s_master_ready_to_send      ),

        .cfg_rx_continuous_i       ( cfg_rx_continuous_o    ),

         
        .cfg_slave_pdm_en_i         ( s_slave_pdm_en         ),
        .cfg_slave_pdm_mode_i       ( s_slave_pdm_mode       ),
        .cfg_slave_pdm_decimation_i ( s_slave_pdm_decimation ),
        .cfg_slave_pdm_shift_i      ( s_slave_pdm_shift      ),

        .cfg_slave_i2s_lsb_first_i  ( s_slave_i2s_lsb_first  ),
        .cfg_slave_i2s_2ch_i        ( s_slave_i2s_2ch        ),
        .cfg_slave_i2s_bits_word_i  ( s_slave_i2s_bits_word  ),
        .cfg_slave_i2s_words_i      ( s_slave_i2s_words      ),

        .cfg_master_i2s_lsb_first_i ( s_master_i2s_lsb_first ),
        .cfg_master_i2s_2ch_i       ( s_master_i2s_2ch       ),
        .cfg_master_i2s_bits_word_i ( s_master_i2s_bits_word ),
        .cfg_master_i2s_words_i     ( s_master_i2s_words     ),

// SOC_CHANGE BEGIN F048_B013 | source lines 693-694 | annotated lines 731-732 | base lines 416-417 | historical snapshot line anchors; not current source coordinates
// SOC_CHANGE NOTE F048_B013 | Implement finite/direct RX lifecycle, configuration guards and complete-word STOP draining.
        .fifo_rx_data_o             ( legacy_rx_data         ),         
        .fifo_rx_data_valid_o       ( legacy_rx_valid        ),   
// SOC_CHANGE END F048_B013 | annotated lines 731-732 | historical snapshot line anchors; not current source coordinates
        .fifo_rx_data_ready_i       ( s_data_rx_dc_ready     ),   

        .fifo_tx_data_i             ( s_data_tx_dc           ),         
        .fifo_tx_data_valid_i       ( s_data_tx_dc_valid     ),   
        .fifo_tx_data_ready_o       ( s_data_tx_dc_ready     )

    );

endmodule
// SOC_CHANGE BEGIN F048_B014 | source deletion anchor after line 703 | annotated lines empty before line 745 | base lines 427-427 | historical snapshot line anchors; not current source coordinates
// SOC_CHANGE NOTE F048_B014 | Implement finite/direct RX lifecycle, configuration guards and complete-word STOP draining.
// SOC_CHANGE END F048_B014 | annotated lines empty before line 745 | historical snapshot line anchors; not current source coordinates
