// D09/D11: retain first fault and reject wrong-ID late-LAST as retirement.
// Component: fixed two-job lifecycle checker. First job is explicitly aborted
// either during the first 16-beat R burst or after all input R beats, before
// any output AW. Second uses the unchanged W3 numerical actual collector.
// The expected first-job size is scenario policy, never learned from DUT data.
`uvm_analysis_imp_decl(_d11_candidate)
`uvm_analysis_imp_decl(_d11_accepted)
`uvm_analysis_imp_decl(_d11_expected)
`uvm_analysis_imp_decl(_d11_axi)
`uvm_analysis_imp_decl(_d11_csr)
`uvm_analysis_imp_decl(_d11_status)
class abi2_uvm_d11_fault_collector extends uvm_component;
  `uvm_component_utils(abi2_uvm_d11_fault_collector)
  uvm_analysis_imp_d11_candidate#(abi2_uvm_job_request,abi2_uvm_d11_fault_collector) candidate_imp;
  uvm_analysis_imp_d11_accepted#(abi2_uvm_job_request,abi2_uvm_d11_fault_collector) accepted_imp;
  uvm_analysis_imp_d11_expected#(abi2_uvm_job_result,abi2_uvm_d11_fault_collector) expected_imp;
  uvm_analysis_imp_d11_axi#(abi2_uvm_axi_observation,abi2_uvm_d11_fault_collector) axi_imp;
  uvm_analysis_imp_d11_csr#(abi2_uvm_axil_observation,abi2_uvm_d11_fault_collector) csr_imp;
  uvm_analysis_imp_d11_status#(abi2_uvm_w3_status_event,abi2_uvm_d11_fault_collector) status_imp;
  uvm_analysis_port#(abi2_uvm_job_result) expected_ap,actual_ap;
  abi2_uvm_w3_actual_collector success_collector;
  abi2_uvm_job_request job;
  abi2_uvm_job_result result;
  int unsigned checks,accepted,predicted,reads,reserved,abort_requests,completed,irq_rises;
  bit read_burst_mode=1;
  int late_seen,wrong_seen,error_rechecks;
  int unsigned drain_reads;
  longint unsigned final_read_cycle;
  bit confirmed,aborted,irq_seen,status_seen,error_seen,jobid_seen,terminal,second,previous_irq;
  function new(string name,uvm_component parent);
    super.new(name,parent);
    candidate_imp=new("candidate_imp",this); accepted_imp=new("accepted_imp",this);
    expected_imp=new("expected_imp",this); axi_imp=new("axi_imp",this);
    csr_imp=new("csr_imp",this); status_imp=new("status_imp",this);
    expected_ap=new("expected_ap",this); actual_ap=new("actual_ap",this);
  endfunction
  function void verify(logic ok,string message);
    checks++; if(ok!==1'b1) `uvm_error("D11_FAULT",message)
  endfunction
  function void write_d11_candidate(abi2_uvm_job_request item);
    if(terminal && late_seen==1) begin second=1; success_collector.write_w3_candidate(item); return; end
    // A busy rejected START must not replace the owned cancellation job.
    // An erroneously accepted duplicate is still rejected by accepted_imp.
    if(job!=null) return;
    job=abi2_uvm_job_request::type_id::create("abort_identity"); job.copy(item);
    result=abi2_uvm_job_result::type_id::create("abort_actual");
    result.request=abi2_uvm_job_request::type_id::create("identity"); result.request.copy(item);
    result.output_addr=item.output_addr; result.output_bytes=new[0];
  endfunction
  function void write_d11_accepted(abi2_uvm_job_request item);
    accepted++;
    if(second) begin success_collector.write_w3_accepted(item); return; end
    verify(job!=null && !confirmed,"missing/duplicate first acceptance");
    if(job==null) return;
    verify(job.key()==item.key(),"accepted identity differs from candidate");
    job.copy(item); result.request.copy(item); confirmed=1;
  endfunction
  function void write_d11_expected(abi2_uvm_job_result item);
    abi2_uvm_job_result expected_result;
    predicted++;
    expected_result=abi2_uvm_job_result::type_id::create("lifecycle_expected"); expected_result.copy(item);
    // Oracle policy is fixed by the scenario, never by DUT outcome/WDATA.
    // The upstream independent fixture reference still binds the full image.
    if(predicted==1) begin
      expected_result.success=0; expected_result.error_code=8'h05;
      expected_result.input_beats=read_burst_mode?16:505; expected_result.output_beats=0;
      expected_result.output_bytes=new[0];
    end
    expected_ap.write(expected_result);
  endfunction
  function void write_d11_axi(abi2_uvm_axi_observation item);
    if(second) begin success_collector.write_w3_axi(item); return; end
    if(terminal && item.kind==ABI2_MEM_R) begin
      if(item.id===1) begin
        verify(wrong_seen==0 && late_seen==0 && item.addr===job.input_addr+128 &&
               item.last===1 && item.resp===0,"wrong-ID policy mismatch");
        wrong_seen++; return;
      end
      verify(wrong_seen==1 && item.id===0 && late_seen==0 && item.addr===job.input_addr+136 &&
             item.last===1 && item.resp===0,"wrong/duplicate matching late RLAST");
      late_seen++; return;
    end
    verify(job!=null && !terminal,"DMA without first-job ownership");
    if(job==null || terminal) return;
    case(item.kind)
      ABI2_MEM_AR: begin
        verify(!aborted && item.addr===job.input_addr+reserved*8,"wrong/new AR after abort");
        reserved+=int'(item.len)+1; verify(reserved<=(read_burst_mode?16:505),"excess AR reservation");
      end
      ABI2_MEM_R: begin
        verify(item.addr===job.input_addr+reads*8 && reads<(read_burst_mode?16:505),"wrong R address/count");
        verify(item.id===((reads==15)?1:0) && item.last===(reads==15) && item.resp===0,"normal-read wrong-RID scenario unexpected response");
        if(reads==15) begin aborted=1; abort_requests++; end
        for(int i=0;i<8;i++) verify(item.data[i*8+:8]===job.input_bytes.get(item.addr+i),"input differs from frozen reference");
        reads++; result.input_beats++; final_read_cycle=item.cycle;
        if(aborted) drain_reads++;
      end
      default: verify(0,"unexpected write/reset in compute-abort job");
    endcase
  endfunction
  function void publish_if_complete();
    if(terminal || !(confirmed && aborted && irq_seen && status_seen && error_seen && jobid_seen)) return;
    verify(reads==(read_burst_mode?16:505) && reserved==reads && abort_requests==1,"abort accounting");
    verify(result.completion_cycle>=final_read_cycle,"error before normal-read wrong-RID observation");
    result.terminal_count=1; terminal=1; completed++; actual_ap.write(result);
    $display("ABI2_D11_FAULT_RESULT accepted=1 R=16 W=0 error=05 terminal=1 owner_retained=1");
  endfunction
  function void write_d11_status(abi2_uvm_w3_status_event item);
    if(second) begin success_collector.write_w3_status(item); return; end
    verify(!$isunknown({item.busy,item.irq,item.core_done}),"unknown status");
    if(item.irq && !previous_irq) begin
      verify(job!=null && confirmed && aborted && reads==(read_burst_mode?16:505) && item.busy===1 && !terminal,
             "unexpected/early/duplicate abort IRQ");
      irq_seen=1; irq_rises++; result.completion_cycle=item.cycle;
    end
    previous_irq=item.irq; publish_if_complete();
  endfunction
  function void write_d11_csr(abi2_uvm_axil_observation item);
    if(second) begin success_collector.write_w3_csr(item); return; end
    if(terminal && item.event_kind==AXIL_RESPONSE_VISIBLE && item.rsp===0 &&
       !item.write && item.addr=='h00c) begin
      verify(item.data_read[7:0]===8'h05 && item.data_read[31:24]===8'h11,
             "wrong RID replaced first error code/detail");
      error_rechecks++;
    end
    if(item.event_kind!=AXIL_RESPONSE_VISIBLE || item.rsp!==0 || job==null || terminal) return;
    if(item.write) begin
      if(item.addr=='h004 && item.data==2 && item.strb[0]) verify(0,"unexpected software ABORT in fault test");
    end else case(item.addr)
      'h008: if(item.data_read[2:1]!=0) begin
        verify((item.data_read & ~32'h20)===32'h1d5,"abort terminal status is not idle ERROR+IRQ");
        result.success=item.data_read[1]; status_seen=1;
      end
      'h00c: begin result.error_code=item.data_read[7:0]; error_seen=1; end
      'h028: begin verify(item.data_read[15:0]===job.job_id,"wrong aborted job ID"); jobid_seen=1; end
      default: begin end
    endcase
    publish_if_complete();
  endfunction
  function int pending_count(); return (job!=null && (!terminal || late_seen!=1))?1:0; endfunction
endclass
