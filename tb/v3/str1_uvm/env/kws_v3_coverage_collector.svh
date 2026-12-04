// =============================================================================
// UVM Component: Multi-Dimensional Cross Functional Coverage Collector (V3 Sign-off)
// =============================================================================

`uvm_analysis_imp_decl(_cv_axil)
`uvm_analysis_imp_decl(_cv_cu)

class kws_v3_coverage_collector extends uvm_component;
  `uvm_component_utils(kws_v3_coverage_collector)

  uvm_analysis_imp_cv_axil #(abi2_uvm_axil_observation, kws_v3_coverage_collector) axil_imp;
  uvm_analysis_imp_cv_cu   #(kws_v3_cu_obs_item,        kws_v3_coverage_collector) cu_imp;

  typedef enum int {
    CSR_AP_BASE_RO    = 0,
    CSR_AP_IRQ_SVC    = 1,
    CSR_AP_BATCH_CFG  = 2,
    CSR_AP_FINITE_REJ = 3,
    CSR_AP_PORTAL     = 4,
    CSR_AP_EXT_ID     = 5
  } csr_aperture_e;

  typedef enum int {
    SESS_OUT_CLEAN_OK   = 0,
    SESS_OUT_REJECT_ID  = 1,
    SESS_OUT_REJECT_DSC = 2,
    SESS_OUT_PCM_ERR    = 3,
    SESS_OUT_AXI_ERR    = 4,
    SESS_OUT_CORE_ERR   = 5,
    SESS_OUT_RES_ERR    = 6,
    SESS_OUT_ABORT_OK   = 7,
    SESS_OUT_RING_FULL  = 8
  } sess_outcome_e;

  covergroup cg_v3_csr_aperture with function sample(csr_aperture_e ap, bit is_wr, bit is_err);
    option.per_instance = 1;
    cp_ap  : coverpoint ap;
    cp_wr  : coverpoint is_wr;
    cp_err : coverpoint is_err;
    cx_ap_rw : cross cp_ap, cp_wr;
  endgroup

  covergroup cg_v3_session_multicross with function sample(sess_outcome_e outc, bit bp_on, bit per_gated);
    option.per_instance = 1;
    cp_outcome : coverpoint outc;
    cp_bp      : coverpoint bp_on;
    cp_per     : coverpoint per_gated;
    cx_outc_bp_per : cross cp_outcome, cp_bp, cp_per;
  endgroup

  covergroup cg_v3_rc_fault_modes with function sample(kws_v3_rc_fault_mode_e m);
    option.per_instance = 1;
    cp_rc_mode : coverpoint m;
  endgroup

  bit active_bp_mode  = 1'b0;
  bit active_per_mode = 1'b1;

  function new(string name, uvm_component parent);
    super.new(name, parent);
    axil_imp = new("axil_imp", this);
    cu_imp   = new("cu_imp", this);
    cg_v3_csr_aperture       = new();
    cg_v3_session_multicross = new();
    cg_v3_rc_fault_modes     = new();
  endfunction

  function void sample_rc_mode(kws_v3_rc_fault_mode_e m);
    cg_v3_rc_fault_modes.sample(m);
  endfunction

  virtual function void write_cv_axil(abi2_uvm_axil_observation obs);
    if (obs.event_kind == AXIL_RESPONSE_HANDSHAKE) begin
      csr_aperture_e ap;
      if (obs.addr == 12'h010 || obs.addr == 12'h014) ap = CSR_AP_IRQ_SVC;
      else if (obs.addr == 12'h078 || obs.addr == 12'h07c) ap = CSR_AP_BATCH_CFG;
      else if ((obs.addr >= 12'h100 && obs.addr < 12'h800) || obs.addr == 12'h004 ||
               (obs.addr >= 12'h018 && obs.addr <= 12'h028)) ap = CSR_AP_FINITE_REJ;
      else if (obs.addr >= 12'h800 && obs.addr < 12'h900) ap = CSR_AP_PORTAL;
      else if (obs.addr >= 12'h900) ap = CSR_AP_EXT_ID;
      else ap = CSR_AP_BASE_RO;
      cg_v3_csr_aperture.sample(ap, obs.write, (obs.rsp != 2'b00));
    end
  endfunction

  virtual function void write_cv_cu(kws_v3_cu_obs_item obs);
    if (obs.kind == CU_OBS_RESULT) begin
      sess_outcome_e outc;
      case (obs.result_error)
        kws_soc_pkg::ERR_NONE:       outc = SESS_OUT_CLEAN_OK;
        kws_soc_pkg::ERR_IDENTITY:   outc = SESS_OUT_REJECT_ID;
        kws_soc_pkg::ERR_DESCRIPTOR,
        kws_soc_pkg::ERR_ADDRESS,
        kws_soc_pkg::ERR_FORMAT:     outc = SESS_OUT_REJECT_DSC;
        kws_soc_pkg::ERR_PCM:        outc = SESS_OUT_PCM_ERR;
        kws_soc_pkg::ERR_AXI,
        kws_soc_pkg::ERR_PROTOCOL:   outc = SESS_OUT_AXI_ERR;
        kws_soc_pkg::ERR_CORE:       outc = SESS_OUT_CORE_ERR;
        kws_soc_pkg::ERR_RESOURCE:   outc = SESS_OUT_RES_ERR;
        kws_soc_pkg::ERR_RING_FULL:  outc = SESS_OUT_RING_FULL;
        default:                     outc = SESS_OUT_ABORT_OK;
      endcase
      cg_v3_session_multicross.sample(outc, active_bp_mode, active_per_mode);
    end
  endfunction
endclass
