`timescale 1ns/1ps
// Non-invasive SVA protocol & safety monitors bound onto production RTL.
// Zero production RTL modifications required.

module kws_stream_result_writer_sva #(
  parameter integer FIFO_BITS = 5
) (
  input logic clk_i,
  input logic rst_ni,
  input logic req_valid_o,
  input logic req_ready_i,
  input logic req_write_o,
  input logic [63:0] req_addr_o,
  input logic [4:0] req_beats_o,
  input logic [1023:0] req_data_o,
  input logic [127:0] req_strb_o,
  input logic rsp_valid_i,
  input logic [1:0] rsp_resp_i,
  input logic result_published_o,
  input logic result_pressure_o,
  input logic [31:0] producer_o,
  input logic [3:0] state_q,
  input logic [FIFO_BITS:0] count_q,
  input logic [31:0] slots_q,
  input logic [31:0] consumer_q,
  input logic [255:0] final_q
);
  localparam integer DEPTH = 1 << FIFO_BITS;
  localparam logic [3:0] ST_PUBLISH_REQ  = 4'd10;
  localparam logic [3:0] ST_PUBLISH_WAIT = 4'd11;
  localparam logic [3:0] ST_FINAL_REQ    = 4'd12;

  // 1. Offered internal transfer request must remain stable under backpressure, even across abort.
  property p_writer_req_stable;
    @(posedge clk_i) disable iff (!rst_ni)
    (req_valid_o && !req_ready_i) |=> (
      req_valid_o &&
      $stable(req_write_o) &&
      $stable(req_addr_o) &&
      $stable(req_beats_o) &&
      $stable(req_data_o) &&
      $stable(req_strb_o)
    );
  endproperty
  A_WRITER_REQ_STABLE: assert property (p_writer_req_stable)
    else $fatal(1, "SVA_FAIL A_WRITER_REQ_STABLE");

  // 2. Notification pulse only fires on confirmed OKAY write response of producer publication.
  property p_pub_only_on_okay_b;
    @(posedge clk_i) disable iff (!rst_ni)
    result_published_o |-> (state_q == ST_PUBLISH_WAIT && rsp_valid_i && rsp_resp_i == 2'b00);
  endproperty
  A_WRITER_PUB_ONLY_ON_OKAY_B: assert property (p_pub_only_on_okay_b)
    else $fatal(1, "SVA_FAIL A_WRITER_PUB_ONLY_ON_OKAY_B");

  // 3. Near-full pressure never fires without a real publication event.
  property p_pressure_implies_pub;
    @(posedge clk_i) disable iff (!rst_ni)
    result_pressure_o |-> result_published_o;
  endproperty
  A_WRITER_PRESSURE_IMPLIES_PUB: assert property (p_pressure_implies_pub)
    else $fatal(1, "SVA_FAIL A_WRITER_PRESSURE_IMPLIES_PUB");

  // 4. Producer never advances past unread ring capacity.
  property p_no_ring_overrun;
    @(posedge clk_i) disable iff (!rst_ni)
    (state_q == ST_PUBLISH_REQ) |-> ((producer_o - consumer_q) < slots_q);
  endproperty
  A_WRITER_NO_RING_OVERRUN: assert property (p_no_ring_overrun)
    else $fatal(1, "SVA_FAIL A_WRITER_NO_RING_OVERRUN");

  // 5. Internal FIFO occupancy never exceeds DEPTH.
  property p_fifo_depth_bound;
    @(posedge clk_i) disable iff (!rst_ni)
    (count_q <= DEPTH);
  endproperty
  A_WRITER_FIFO_BOUND: assert property (p_fifo_depth_bound)
    else $fatal(1, "SVA_FAIL A_WRITER_FIFO_BOUND");

  // 6. Sealed final control payload never mutates while waiting for FINAL_REQ grant.
  property p_sealed_final_stable;
    @(posedge clk_i) disable iff (!rst_ni)
    (state_q == ST_FINAL_REQ && !req_ready_i) |=> $stable(final_q);
  endproperty
  A_WRITER_SEALED_FINAL_STABLE: assert property (p_sealed_final_stable)
    else $fatal(1, "SVA_FAIL A_WRITER_SEALED_FINAL_STABLE");
endmodule

module kws_soc_axi_transfer_sva (
  input logic clk_i,
  input logic rst_ni,
  input logic [63:0] awaddr_o,
  input logic [63:0] araddr_o,
  input logic [63:0] wdata_o,
  input logic [7:0] awlen_o,
  input logic [7:0] arlen_o,
  input logic [7:0] wstrb_o,
  input logic awvalid_o,
  input logic arvalid_o,
  input logic wvalid_o,
  input logic wlast_o,
  input logic awready_i,
  input logic arready_i,
  input logic wready_i
);
  property p_aw_stable;
    @(posedge clk_i) disable iff (!rst_ni)
    (awvalid_o && !awready_i) |=> (awvalid_o && $stable(awaddr_o) && $stable(awlen_o));
  endproperty
  A_XFER_AW_STABLE: assert property (p_aw_stable)
    else $fatal(1, "SVA_FAIL A_XFER_AW_STABLE");

  property p_w_stable;
    @(posedge clk_i) disable iff (!rst_ni)
    (wvalid_o && !wready_i) |=> (wvalid_o && $stable(wdata_o) && $stable(wstrb_o) && $stable(wlast_o));
  endproperty
  A_XFER_W_STABLE: assert property (p_w_stable)
    else $fatal(1, "SVA_FAIL A_XFER_W_STABLE");

  property p_ar_stable;
    @(posedge clk_i) disable iff (!rst_ni)
    (arvalid_o && !arready_i) |=> (arvalid_o && $stable(araddr_o) && $stable(arlen_o));
  endproperty
  A_XFER_AR_STABLE: assert property (p_ar_stable)
    else $fatal(1, "SVA_FAIL A_XFER_AR_STABLE");

  property p_aw_no_4k_cross;
    @(posedge clk_i) disable iff (!rst_ni)
    awvalid_o |-> (((awaddr_o & 64'hfff) + ((64'(awlen_o) + 64'd1) << 3)) <= 64'd4096);
  endproperty
  A_XFER_AW_NO_4K: assert property (p_aw_no_4k_cross)
    else $fatal(1, "SVA_FAIL A_XFER_AW_NO_4K");

  property p_ar_no_4k_cross;
    @(posedge clk_i) disable iff (!rst_ni)
    arvalid_o |-> (((araddr_o & 64'hfff) + ((64'(arlen_o) + 64'd1) << 3)) <= 64'd4096);
  endproperty
  A_XFER_AR_NO_4K: assert property (p_ar_no_4k_cross)
    else $fatal(1, "SVA_FAIL A_XFER_AR_NO_4K");
endmodule

module kws_soc_ctrl_master_sva #(
  parameter bit PER_CLK_GATING_ENABLE = 1'b0
) (
  input logic clk_i,
  input logic rst_ni,
  input logic per_wake_req_o,
  input logic rsp_valid_o,
  input logic rsp_ready_i,
  input logic [31:0] awaddr_o,
  input logic [31:0] wdata_o,
  input logic [31:0] araddr_o,
  input logic [3:0] wstrb_o,
  input logic awvalid_o,
  input logic wvalid_o,
  input logic arvalid_o,
  input logic awready_i,
  input logic wready_i,
  input logic arready_i,
  input logic [2:0] state_q
);
  localparam logic [2:0] ST_WAIT_PER = 3'd6;

  property p_ctrl_aw_stable;
    @(posedge clk_i) disable iff (!rst_ni)
    (awvalid_o && !awready_i) |=> (awvalid_o && $stable(awaddr_o));
  endproperty
  A_CTRL_AW_STABLE: assert property (p_ctrl_aw_stable)
    else $fatal(1, "SVA_FAIL A_CTRL_AW_STABLE");

  property p_ctrl_w_stable;
    @(posedge clk_i) disable iff (!rst_ni)
    (wvalid_o && !wready_i) |=> (wvalid_o && $stable(wdata_o) && $stable(wstrb_o));
  endproperty
  A_CTRL_W_STABLE: assert property (p_ctrl_w_stable)
    else $fatal(1, "SVA_FAIL A_CTRL_W_STABLE");

  property p_ctrl_ar_stable;
    @(posedge clk_i) disable iff (!rst_ni)
    (arvalid_o && !arready_i) |=> (arvalid_o && $stable(araddr_o));
  endproperty
  A_CTRL_AR_STABLE: assert property (p_ctrl_ar_stable)
    else $fatal(1, "SVA_FAIL A_CTRL_AR_STABLE");

  // Once per_wake_req_o asserts for a PER-classified request, it must hold continuously
  // until the internal response handshake completes.
  if (PER_CLK_GATING_ENABLE) begin : g_per_wake_sva
    property p_wake_in_wait_per;
      @(posedge clk_i) disable iff (!rst_ni)
      (state_q == ST_WAIT_PER) |-> per_wake_req_o;
    endproperty
    A_CTRL_WAKE_IN_WAIT_PER: assert property (p_wake_in_wait_per)
      else $fatal(1, "SVA_FAIL A_CTRL_WAKE_IN_WAIT_PER");

    property p_wake_held_until_retire;
      @(posedge clk_i) disable iff (!rst_ni)
      (per_wake_req_o && !(rsp_valid_o && rsp_ready_i)) |=> per_wake_req_o;
    endproperty
    A_CTRL_WAKE_HELD: assert property (p_wake_held_until_retire)
      else $fatal(1, "SVA_FAIL A_CTRL_WAKE_HELD");
  end
endmodule

module kws_i2s_async_fifo_sva #(
  parameter integer ADDR_BITS = 9
) (
  input logic rst_ni,
  input logic src_clk_i,
  input logic dst_clk_i,
  input logic src_valid_i,
  input logic src_ready_o,
  input logic [48:0] dst_data_o,
  input logic dst_valid_o,
  input logic dst_ready_i,
  input logic [ADDR_BITS:0] wbin,
  input logic [ADDR_BITS:0] rbin,
  input logic [ADDR_BITS:0] wgray,
  input logic [ADDR_BITS:0] rgray,
  input logic [1:0] src_reset_q,
  input logic [1:0] dst_reset_q
);
  property p_src_gray_encoding;
    @(posedge src_clk_i) disable iff (!rst_ni || !src_reset_q[1])
    wgray == ((wbin >> 1) ^ wbin);
  endproperty
  A_FIFO_SRC_GRAY_ENC: assert property (p_src_gray_encoding)
    else $fatal(1, "SVA_FAIL A_FIFO_SRC_GRAY_ENC");

  property p_src_gray_single_bit;
    @(posedge src_clk_i) disable iff (!rst_ni || !src_reset_q[1])
    $past(src_reset_q[1]) |-> $onehot0(wgray ^ $past(wgray));
  endproperty
  A_FIFO_SRC_GRAY_STEP: assert property (p_src_gray_single_bit)
    else $fatal(1, "SVA_FAIL A_FIFO_SRC_GRAY_STEP");

  property p_dst_gray_encoding;
    @(posedge dst_clk_i) disable iff (!rst_ni || !dst_reset_q[1])
    rgray == ((rbin >> 1) ^ rbin);
  endproperty
  A_FIFO_DST_GRAY_ENC: assert property (p_dst_gray_encoding)
    else $fatal(1, "SVA_FAIL A_FIFO_DST_GRAY_ENC");

  property p_dst_gray_single_bit;
    @(posedge dst_clk_i) disable iff (!rst_ni || !dst_reset_q[1])
    $past(dst_reset_q[1]) |-> $onehot0(rgray ^ $past(rgray));
  endproperty
  A_FIFO_DST_GRAY_STEP: assert property (p_dst_gray_single_bit)
    else $fatal(1, "SVA_FAIL A_FIFO_DST_GRAY_STEP");

  property p_dst_stalled_stable;
    @(posedge dst_clk_i) disable iff (!rst_ni || !dst_reset_q[1])
    (dst_valid_o && !dst_ready_i) |=> (dst_valid_o && $stable(dst_data_o));
  endproperty
  A_FIFO_DST_STALLED_STABLE: assert property (p_dst_stalled_stable)
    else $fatal(1, "SVA_FAIL A_FIFO_DST_STALLED_STABLE");
endmodule

module kws_quiet_frame_gate_sva #(
  parameter int FIFO_DEPTH = 4
) (
  input logic clk_i,
  input logic rst_ni,
  input logic flush_i,
  input logic output_valid_o,
  input logic output_ready_i,
  input logic [63:0] output_data_o,
  input logic output_first_o,
  input logic output_last_o,
  input logic [31:0] output_frame_o,
  input logic output_restore_o,
  input logic [$clog2(FIFO_DEPTH+1)-1:0] count_q
);
  property p_gate_out_stable;
    @(posedge clk_i) disable iff (!rst_ni || flush_i)
    (output_valid_o && !output_ready_i) |=> (
      output_valid_o &&
      $stable(output_data_o) &&
      $stable(output_first_o) &&
      $stable(output_last_o) &&
      $stable(output_frame_o) &&
      $stable(output_restore_o)
    );
  endproperty
  A_QG_OUT_STABLE: assert property (p_gate_out_stable)
    else $fatal(1, "SVA_FAIL A_QG_OUT_STABLE");

  property p_gate_fifo_bound;
    @(posedge clk_i) disable iff (!rst_ni || flush_i)
    (count_q <= FIFO_DEPTH);
  endproperty
  A_QG_FIFO_BOUND: assert property (p_gate_fifo_bound)
    else $fatal(1, "SVA_FAIL A_QG_FIFO_BOUND");
endmodule

// 6. Execute Fabric B-01 regression guard: macro_err_valid_i MUST clear outstanding
//    flags on the next cycle with higher priority than issue pulses, preventing ST_DRAIN deadlock.
module abi2_execute_fabric_sva (
  input logic clk_i,
  input logic rst_ni,
  input logic flush_i,
  input logic hard_flush_i,
  input logic macro_err_valid_i,
  input logic macro_compute_outstanding_q,
  input logic macro_program_outstanding_q,
  input logic [2:0] state_q
);
  localparam logic [2:0] ST_IDLE = 3'd0;

  property p_macro_err_clears_compute_out;
    @(posedge clk_i) disable iff (!rst_ni || flush_i || hard_flush_i)
    macro_err_valid_i |=> (!macro_compute_outstanding_q && !macro_program_outstanding_q);
  endproperty
  A_FAB_MACRO_ERR_CLEARS_OUT: assert property (p_macro_err_clears_compute_out)
    else $fatal(1, "SVA_FAIL A_FAB_MACRO_ERR_CLEARS_OUT");

  property p_idle_no_macro_outstanding;
    @(posedge clk_i) disable iff (!rst_ni || flush_i || hard_flush_i)
    (state_q == ST_IDLE) |-> (!macro_compute_outstanding_q && !macro_program_outstanding_q);
  endproperty
  A_FAB_IDLE_NO_OUTSTANDING: assert property (p_idle_no_macro_outstanding)
    else $fatal(1, "SVA_FAIL A_FAB_IDLE_NO_OUTSTANDING");
endmodule

// 7. Resource Controller Isolation Guard: in step_q==29 (hardware isolation after side-effect bus error),
//    controller must NEVER issue further control bus requests or fabricate done_o/ACK.
module kws_soc_resource_ctrl_sva (
  input logic clk_i,
  input logic rst_ni,
  input logic [5:0] step_q,
  input logic req_valid_o,
  input logic done_o,
  input logic [31:0] error_o
);
  property p_iso_silent;
    @(posedge clk_i) disable iff (!rst_ni)
    (step_q == 6'd29) |-> (!req_valid_o && !done_o && error_o != 32'd0);
  endproperty
  A_RC_ISOLATION_SILENT: assert property (p_iso_silent)
    else $fatal(1, "SVA_FAIL A_RC_ISOLATION_SILENT");
endmodule

// 8. Stream Session PER Sleep Permission Guard: per_sleep_ok_o must NEVER assert during
//    cancellation, fault, or non-RUN lifecycle phases.
module kws_soc_stream_session_sva (
  input logic clk_i,
  input logic rst_ni,
  input logic [4:0] state_q,
  input logic abort_i,
  input logic quiesce_i,
  input logic soc_fault_i,
  input logic per_sleep_ok_o
);
  localparam logic [4:0] ST_RUN = 5'd12;

  property p_per_sleep_only_safe_run;
    @(posedge clk_i) disable iff (!rst_ni)
    per_sleep_ok_o |-> (state_q == ST_RUN && !abort_i && !quiesce_i && !soc_fault_i);
  endproperty
  A_SESS_PER_SLEEP_SAFE: assert property (p_per_sleep_only_safe_run)
    else $fatal(1, "SVA_FAIL A_SESS_PER_SLEEP_SAFE");
endmodule

module kws_str1_sva_binds;
  bind kws_stream_result_writer kws_stream_result_writer_sva #(.FIFO_BITS(FIFO_BITS)) u_kws_writer_sva (
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .req_valid_o(req_valid_o),
    .req_ready_i(req_ready_i),
    .req_write_o(req_write_o),
    .req_addr_o(req_addr_o),
    .req_beats_o(req_beats_o),
    .req_data_o(req_data_o),
    .req_strb_o(req_strb_o),
    .rsp_valid_i(rsp_valid_i),
    .rsp_resp_i(rsp_resp_i),
    .result_published_o(result_published_o),
    .result_pressure_o(result_pressure_o),
    .producer_o(producer_o),
    .state_q(state_q),
    .count_q(count_q),
    .slots_q(slots_q),
    .consumer_q(consumer_q),
    .final_q(final_q)
  );

  bind kws_soc_axi_transfer kws_soc_axi_transfer_sva u_kws_xfer_sva (
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .awaddr_o(awaddr_o),
    .araddr_o(araddr_o),
    .wdata_o(wdata_o),
    .awlen_o(awlen_o),
    .arlen_o(arlen_o),
    .wstrb_o(wstrb_o),
    .awvalid_o(awvalid_o),
    .arvalid_o(arvalid_o),
    .wvalid_o(wvalid_o),
    .wlast_o(wlast_o),
    .awready_i(awready_i),
    .arready_i(arready_i),
    .wready_i(wready_i)
  );

  bind kws_soc_ctrl_master kws_soc_ctrl_master_sva #(.PER_CLK_GATING_ENABLE(PER_CLK_GATING_ENABLE)) u_kws_ctrl_sva (
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .per_wake_req_o(per_wake_req_o),
    .rsp_valid_o(rsp_valid_o),
    .rsp_ready_i(rsp_ready_i),
    .awaddr_o(awaddr_o),
    .wdata_o(wdata_o),
    .araddr_o(araddr_o),
    .wstrb_o(wstrb_o),
    .awvalid_o(awvalid_o),
    .wvalid_o(wvalid_o),
    .arvalid_o(arvalid_o),
    .awready_i(awready_i),
    .wready_i(wready_i),
    .arready_i(arready_i),
    .state_q(state_q)
  );

  bind kws_i2s_async_fifo kws_i2s_async_fifo_sva #(.ADDR_BITS(ADDR_BITS)) u_kws_fifo_sva (
    .rst_ni(rst_ni),
    .src_clk_i(src_clk_i),
    .dst_clk_i(dst_clk_i),
    .src_valid_i(src_valid_i),
    .src_ready_o(src_ready_o),
    .dst_data_o(dst_data_o),
    .dst_valid_o(dst_valid_o),
    .dst_ready_i(dst_ready_i),
    .wbin(wbin),
    .rbin(rbin),
    .wgray(wgray),
    .rgray(rgray),
    .src_reset_q(src_reset_q),
    .dst_reset_q(dst_reset_q)
  );

  bind kws_quiet_frame_gate kws_quiet_frame_gate_sva #(.FIFO_DEPTH(FIFO_DEPTH)) u_kws_qgate_sva (
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .flush_i(flush_i),
    .output_valid_o(output_valid_o),
    .output_ready_i(output_ready_i),
    .output_data_o(output_data_o),
    .output_first_o(output_first_o),
    .output_last_o(output_last_o),
    .output_frame_o(output_frame_o),
    .output_restore_o(output_restore_o),
    .count_q(count_q)
  );

  bind abi2_execute_fabric abi2_execute_fabric_sva u_kws_fab_sva (
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .flush_i(flush_i),
    .hard_flush_i(hard_flush_i),
    .macro_err_valid_i(macro_err_valid_i),
    .macro_compute_outstanding_q(macro_compute_outstanding_q),
    .macro_program_outstanding_q(macro_program_outstanding_q),
    .state_q(state_q)
  );

  bind kws_soc_resource_ctrl kws_soc_resource_ctrl_sva u_kws_rc_sva (
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .step_q(step_q),
    .req_valid_o(req_valid_o),
    .done_o(done_o),
    .error_o(error_o)
  );

  bind kws_soc_stream_session kws_soc_stream_session_sva u_kws_sess_sva (
    .clk_i(clk_i),
    .rst_ni(rst_ni),
    .state_q(state_q),
    .abort_i(abort_i),
    .quiesce_i(quiesce_i),
    .soc_fault_i(soc_fault_i),
    .per_sleep_ok_o(per_sleep_ok_o)
  );
endmodule
