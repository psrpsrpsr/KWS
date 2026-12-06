  // All SEG timestamps use picoseconds in the enclosing 1ns/1ps bench.
  `define VNPU `SOC.i_soc_interconnect_wrap.i_npu.i_npu
  integer observed_label=-1, observed_frame=-1;
  always @(posedge npu_soc_clk_o) if(npu_soc_rst_no) begin
    if(`VNPU.stream_result_published)
      $display("SEG PUB %0d %0d",`VNPU.stream_producer,$rtoi(0)+longint'($realtime*1000.0));
    if(`VNPU.u_csr.stream_notify)
      $display("SEG NOTIFY %0d",longint'($realtime*1000.0));
    if(`SOC.fc_subsystem_i.core_irq_ack)
      $display("SEG ACK %0d",longint'($realtime*1000.0));
    if(`SOC.s_lint_fc_data_bus.req && `SOC.s_lint_fc_data_bus.gnt && !`SOC.s_lint_fc_data_bus.wen)
      case(`SOC.s_lint_fc_data_bus.add)
        32'h1c010140: observed_label=`SOC.s_lint_fc_data_bus.wdata;
        32'h1c010144: observed_frame=`SOC.s_lint_fc_data_bus.wdata;
        32'h1c01013c: if(`SOC.s_lint_fc_data_bus.wdata!=0)
          $display("SEG CMD %0d %0d %0d %0d",`SOC.s_lint_fc_data_bus.wdata,observed_label,observed_frame,longint'($realtime*1000.0));
      endcase
  end
  always @(negedge `SOC.fc_subsystem_i.FC_CORE.FC_CORE_i.core_sleep_o)
    if(npu_soc_rst_no)$display("SEG AWAKE %0d",longint'($realtime*1000.0));
  always @(posedge `VNPU.irq_o)
    if(npu_soc_rst_no)$display("SEG IRQ %0d",longint'($realtime*1000.0));
  `undef VNPU
