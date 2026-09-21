class abi2_uvm_d08_shadow extends abi2_uvm_config_collector;
  `uvm_component_utils(abi2_uvm_d08_shadow)
  int flushes;
  bit armed,effect_expected;
  logic [11:0] target;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void reconcile(int new_epoch);
    if(!armed || pending.num()!=1 || candidates.num()!=0 || new_epoch<=epoch)
      `uvm_fatal("D08_SHADOW","flush outside exact one-config scenario")
    foreach(pending[k]) begin
      verify(pending[k].write && pending[k].addr===target,"D08_TARGET","wrong cancelled request");
      // Scenario policy was fixed before stimulus. Observed response already
      // applies a successful write; never apply the same COMMIT twice.
      verify(!visible[k] || effect_expected,"D08_BOUNDARY","visible response before pre-publication flush");
      if(effect_expected && !visible[k]) apply_write(pending[k]);
    end
    cancelled_requests+=pending.num(); pending.delete(); visible.delete();
    epoch=new_epoch; flushes++; armed=0;
  endfunction
endclass

class abi2_uvm_d08_csr extends abi2_uvm_csr_scoreboard;
  `uvm_component_utils(abi2_uvm_d08_csr)
  uvm_analysis_imp#(abi2_uvm_axil_observation,abi2_uvm_d08_csr) recovery_imp;
  bit armed;
  int cancelled,cancelled_visible;
  function new(string name,uvm_component parent); super.new(name,parent); recovery_imp=new("recovery_imp",this); endfunction
  function void write(abi2_uvm_axil_observation item);
    if(item.event_kind==AXIL_RESET && armed) begin
      verify(pending!=null && intent_q.size()==0,"D08_INTENT","wrong cancelled intent count");
      if(pending!=null) begin cancelled++; if(visible) cancelled_visible++; end
      pending=null; visible=0; armed=0;
    end else super.write(item);
  endfunction
endclass

`uvm_analysis_imp_decl(_d08_axi)
class abi2_uvm_d08_bridge extends uvm_component;
  `uvm_component_utils(abi2_uvm_d08_bridge)
  uvm_analysis_imp#(abi2_uvm_axil_observation,abi2_uvm_d08_bridge) observed_imp;
  uvm_analysis_imp_d08_axi#(abi2_uvm_axi_observation,abi2_uvm_d08_bridge) axi_imp;
  abi2_uvm_d08_shadow shadow;
  abi2_uvm_job_scoreboard jobs;
  abi2_uvm_w3_actual_collector actual;
  virtual abi2_uvm_axil_if vif;
  int bus_flushes;
  function new(string name,uvm_component parent);
    super.new(name,parent); observed_imp=new("observed_imp",this); axi_imp=new("axi_imp",this);
  endfunction
  function void write(abi2_uvm_axil_observation item);
    if(item.event_kind==AXIL_RESET) begin
      if(vif.monitor_cb.rst_ni===0) shadow.reset_state(item.epoch);
      else begin
        if(vif.monitor_cb.flush_i!==1 || jobs.pending_count()!=0 || actual.job!=null)
          `uvm_fatal("D08_SCOPE","not a common config-only flush")
        shadow.reconcile(item.epoch); jobs.common_reset(item.epoch);
      end
    end else shadow.write(item);
  endfunction
  function void write_d08_axi(abi2_uvm_axi_observation item);
    if(item.kind==ABI2_MEM_RESET) begin
      if(actual.job!=null) `uvm_fatal("D08_SCOPE","job outstanding during config flush")
      bus_flushes++;
    end else actual.write_w3_axi(item);
  endfunction
endclass
