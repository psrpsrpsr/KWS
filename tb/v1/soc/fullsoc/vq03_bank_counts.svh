  // One row per completed source frame. State/weight accesses count byte-wide
  // bank enables. Parameter SRAM counts one 128-bit row per accepted request.
  `define CORE `VNPU.u_core
  longint unsigned sr=0, swr=0, restore_bytes=0, wt=0, par=0, lut=0, load_w=0, load_p=0;
  integer input_tag=-1;
  always @(posedge npu_soc_clk_o) if(npu_soc_rst_no) begin
    if (`CORE.ctrl_input_valid && `CORE.ctrl_input_ready) input_tag=`CORE.ctrl_input_frame;
    if (`CORE.u_model.weight_load_accept) load_w+=$countones(`CORE.u_model.weight_load_strb_i);
    if (`CORE.u_model.parameter_load_accept) load_p++;
    if (`CORE.u_state.read_fire && !`CORE.u_state.rd_bad) sr+=$countones(`CORE.u_state.rd_lanes_i);
    if (`CORE.u_state.write_fire && !`CORE.u_state.wr_bad) begin
      if (`CORE.restore_owner) restore_bytes+=$countones(`CORE.u_state.wr_lanes_i);
      else swr+=$countones(`CORE.u_state.wr_lanes_i);
    end
    if (`CORE.u_model.weight_req_accept) wt+=16;
    if (`CORE.u_model.parameter_req_accept) par++;
    if (`CORE.u_model.lut_req_accept && `CORE.u_model.lut_req_in_bounds) lut++;
    if (`CORE.trace_frame_commit_o) begin
      $display("BANK %0d %0d %0d %0d %0d %0d %0d %0d %0d",input_tag,sr,swr,restore_bytes,wt,par,lut,load_w,load_p);
      sr=0;swr=0;restore_bytes=0;wt=0;par=0;lut=0;load_w=0;load_p=0;
    end
  end
  `undef CORE
