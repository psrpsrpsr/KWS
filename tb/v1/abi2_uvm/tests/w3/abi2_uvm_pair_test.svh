// Golden selection is based on exact accepted input bytes, not job ID or index.
class abi2_uvm_pair_reference extends abi2_uvm_fixture_reference;
  `uvm_component_utils(abi2_uvm_pair_reference)
  abi2_uvm_sample0_fixture first_fixture,second_fixture;
  int first_matches,second_matches;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    first_fixture=fixture;
    second_fixture=abi2_uvm_sample0_fixture::type_id::create("second_private_fixture");
    second_fixture.load(fixture_directory);
    second_fixture.input_bytes=second_fixture.read_bytes({fixture_directory,"/input1.mem"},4040);
    second_fixture.expected_bytes=second_fixture.read_bytes({fixture_directory,"/expected1.mem"},16);
  endfunction
  virtual function void write(abi2_uvm_job_request job);
    string first_error,second_error;
    if(job==null) begin super.write(job); return; end
    first_error=compare_bytes(job.input_bytes,first_fixture.input_bytes,job.input_addr,4040,"first input");
    second_error=compare_bytes(job.input_bytes,second_fixture.input_bytes,job.input_addr,4040,"second input");
    if(first_error=="" && second_error!="") begin fixture=first_fixture; first_matches++; end
    else if(second_error=="" && first_error!="") begin fixture=second_fixture; second_matches++; end
    else begin rejected++; `uvm_error("PAIR_BIND","input matches neither or both authenticated samples") return; end
    super.write(job);
  endfunction
endclass

class abi2_uvm_pair_test extends abi2_uvm_w3_test;
  `uvm_component_utils(abi2_uvm_pair_test)
  string asset_directory;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    abi2_uvm_fixture_reference::type_id::set_type_override(abi2_uvm_pair_reference::get_type());
    super.build_phase(phase);
    if(jobs!=2 || !$value$plusargs("ABI2_FIXTURE_DIR=%s",asset_directory))
      `uvm_fatal("PAIR_CFG","pair test requires exactly two jobs and authenticated assets")
  endfunction
  virtual task prepare_job(int index);
    if(index==1) begin
      fixture.input_bytes=fixture.read_bytes({asset_directory,"/input1.mem"},4040);
      fixture.expected_bytes=fixture.read_bytes({asset_directory,"/expected1.mem"},16);
    end
  endtask
  task run_phase(uvm_phase phase);
    abi2_uvm_pair_reference pair_reference;
    phase.raise_objection(this);
    super.run_phase(phase);
    if(!$cast(pair_reference,reference_model)) `uvm_fatal("PAIR_CFG","reference factory override failed")
    verify(pair_reference.first_matches==1 && pair_reference.second_matches==1 &&
           pair_reference.rejected==0,"pair must bind each independent input exactly once");
    verify(collector.commits==1 && collector.publishes==1,"unexpected reload/republish/COMMIT between jobs");
    $display("ABI2_PAIR_RESULT first=1 second=1 model_loads=1 publishes=1 commits=1 same_job_id=1");
    $display("ABI2_UVM_RESULT suite=pair checks=%0d observed=%0d pending=%0d",
      checks+pair_reference.checks,scoreboard.matched,scoreboard.pending_count()+collector.pending_count()+actual_collector.pending_count());
    phase.drop_objection(this);
  endtask
endclass
