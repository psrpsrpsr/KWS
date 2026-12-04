// =============================================================================
// UVM Component: STR1 Protocol & Ownership Invariant Checker
// Checks CSR finite-aperture SLVERR rules, 4 KiB AXI boundaries, and CU invariants.
// =============================================================================

`uvm_analysis_imp_decl(_pc_axil)
`uvm_analysis_imp_decl(_pc_cu)
`uvm_analysis_imp_decl(_pc_axi)

class kws_v3_protocol_checker extends uvm_component;
  `uvm_component_utils(kws_v3_protocol_checker)

  uvm_analysis_imp_pc_axil #(abi2_uvm_axil_observation, kws_v3_protocol_checker) axil_imp;
  uvm_analysis_imp_pc_cu   #(kws_v3_cu_obs_item,        kws_v3_protocol_checker) cu_imp;
  uvm_analysis_imp_pc_axi  #(abi2_uvm_axi_observation,  kws_v3_protocol_checker) axi_imp;

  bit stream_task_active = 1'b0;
  int unsigned protocol_checks = 0;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    axil_imp = new("axil_imp", this);
    cu_imp   = new("cu_imp", this);
    axi_imp  = new("axi_imp", this);
  endfunction

  function void pcheck(bit ok, string msg);
    protocol_checks++;
    if (!ok) `uvm_error("V3_PROTO_CHK", msg)
  endfunction

  virtual function void write_pc_axil(abi2_uvm_axil_observation obs);
    if (obs.event_kind == AXIL_RESET) begin
      stream_task_active = 1'b0;
      return;
    end
    if (obs.event_kind == AXIL_RESPONSE_HANDSHAKE) begin
      // Legacy descriptor aperture [0x100..0x7FC] must ALWAYS return SLVERR in V3 STR1-only!
      if (obs.addr >= 12'h100 && obs.addr < 12'h800) begin
        pcheck(obs.rsp === 2'b10,
          $sformatf("Finite aperture addr=0x%03h must return SLVERR, got=%b", obs.addr, obs.rsp));
      end
      // Legacy finite START / addr writes must return SLVERR in V3 STR1-only!
      if (obs.write && (obs.addr == 12'h004 || (obs.addr >= 12'h018 && obs.addr <= 12'h028))) begin
        pcheck(obs.rsp === 2'b10,
          $sformatf("Finite CSR write addr=0x%03h must return SLVERR, got=%b", obs.addr, obs.rsp));
      end
      // While STR1 owns datapath, non-IRQ writes must be blocked with SLVERR!
      if (obs.write && stream_task_active && obs.addr != 12'h010 && obs.addr != 12'h014) begin
        pcheck(obs.rsp === 2'b10,
          $sformatf("Active STR1 must block config write addr=0x%03h with SLVERR, got=%b", obs.addr, obs.rsp));
      end
    end
  endfunction

  virtual function void write_pc_cu(kws_v3_cu_obs_item obs);
    if (obs.kind == CU_OBS_RESET) stream_task_active = 1'b0;
    else if (obs.kind == CU_OBS_TASK_ACCEPT) stream_task_active = 1'b1;
    else if (obs.kind == CU_OBS_RESULT) stream_task_active = 1'b0;
  endfunction

  virtual function void write_pc_axi(abi2_uvm_axi_observation obs);
    if (obs.kind == ABI2_MEM_AR || obs.kind == ABI2_MEM_AW) begin
      pcheck(obs.addr[2:0] === 3'b000, "64-bit AXI address must be 8-byte aligned");
      pcheck(int'(obs.addr[11:0]) + (int'(obs.len) + 1) * 8 <= 4096, "AXI burst crossed 4 KiB boundary");
    end
  endfunction
endclass
