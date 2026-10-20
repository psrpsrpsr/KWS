`uvm_analysis_imp_decl(_expected_job)
`uvm_analysis_imp_decl(_actual_job)
class abi2_uvm_job_scoreboard extends uvm_scoreboard;
  `uvm_component_utils(abi2_uvm_job_scoreboard)
  uvm_analysis_imp_expected_job#(abi2_uvm_job_result,abi2_uvm_job_scoreboard) expected_imp;
  uvm_analysis_imp_actual_job#(abi2_uvm_job_result,abi2_uvm_job_scoreboard) actual_imp;
  // Passive observation tap; coverage never replaces matching or verdict checks.
  uvm_analysis_port#(abi2_uvm_job_result) observed_actual_ap;
  protected abi2_uvm_job_result expected_jobs[string],actual_jobs[string];
  protected bit retired[string];
  int unsigned epoch,checks,expected_count,actual_count,matched,actual_first;
  int unsigned cancelled_expected,cancelled_actual;
  function new(string name,uvm_component parent);
    super.new(name,parent); expected_imp=new("expected_imp",this); actual_imp=new("actual_imp",this);
    observed_actual_ap=new("observed_actual_ap",this);
  endfunction
  function void verify(logic condition,string id,string message);
    checks++; if(condition!==1'b1) `uvm_error(id,message)
  endfunction
  function int pending_count(); return expected_jobs.num()+actual_jobs.num(); endfunction
  // Explicit common hard reset only. NOT a soft-abort/drain shortcut.
  function void common_reset(int unsigned new_epoch);
    verify(new_epoch>epoch,"W2_EPOCH","reset epoch must advance");
    cancelled_expected+=expected_jobs.num(); cancelled_actual+=actual_jobs.num();
    expected_jobs.delete(); actual_jobs.delete(); retired.delete(); epoch=new_epoch;
  endfunction
  function void match_job(string key);
    abi2_uvm_job_result expected_result,actual_result;
    if(!expected_jobs.exists(key) || !actual_jobs.exists(key)) return;
    expected_result=expected_jobs[key]; actual_result=actual_jobs[key];
    verify(!$isunknown({actual_result.output_addr,expected_result.output_addr}) &&
           actual_result.output_addr===expected_result.output_addr,"W2_JOB_ADDR","wrong/unknown output address");
    verify(!$isunknown({actual_result.success,expected_result.success,actual_result.error_code,expected_result.error_code}) &&
           actual_result.success===expected_result.success && actual_result.error_code===expected_result.error_code,
           "W2_JOB_STATUS","wrong terminal status");
    verify(expected_result.terminal_count==1 && (expected_result.success!==1'b1 ||
           (expected_result.input_beats==505 && expected_result.output_beats==2 && expected_result.output_bytes.size()==16)),
           "W2_EXPECTED_SHAPE","empty/invalid fixed ABI2 successful-job oracle");
    verify(actual_result.input_beats==expected_result.input_beats &&
           actual_result.output_beats==expected_result.output_beats &&
           actual_result.terminal_count==expected_result.terminal_count,
           "W2_JOB_COUNTS","wrong beat or terminal count");
    verify(actual_result.output_bytes.size()==expected_result.output_bytes.size(),"W2_JOB_SIZE","wrong byte count");
    for(int i=0;i<actual_result.output_bytes.size() && i<expected_result.output_bytes.size();i++)
      verify(actual_result.output_bytes[i]===expected_result.output_bytes[i] &&
             !$isunknown(expected_result.output_bytes[i]),"W2_JOB_BYTE",$sformatf("byte %0d differs/unknown oracle",i));
    if(actual_result.success===1'b1)
      verify(actual_result.final_b_cycle>0 && actual_result.completion_cycle>=actual_result.final_b_cycle,
             "W2_COMP_AFTER_B","success before final accepted B");
    expected_jobs.delete(key); actual_jobs.delete(key); retired[key]=1; matched++;
  endfunction
  function void receive(abi2_uvm_job_result item,bit is_expected);
    abi2_uvm_job_result saved;
    string key;
    verify(item!=null,"W2_JOB_ID","null result"); if(item==null) return;
    verify(item.request!=null,"W2_JOB_ID","result missing identity"); if(item.request==null) return;
    verify(!$isunknown(item.request.job_id),"W2_JOB_ID","unknown job identity");
    if($isunknown(item.request.job_id)) return;
    verify(item.request.epoch==epoch,"W2_EPOCH","stale/future job epoch");
    if(item.request.epoch!=epoch) return;
    key=item.key();
    verify(!retired.exists(key) && !(is_expected?expected_jobs.exists(key):actual_jobs.exists(key)),
           "W2_JOB_DUP","duplicate stream item or already retired job");
    if(retired.exists(key) || (is_expected?expected_jobs.exists(key):actual_jobs.exists(key))) return;
    saved=abi2_uvm_job_result::type_id::create("saved_result"); saved.copy(item);
    if(is_expected) begin expected_jobs[key]=saved; expected_count++; end
    else begin
      if(!expected_jobs.exists(key)) actual_first++;
      actual_jobs[key]=saved; actual_count++;
    end
    match_job(key);
  endfunction
  function void write_expected_job(abi2_uvm_job_result item); receive(item,1); endfunction
  function void write_actual_job(abi2_uvm_job_result item);
    receive(item,0);
    if(item!=null && item.request!=null) observed_actual_ap.write(item);
  endfunction
  function void finish_checks();
    verify(matched>0,"W2_JOB_NONEMPTY","no jobs compared");
    verify(pending_count()==0,"W2_JOB_PENDING","unmatched expected/actual remains");
    verify(expected_count==matched+cancelled_expected && actual_count==matched+cancelled_actual,
           "W2_JOB_ACCOUNTING","lost expected/actual or unaccounted reset cancellation");
  endfunction
endclass
