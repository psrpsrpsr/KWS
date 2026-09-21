// Deliberately narrow recovery support: no in-flight configuration operation.
// Flush preserves published/staged configuration, but advances transaction epoch.
class abi2_uvm_flush_config extends abi2_uvm_config_collector;
  `uvm_component_utils(abi2_uvm_flush_config)
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void quiescent_flush(int unsigned new_epoch);
    if(pending_count()!=0 || new_epoch<=epoch)
      `uvm_fatal("FLUSH_SCOPE","only quiescent configuration flush is supported")
    epoch=new_epoch;
  endfunction
endclass

class abi2_uvm_flush_bridge extends abi2_uvm_w2_csr_bridge;
  `uvm_component_utils(abi2_uvm_flush_bridge)
  uvm_analysis_imp#(abi2_uvm_axil_observation,abi2_uvm_flush_bridge) recovery_imp;
  abi2_uvm_job_scoreboard jobs;
  int flushes;
  function new(string name,uvm_component parent); super.new(name,parent); recovery_imp=new("recovery_imp",this); endfunction
  function void write(abi2_uvm_axil_observation item);
    abi2_uvm_flush_config shadow;
    if(item.event_kind==AXIL_RESET && vif.monitor_cb.rst_ni===1 && vif.monitor_cb.flush_i===1) begin
      if(!$cast(shadow,collector) || jobs==null) `uvm_fatal("FLUSH_CFG","missing recovery components")
      if(jobs.pending_count()!=0) `uvm_fatal("FLUSH_SCOPE","this scenario requires an already reported fault")
      shadow.quiescent_flush(item.epoch); jobs.common_reset(item.epoch); flushes++;
    end else super.write(item);
  endfunction
endclass

class abi2_uvm_flush_lifecycle extends abi2_uvm_missing_last_collector;
  `uvm_component_utils(abi2_uvm_flush_lifecycle)
  uvm_analysis_imp_ml_axi#(abi2_uvm_axi_observation,abi2_uvm_flush_lifecycle) recovery_axi_imp;
  uvm_analysis_imp_ml_candidate#(abi2_uvm_job_request,abi2_uvm_flush_lifecycle) recovery_candidate_imp;
  int recovered;
  function new(string name,uvm_component parent);
    super.new(name,parent); recovery_axi_imp=new("recovery_axi_imp",this);
    recovery_candidate_imp=new("recovery_candidate_imp",this);
  endfunction
  function void write_ml_axi(abi2_uvm_axi_observation item);
    if(item.kind==ABI2_MEM_RESET) begin
      verify(terminal && completed==1 && reads==16 && late_seen==0 && recovered==0,
             "flush outside reported missing-last ownership");
      recovered++; return;
    end
    super.write_ml_axi(item);
  endfunction
  function void write_ml_candidate(abi2_uvm_job_request item);
    if(terminal && recovered==1) begin second=1; success_collector.write_w3_candidate(item); end
    else super.write_ml_candidate(item);
  endfunction
  function int pending_count(); return job!=null && (!terminal || recovered!=1); endfunction
endclass
