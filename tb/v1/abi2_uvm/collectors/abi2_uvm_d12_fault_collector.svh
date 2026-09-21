// D12: first job completes its data writes but retains owner after wrong BID.
// Component: fixed two-job lifecycle checker. First job is explicitly aborted
// either during the first 16-beat R burst or after all input R beats, before
// any output AW. Second uses the unchanged W3 numerical actual collector.
// The expected first-job size is scenario policy, never learned from DUT data.
`uvm_analysis_imp_decl(_d12_candidate)
`uvm_analysis_imp_decl(_d12_accepted)
`uvm_analysis_imp_decl(_d12_expected)
`uvm_analysis_imp_decl(_d12_axi)
`uvm_analysis_imp_decl(_d12_csr)
`uvm_analysis_imp_decl(_d12_status)
class abi2_uvm_d12_fault_collector extends uvm_component;
  `uvm_component_utils(abi2_uvm_d12_fault_collector)
  uvm_analysis_imp_d12_candidate#(abi2_uvm_job_request,abi2_uvm_d12_fault_collector) candidate_imp;
  uvm_analysis_imp_d12_accepted#(abi2_uvm_job_request,abi2_uvm_d12_fault_collector) accepted_imp;
  uvm_analysis_imp_d12_expected#(abi2_uvm_job_result,abi2_uvm_d12_fault_collector) expected_imp;
  uvm_analysis_imp_d12_axi#(abi2_uvm_axi_observation,abi2_uvm_d12_fault_collector) axi_imp;
  uvm_analysis_imp_d12_csr#(abi2_uvm_axil_observation,abi2_uvm_d12_fault_collector) csr_imp;
  uvm_analysis_imp_d12_status#(abi2_uvm_w3_status_event,abi2_uvm_d12_fault_collector) status_imp;
  uvm_analysis_port#(abi2_uvm_job_result) expected_ap,actual_ap;
  abi2_uvm_w3_actual_collector success_collector;
  abi2_uvm_job_request job;
  abi2_uvm_job_result result;
  int unsigned checks,accepted,predicted,reads,reserved,abort_requests,completed,irq_rises;
  bit read_burst_mode=1;
  int late_seen,wrong_seen,error_rechecks,recovered,writes,write_reserved;
  bit released;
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
    checks++; if(ok!==1'b1) `uvm_error("D12_FAULT",message)
  endfunction
  function void write_d12_candidate(abi2_uvm_job_request item);
    if(terminal && released) begin second=1; success_collector.write_w3_candidate(item); return; end
    // A busy rejected START must not replace the owned cancellation job.
    // An erroneously accepted duplicate is still rejected by accepted_imp.
    if(job!=null) return;
    job=abi2_uvm_job_request::type_id::create("abort_identity"); job.copy(item);
    result=abi2_uvm_job_result::type_id::create("abort_actual");
    result.request=abi2_uvm_job_request::type_id::create("identity"); result.request.copy(item);
    result.output_addr=item.output_addr; result.output_bytes=new[16]; foreach(result.output_bytes[i]) result.output_bytes[i]='x;
  endfunction
  function void write_d12_accepted(abi2_uvm_job_request item);
    accepted++;
    if(second) begin success_collector.write_w3_accepted(item); return; end
    verify(job!=null && !confirmed,"missing/duplicate first acceptance");
    if(job==null) return;
    verify(job.key()==item.key(),"accepted identity differs from candidate");
    job.copy(item); result.request.copy(item); confirmed=1;
  endfunction
  function void write_d12_expected(abi2_uvm_job_result item);
    abi2_uvm_job_result expected_result;
    predicted++;
    expected_result=abi2_uvm_job_result::type_id::create("lifecycle_expected"); expected_result.copy(item);
    // Oracle policy is fixed by the scenario, never by DUT outcome/WDATA.
    // The upstream independent fixture reference still binds the full image.
    if(predicted==1) begin
      expected_result.success=0; expected_result.error_code=8'h05;
      expected_result.input_beats=505; expected_result.output_beats=2;

    end
    expected_ap.write(expected_result);
  endfunction
  function void write_d12_axi(abi2_uvm_axi_observation item);
    if(second) begin success_collector.write_w3_axi(item); return; end
    if(item.kind==ABI2_MEM_RESET) begin
      verify(terminal && !released && recovered==0 && wrong_seen==2 &&
             reads==505 && writes==2,"common recovery outside owned D12 fault");
      recovered++; released=1; return;
    end
    if(terminal && item.kind==ABI2_MEM_B) begin
      if(item.id===1) begin
        verify(wrong_seen==1 && !released && item.resp===0,"unexpected repeated wrong B");
        wrong_seen++; return;
      end
      verify(item.id===0 && item.resp===0 && wrong_seen==2 && !released,"unexpected matching B");
      late_seen++; released=1; return;
    end
    verify(job!=null && !terminal,"DMA without first-job ownership");
    if(job==null || terminal) return;
    case(item.kind)
      ABI2_MEM_AR: begin
        verify(!aborted && item.addr===job.input_addr+reserved*8,"wrong/new AR after fault");
        reserved+=int'(item.len)+1; verify(reserved<=505,"excess read reservation");
      end
      ABI2_MEM_R: begin
        verify(item.addr===job.input_addr+reads*8 && reads<reserved && reads<505,"wrong R address/count");
        verify(item.id===0 && item.last===(reads+1==reserved) && item.resp===0,"unexpected R");
        for(int i=0;i<8;i++) verify(item.data[i*8+:8]===job.input_bytes.get(item.addr+i),"input differs from frozen reference");
        reads++; result.input_beats++;
      end
      ABI2_MEM_AW: begin
        verify(reads==505 && write_reserved==0 && item.addr===job.output_addr && item.len===1,
               "unexpected first-job AW");
        write_reserved=2;
      end
      ABI2_MEM_W: begin
        verify(writes<write_reserved && item.addr===job.output_addr+writes*8 &&
               item.strb===8'hff && item.last===(writes==1),"unexpected W");
        if(writes<2) for(int i=0;i<8;i++) result.output_bytes[writes*8+i]=item.data[i*8+:8];
        writes++; result.output_beats++;
      end
      ABI2_MEM_B: begin
        verify(reads==505 && writes==2 && wrong_seen==0 && item.id===1 && item.resp===2,
               "unexpected first wrong BID");
        wrong_seen++; aborted=1; abort_requests++; final_read_cycle=item.cycle;
      end
      default: verify(0,"unexpected write/reset in compute-abort job");
    endcase
  endfunction
  function void publish_if_complete();
    if(terminal || !(confirmed && aborted && irq_seen && status_seen && error_seen && jobid_seen)) return;
    verify(reads==505 && reserved==reads && writes==2 && wrong_seen==1 && abort_requests==1,"abort accounting");
    verify(result.completion_cycle>=final_read_cycle,"error before normal-read wrong-RID observation");
    result.terminal_count=1; terminal=1; completed++; actual_ap.write(result);
    $display("ABI2_D12_FAULT_RESULT accepted=1 R=505 W=2 error=05 terminal=1 owner_retained=1");
  endfunction
  function void write_d12_status(abi2_uvm_w3_status_event item);
    if(second) begin success_collector.write_w3_status(item); return; end
    verify(!$isunknown({item.busy,item.irq,item.core_done}),"unknown status");
    if(item.irq && !previous_irq) begin
      verify(job!=null && confirmed && aborted && reads==505 && item.busy===1 && !terminal,
             "unexpected/early/duplicate abort IRQ");
      irq_seen=1; irq_rises++; result.completion_cycle=item.cycle;
    end
    previous_irq=item.irq; publish_if_complete();
  endfunction
  function void write_d12_csr(abi2_uvm_axil_observation item);
    if(second) begin success_collector.write_w3_csr(item); return; end
    if(terminal && item.event_kind==AXIL_RESPONSE_VISIBLE && item.rsp===0 &&
       !item.write && item.addr=='h00c) begin
      verify(item.data_read[7:0]===8'h05 && item.data_read[31:24]===8'h24,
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
  function int pending_count(); return (job!=null && (!terminal || !released))?1:0; endfunction
endclass
