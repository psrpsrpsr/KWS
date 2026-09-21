// Configuration-only hard recovery: cancellation follows passive reset
// observation, never sequence intent or an invented successful response.
class abi2_uvm_configreset_shadow extends abi2_uvm_d08_shadow;
  `uvm_component_utils(abi2_uvm_configreset_shadow)
  int hard_resets;
  function new(string name,uvm_component parent);super.new(name,parent);endfunction
  function void cancel_config(int new_epoch);
    if(!armed || pending.num()!=1 || candidates.num()!=0 || new_epoch<=epoch)
      `uvm_fatal("CONFIGRESET_SCOPE","not exactly one accepted config request")
    foreach(pending[k])
      verify(pending[k].write && pending[k].addr===target,"CONFIGRESET_TARGET","wrong cancelled request");
    reset_state(new_epoch); hard_resets++; armed=0;
  endfunction
endclass
class abi2_uvm_configreset_bridge extends uvm_component;
  `uvm_component_utils(abi2_uvm_configreset_bridge)
  uvm_analysis_imp#(abi2_uvm_axil_observation,abi2_uvm_configreset_bridge) observed_imp;
  uvm_analysis_imp_d08_axi#(abi2_uvm_axi_observation,abi2_uvm_configreset_bridge) axi_imp;
  abi2_uvm_configreset_shadow shadow;
  abi2_uvm_job_scoreboard jobs;
  abi2_uvm_w3_actual_collector actual;
  virtual abi2_uvm_axil_if vif;
  int bus_resets,por;
  function new(string name,uvm_component parent);
    super.new(name,parent);observed_imp=new("observed_imp",this);axi_imp=new("axi_imp",this);
  endfunction
  function void write(abi2_uvm_axil_observation item);
    if(item.event_kind!=AXIL_RESET) begin shadow.write(item);return;end
    if(vif.monitor_cb.rst_ni!==0 || jobs.pending_count()!=0 || actual.job!=null)
      `uvm_fatal("CONFIGRESET_SCOPE","not an observed common configuration-only hard reset")
    if(por==0) begin
      if(item.epoch!=1 || shadow.armed) `uvm_fatal("CONFIGRESET_POR","invalid initial reset")
      shadow.reset_state(item.epoch);por++;return;
    end
    shadow.cancel_config(item.epoch);jobs.common_reset(item.epoch);
  endfunction
  function void write_d08_axi(abi2_uvm_axi_observation item);
    if(item.kind==ABI2_MEM_RESET) begin
      if(actual.job!=null) `uvm_fatal("CONFIGRESET_SCOPE","job outstanding during config reset")
      bus_resets++;
    end else actual.write_w3_axi(item);
  endfunction
endclass
