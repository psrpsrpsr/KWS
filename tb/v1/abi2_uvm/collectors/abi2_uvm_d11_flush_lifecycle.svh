// D11 common recovery after one reported fault, without a matching late LAST.
// Configuration is quiescent; the existing flush bridge preserves publication.
class abi2_uvm_d11_flush_lifecycle extends abi2_uvm_d11_fault_collector;
  `uvm_component_utils(abi2_uvm_d11_flush_lifecycle)
  uvm_analysis_imp_d11_axi#(abi2_uvm_axi_observation,abi2_uvm_d11_flush_lifecycle) recovery_axi_imp;
  uvm_analysis_imp_d11_candidate#(abi2_uvm_job_request,abi2_uvm_d11_flush_lifecycle) recovery_candidate_imp;
  int recovered;
  function new(string name,uvm_component parent);
    super.new(name,parent); recovery_axi_imp=new("recovery_axi_imp",this);
    recovery_candidate_imp=new("recovery_candidate_imp",this);
  endfunction
  function void write_d11_axi(abi2_uvm_axi_observation item);
    if(item.kind==ABI2_MEM_RESET) begin
      verify(terminal && completed==1 && reads==16 && late_seen==0 &&
             wrong_seen==0 && recovered==0,"flush outside reported D11 ownership");
      recovered++; return;
    end
    super.write_d11_axi(item);
  endfunction
  function void write_d11_candidate(abi2_uvm_job_request item);
    if(terminal && recovered==1) begin second=1; success_collector.write_w3_candidate(item); end
    else super.write_d11_candidate(item);
  endfunction
  function int pending_count(); return job!=null && (!terminal || recovered!=1); endfunction
endclass
