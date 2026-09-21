`uvm_analysis_imp_decl(_paramfault_candidate)
`uvm_analysis_imp_decl(_paramfault_accepted)
`uvm_analysis_imp_decl(_paramfault_axi)
`uvm_analysis_imp_decl(_paramfault_csr)
`uvm_analysis_imp_decl(_paramfault_status)
class abi2_uvm_paramfault_collector extends uvm_component;
  `uvm_component_utils(abi2_uvm_paramfault_collector)
  uvm_analysis_imp_paramfault_candidate#(abi2_uvm_job_request,abi2_uvm_paramfault_collector) candidate_imp;
  uvm_analysis_imp_paramfault_accepted#(abi2_uvm_job_request,abi2_uvm_paramfault_collector) accepted_imp;
  uvm_analysis_imp_paramfault_axi#(abi2_uvm_axi_observation,abi2_uvm_paramfault_collector) axi_imp;
  uvm_analysis_imp_paramfault_csr#(abi2_uvm_axil_observation,abi2_uvm_paramfault_collector) csr_imp;
  uvm_analysis_imp_paramfault_status#(abi2_uvm_w3_status_event,abi2_uvm_paramfault_collector) status_imp;
  uvm_analysis_port#(abi2_uvm_job_result) actual_ap;
  abi2_uvm_w3_actual_collector success_collector;
  abi2_uvm_job_request job;
  abi2_uvm_job_result result;
  int checks,accepted,completed,irq_rises,index;
  bit confirmed,terminal,irq_seen,status_seen,error_seen,jobid_seen,previous_irq,success_mode;
  function new(string name,uvm_component parent);
    super.new(name,parent); candidate_imp=new("candidate_imp",this); accepted_imp=new("accepted_imp",this);
    axi_imp=new("axi_imp",this); csr_imp=new("csr_imp",this); status_imp=new("status_imp",this);
    actual_ap=new("actual_ap",this);
  endfunction
  function void verify(logic ok,string message);
    checks++; if(ok!==1) `uvm_error("PARAM_ACTUAL",message)
  endfunction
  function void write_paramfault_candidate(abi2_uvm_job_request item);
    if(completed==12) begin success_mode=1; success_collector.write_w3_candidate(item); return; end
    verify(job==null || terminal,"new START overlaps failed task");
    index=(completed%3==0)?0:((completed%3==1)?34:68);
    job=abi2_uvm_job_request::type_id::create("observed_job"); job.copy(item);
    result=abi2_uvm_job_result::type_id::create("observed_failure");
    result.request=abi2_uvm_job_request::type_id::create("identity"); result.request.copy(item);
    result.output_addr=item.output_addr; result.output_bytes=new[0];
    terminal=0; confirmed=0; irq_seen=0; status_seen=0; error_seen=0; jobid_seen=0;
  endfunction
  function void write_paramfault_accepted(abi2_uvm_job_request item);
    accepted++;
    if(success_mode) begin success_collector.write_w3_accepted(item); return; end
    verify(job!=null && !confirmed,"missing/duplicate candidate");
    if(job==null) return;
    verify(job.key()==item.key(),"acceptance identity mismatch");
    job.copy(item); result.request.copy(item); confirmed=1;
  endfunction
  function void write_paramfault_axi(abi2_uvm_axi_observation item);
    if(success_mode) begin success_collector.write_w3_axi(item); return; end
    // Current DMA waits for post-paramfault input readiness before issuing AR.
    verify(0,"unexpected payload/reset during paramfault failure");
  endfunction
  function void publish_if_complete();
    if(terminal || !(confirmed && irq_seen && status_seen && error_seen && jobid_seen)) return;
    result.terminal_count=1; terminal=1; completed++; actual_ap.write(result);
    $display("ABI2_PARAM_FAILURE case=%0d index=%0d accepted=1 error=13 detail=05 AR=0 AW=0 terminal=1",completed-1,index);
  endfunction
  function void write_paramfault_status(abi2_uvm_w3_status_event item);
    if(success_mode) begin success_collector.write_w3_status(item); return; end
    verify(!$isunknown({item.busy,item.irq,item.core_done}),"unknown status");
    if(item.irq && !previous_irq) begin
      verify(job!=null && confirmed && !terminal && item.busy===0,"unowned/duplicate/busy error IRQ");
      irq_seen=1; irq_rises++; result.completion_cycle=item.cycle;
    end
    previous_irq=item.irq; publish_if_complete();
  endfunction
  function void write_paramfault_csr(abi2_uvm_axil_observation item);
    if(success_mode) begin success_collector.write_w3_csr(item); return; end
    if(item.event_kind!=AXIL_RESPONSE_VISIBLE || item.rsp!==0 || item.write || job==null || terminal) return;
    case(item.addr)
      'h008: if(item.data_read[2:1]!=0) begin
        verify(item.data_read===32'h1d4,"failed paramfault not idle ERROR+IRQ");
        result.success=item.data_read[1]; status_seen=1;
      end
      'h00c: begin
        verify(item.data_read[31:24]===8'h05 && item.data_read[15:8]===index,"wrong paramfault detail/index");
        result.error_code=item.data_read[7:0]; error_seen=1;
      end
      'h028: begin verify(item.data_read[15:0]===job.job_id,"wrong failure job ID"); jobid_seen=1; end
      default: begin end
    endcase
    publish_if_complete();
  endfunction
  function int pending_count(); return (job!=null && !terminal)?1:0; endfunction
endclass
