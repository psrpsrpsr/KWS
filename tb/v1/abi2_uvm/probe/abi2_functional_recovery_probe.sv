`timescale 1ns/1ps
// Unit test of the real passive coverage component's event bookkeeping.
// These synthetic observer events are never merged into DUT coverage results.
module abi2_functional_recovery_probe;
  import uvm_pkg::*;
  import abi2_uvm_w2_pkg::*;
  import abi2_uvm_w3_pkg::*;
  abi2_uvm_functional_coverage observed;
  int checks;

  function automatic void check(bit condition,string explanation);
    checks++;
    if(!condition) $fatal(1,"FUNCTIONAL_RECOVERY_PROBE: %s",explanation);
  endfunction
  function automatic abi2_uvm_job_request accept_job(int uid,int epoch,int model_generation=1,int program_generation=1);
    abi2_uvm_job_request job;
    job=new("unit_request");
    job.submission_uid=uid;job.epoch=epoch;job.job_id=16'hbee0;
    job.model_generation=model_generation;job.program_generation=program_generation;
    observed.write_fc_accepted(job);
    return job;
  endfunction
  function automatic void terminal(abi2_uvm_job_request job,bit success,logic [7:0] error_code);
    abi2_uvm_job_result result;
    result=new("unit_result");result.request=job;
    result.success=success;result.error_code=error_code;
    observed.write_fc_actual(result);
  endfunction
  function automatic int recovery_hits();
    int total=0;
    for(int i=64;i<=106;i++) total+=observed.hits[i];
    for(int i=119;i<=128;i++) total+=observed.hits[i];
    return total;
  endfunction
  function automatic int reload_hits();
    int total=0;
    for(int i=107;i<=118;i++) total+=observed.hits[i];
    return total;
  endfunction

  initial begin
    abi2_uvm_job_request job,prior_job;
    int before_count;
    // Exercise the real observer with first load, reset-before-first-load,
    // and comparable subsequent snapshots. These are unit events, not DUT
    // coverage evidence. Reset context mirrors the run_phase observation.
    for(int context_kind=0;context_kind<3;context_kind++) begin
      observed=new($sformatf("reload_observer_unit_%0d",context_kind),null);
      if(context_kind!=0) begin
        observed.begin_recovery(context_kind-1,9,0);
        observed.reload_context=context_kind;
      end
      job=accept_job(100+context_kind*4,context_kind+1,1,1);
      check(reload_hits()==0 && observed.reload_generations.get_inst_coverage()==0,
            "initial accepted snapshot must not cover any generation relation, with or without prior reset");
      terminal(job,1,0);
      job=accept_job(101+context_kind*4,context_kind+1,2,2);
      check(observed.hits[110]==1 && reload_hits()==1,
            "second accepted snapshot with both generations changed must cover normal.both_changed exactly once");
      terminal(job,1,0);
      job=accept_job(102+context_kind*4,context_kind+1,2,2);
      check(observed.hits[107]==1 && reload_hits()==2,
            "unchanged comparable accepted snapshot must cover normal.reuse");
      terminal(job,1,0);
      if(context_kind!=0) begin
        observed.begin_recovery(context_kind-1,9,0);
        observed.reload_context=context_kind;
        job=accept_job(103+context_kind*4,context_kind+2,3,3);
        check(observed.hits[110+4*context_kind]==1 && reload_hits()==3,
              "reset between accepted snapshots must preserve a real after-reset generation comparison");
        terminal(job,1,0);
      end
    end
    observed=new("coverage_observer_unit",null);
    // First accepted job after reset fails. A third-job success cannot fill
    // either reset-read recovery or the original stalled-R recovery bin.
    observed.begin_recovery(0,1,5'b00010);
    job=accept_job(1,2);terminal(job,0,8'h0b);
    check(observed.recovery_kind==-1 && !observed.recovery_job_bound,"failed next job must consume reset origin");
    job=accept_job(2,2);terminal(job,1,0);
    check(recovery_hits()==0,"third-job success must not retroactively cover reset recovery");

    observed.begin_recovery(0,1,5'b00010);
    job=accept_job(3,3);terminal(job,1,0);
    check(observed.hits[74]==1 && observed.hits[125]==1,"direct next success must cover hard-read/reused-ID and stalled-R");
    check(observed.recovery_kind==-1 && !observed.recovery_job_bound,"successful recovery must also retire origin");

    // The same failure rule applies after an abort origin.
    before_count=recovery_hits();
    observed.begin_recovery(2,0,5'b00001);
    job=accept_job(4,3);terminal(job,0,8'h0b);
    job=accept_job(5,3);terminal(job,1,0);
    check(recovery_hits()==before_count,"abort -> error -> success must not cover next-success bins");

    // An abort of the recovery job supersedes the old reset obligation only
    // after its failed terminal, and carries its own B-stall witness.
    observed.begin_recovery(1,3,5'b00100);
    job=accept_job(6,4);
    observed.abort_phase=5;observed.abort_waits=5'b10000;
    terminal(job,0,8'h0e);
    check(observed.recovery_kind==2 && observed.recovery_phase==5 && !observed.recovery_job_bound,
          "aborted recovery job must establish a fresh unbound abort origin");
    check(observed.recovery_waits==5'b10000,"new abort must not inherit prior reset wait channels");
    job=accept_job(7,4);terminal(job,1,0);
    check(observed.hits[69]==1 && observed.hits[123]==1,"new abort-B origin must recover on next success");
    check(observed.hits[96]==0 && observed.hits[126]==0,"failed old flush-AW origin must remain uncovered");

    // A second reset cancels the bound job and creates a different origin.
    observed.begin_recovery(0,0,5'b00001);
    job=accept_job(8,5);
    observed.begin_recovery(1,4,5'b01000);
    job=accept_job(9,6);terminal(job,1,0);
    check(observed.hits[98]==1 && observed.hits[127]==1,"replacement flush-W origin must own its next job");
    check(observed.hits[72]==0 && observed.hits[124]==0,"cancelled hard-AR obligation must not receive credit");

    // Exact request identity protects the bound obligation from another
    // result, even when the visible 16-bit job ID happens to be the same.
    prior_job=job;
    observed.begin_recovery(0,1,5'b00010);
    job=accept_job(10,7);
    before_count=recovery_hits();terminal(prior_job,1,0);
    check(observed.recovery_job_bound && observed.recovery_job_key==job.key() && recovery_hits()==before_count,
          "unrelated terminal must not consume or cover the bound request");
    terminal(job,1,0);
    check(observed.hits[74]==2 && observed.hits[125]==2,"the bound request alone must finish recovery");
    $display("ABI2_FUNCTIONAL_RECOVERY_PROBE_PASS checks=%0d scope=observer_unit_not_DUT_coverage",checks);
    $finish;
  end
endmodule
