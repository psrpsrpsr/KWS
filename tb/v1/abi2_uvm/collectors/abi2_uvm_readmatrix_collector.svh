// Component: fixed two-job lifecycle checker. First job is explicitly aborted
// either during the first 16-beat R burst or after all input R beats, before
// any output AW. Second uses the unchanged W3 numerical actual collector.
// The expected first-job size is scenario policy, never learned from DUT data.
`uvm_analysis_imp_decl(_rm_candidate)
`uvm_analysis_imp_decl(_rm_accepted)
`uvm_analysis_imp_decl(_rm_expected)
`uvm_analysis_imp_decl(_rm_axi)
`uvm_analysis_imp_decl(_rm_csr)
`uvm_analysis_imp_decl(_rm_status)
class abi2_uvm_readmatrix_collector extends uvm_component;
  `uvm_component_utils(abi2_uvm_readmatrix_collector)
  uvm_analysis_imp_rm_candidate#(abi2_uvm_job_request,abi2_uvm_readmatrix_collector) candidate_imp;
  uvm_analysis_imp_rm_accepted#(abi2_uvm_job_request,abi2_uvm_readmatrix_collector) accepted_imp;
  uvm_analysis_imp_rm_expected#(abi2_uvm_job_result,abi2_uvm_readmatrix_collector) expected_imp;
  uvm_analysis_imp_rm_axi#(abi2_uvm_axi_observation,abi2_uvm_readmatrix_collector) axi_imp;
  uvm_analysis_imp_rm_csr#(abi2_uvm_axil_observation,abi2_uvm_readmatrix_collector) csr_imp;
  uvm_analysis_imp_rm_status#(abi2_uvm_w3_status_event,abi2_uvm_readmatrix_collector) status_imp;
  uvm_analysis_port#(abi2_uvm_job_result) expected_ap,actual_ap;
  abi2_uvm_w3_actual_collector success_collector;
  abi2_uvm_job_request job;
  abi2_uvm_job_result result;
  int unsigned checks,accepted,predicted,reads,reserved,abort_requests,completed,irq_rises;
  bit read_burst_mode=1;
  int limit_beats,fault_beat,burst_start,position;
  logic [1:0] expected_resp;
  int late_seen;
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
    checks++; if(ok!==1'b1) `uvm_error("READ_MATRIX",message)
  endfunction
  function void write_rm_candidate(abi2_uvm_job_request item);
    if(completed==18) begin second=1; success_collector.write_w3_candidate(item); return; end
    // A busy rejected START must not replace the owned cancellation job.
    // An erroneously accepted duplicate is still rejected by accepted_imp.
    if(job!=null && !terminal) return;
    limit_beats=(completed/6==0)?16:((completed/6==1)?272:505);
    burst_start=(completed/6==0)?0:((completed/6==1)?256:496);
    position=(completed/2)%3;
    fault_beat=burst_start+((position==0)?0:((position==1)?7:limit_beats-burst_start-1));
    expected_resp=2+(completed%2);
    confirmed=0; aborted=0; irq_seen=0; status_seen=0; error_seen=0; jobid_seen=0; terminal=0;
    reads=0; reserved=0; abort_requests=0;
    job=abi2_uvm_job_request::type_id::create("abort_identity"); job.copy(item);
    result=abi2_uvm_job_result::type_id::create("abort_actual");
    result.request=abi2_uvm_job_request::type_id::create("identity"); result.request.copy(item);
    result.output_addr=item.output_addr; result.output_bytes=new[0];
  endfunction
  function void write_rm_accepted(abi2_uvm_job_request item);
    accepted++;
    if(second) begin success_collector.write_w3_accepted(item); return; end
    verify(job!=null && !confirmed,"missing/duplicate first acceptance");
    if(job==null) return;
    verify(job.key()==item.key(),"accepted identity differs from candidate");
    job.copy(item); result.request.copy(item); confirmed=1;
  endfunction
  function void write_rm_expected(abi2_uvm_job_result item);
    abi2_uvm_job_result expected_result;
    predicted++;
    expected_result=abi2_uvm_job_result::type_id::create("lifecycle_expected"); expected_result.copy(item);
    // Oracle policy is fixed by the scenario, never by DUT outcome/WDATA.
    // The upstream independent fixture reference still binds the full image.
    if(predicted<=18) begin
      expected_result.success=0; expected_result.error_code=8'h03;
      expected_result.input_beats=((predicted-1)/6==0)?16:(((predicted-1)/6==1)?272:505); expected_result.output_beats=0;
      expected_result.output_bytes=new[0];
    end
    expected_ap.write(expected_result);
  endfunction
  function void write_rm_axi(abi2_uvm_axi_observation item);
    if(second) begin success_collector.write_w3_axi(item); return; end
    if(terminal && item.kind==ABI2_MEM_R) begin
      verify(late_seen==0 && item.addr===job.input_addr+128 && item.last===1 && item.resp===0,"wrong/duplicate late RLAST");
      late_seen++; return;
    end
    verify(job!=null && !terminal,"DMA without first-job ownership");
    if(job==null || terminal) return;
    case(item.kind)
      ABI2_MEM_AR: begin
        verify(!aborted && item.addr===job.input_addr+reserved*8,"wrong/new AR after abort");
        reserved+=int'(item.len)+1; verify(reserved<=limit_beats,"excess AR reservation");
      end
      ABI2_MEM_R: begin
        verify(item.addr===job.input_addr+reads*8 && reads<limit_beats,"wrong R address/count");
        verify(item.last===(reads+1==reserved) && item.id===0 && item.resp===((reads==fault_beat)?expected_resp:0),"read error response/last mismatch");
        if(reads==fault_beat) begin aborted=1; abort_requests++; end
        for(int i=0;i<8;i++) verify(item.data[i*8+:8]===job.input_bytes.get(item.addr+i),"input differs from frozen reference");
        reads++; result.input_beats++; final_read_cycle=item.cycle;
        if(aborted) drain_reads++;
      end
      default: verify(0,"unexpected write/reset in compute-abort job");
    endcase
  endfunction
  function void publish_if_complete();
    if(terminal || !(confirmed && aborted && irq_seen && status_seen && error_seen && jobid_seen)) return;
    verify(reads==limit_beats && reserved==reads && abort_requests==1,"abort accounting");
    verify(result.completion_cycle>=final_read_cycle,"error before missing-RLAST observation");
    result.terminal_count=1; terminal=1; completed++; actual_ap.write(result);
    $display("ABI2_READ_MATRIX_RESULT case=%0d R=%0d fault_beat=%0d resp=%0d W=0 error=03 terminal=1",completed-1,reads,fault_beat,expected_resp);
  endfunction
  function void write_rm_status(abi2_uvm_w3_status_event item);
    if(second) begin success_collector.write_w3_status(item); return; end
    verify(!$isunknown({item.busy,item.irq,item.core_done}),"unknown status");
    if(item.irq && !previous_irq) begin
      verify(job!=null && confirmed && aborted && reads==limit_beats && item.busy===0 && !terminal,
             "unexpected/early/duplicate abort IRQ");
      irq_seen=1; irq_rises++; result.completion_cycle=item.cycle;
    end
    previous_irq=item.irq; publish_if_complete();
  endfunction
  function void write_rm_csr(abi2_uvm_axil_observation item);
    if(second) begin success_collector.write_w3_csr(item); return; end
    if(item.event_kind!=AXIL_RESPONSE_VISIBLE || item.rsp!==0 || job==null || terminal) return;
    if(item.write) begin
      if(item.addr=='h004 && item.data==2 && item.strb[0]) verify(0,"unexpected software ABORT in fault test");
    end else case(item.addr)
      'h008: if(item.data_read[2:1]!=0) begin
        verify(item.data_read===32'h1d4,"abort terminal status is not idle ERROR+IRQ");
        result.success=item.data_read[1]; status_seen=1;
      end
      'h00c: begin verify(item.data_read[31:24]===8'h13,"wrong RRESP detail"); result.error_code=item.data_read[7:0]; error_seen=1; end
      'h028: begin verify(item.data_read[15:0]===job.job_id,"wrong aborted job ID"); jobid_seen=1; end
      default: begin end
    endcase
    publish_if_complete();
  endfunction
  function int pending_count(); return (job!=null && !terminal)?1:0; endfunction
endclass
