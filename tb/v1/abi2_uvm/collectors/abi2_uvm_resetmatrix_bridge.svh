// Common recovery is authorized only by passive AXIL reset observation.
// Configuration is quiescent; job cancellation is distinct from a completion.
class abi2_uvm_resetmatrix_config extends abi2_uvm_config_collector;
  `uvm_component_utils(abi2_uvm_resetmatrix_config)
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void preserve_flush(int unsigned new_epoch);
    if(pending_count()!=0 || new_epoch<=epoch) `uvm_fatal("RESET_SCOPE","nonquiescent config or stale epoch")
    epoch=new_epoch;
  endfunction
endclass
class abi2_uvm_resetmatrix_bridge extends uvm_component;
  `uvm_component_utils(abi2_uvm_resetmatrix_bridge)
  uvm_analysis_imp#(abi2_uvm_axil_observation,abi2_uvm_resetmatrix_bridge) observed_imp;
  abi2_uvm_resetmatrix_config config_shadow;
  abi2_uvm_job_scoreboard jobs;
  virtual abi2_uvm_axil_if vif;
  int recoveries,por;
  function new(string name,uvm_component parent); super.new(name,parent); observed_imp=new("observed_imp",this); endfunction
  function void write(abi2_uvm_axil_observation item);
    if(item.event_kind!=AXIL_RESET) begin config_shadow.write(item); return; end
    if(vif.monitor_cb.rst_ni!==0 && vif.monitor_cb.flush_i!==1)
      `uvm_fatal("RESET_KIND","cancellation without observed common reset/flush")
    if(por==0) begin
      if(vif.monitor_cb.rst_ni!==0 || item.epoch!=1 || jobs.pending_count()!=0)
        `uvm_fatal("RESET_POR","unexpected initial reset")
      por++; config_shadow.reset_state(item.epoch); return;
    end
    if(config_shadow.pending_count()!=0 || jobs.pending_count()!=1 || jobs.matched!=0 || recoveries!=0)
      `uvm_fatal("RESET_SCOPE","not exactly one pending expected job with quiescent config")
    if(vif.monitor_cb.rst_ni===0) config_shadow.reset_state(item.epoch);
    else config_shadow.preserve_flush(item.epoch);
    jobs.common_reset(item.epoch); recoveries++;
  endfunction
endclass
