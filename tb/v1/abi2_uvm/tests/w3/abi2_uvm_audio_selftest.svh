// Synthetic reference/scoreboard tests, not real-DUT inference evidence.
class abi2_uvm_audio_selftest extends abi2_uvm_w2b_selftest;
  `uvm_component_utils(abi2_uvm_audio_selftest)
  abi2_uvm_audio_vectors vectors;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    string directory;
    abi2_uvm_fixture_reference::type_id::set_type_override(abi2_uvm_audio_reference::get_type());
    super.build_phase(phase);
    void'($value$plusargs("ABI2_FIXTURE_DIR=%s",directory));
    vectors=abi2_uvm_audio_vectors::type_id::create("synthetic_vectors"); vectors.load(directory);
  endfunction
  task run_phase(uvm_phase phase);
    abi2_uvm_axil_observation item;
    abi2_uvm_job_request job,bad;
    abi2_uvm_audio_reference audio_ref;
    int before_emitted;
    phase.raise_objection(this);
    void'($value$plusargs("AUDIO_NEGATIVE=%s",negative));
    collector.reset_state(1); scoreboard.common_reset(1); load_model_program();
    for(int n=0;n<vectors.count;n++) begin
      source_fixture.input_bytes=vectors.inputs[n]; offline=vectors.outputs[n];
      prepare_input(64'h1234567800001000); config_write('h020,'h2000); config_write('h024,'h23456789);
      config_write('h028,'hbee0); item=request('h004,1,1);
      before_emitted=reference_model.emitted;
      verify(before_emitted==n,"candidate must not emit expectation");
      if(n%2) actual_ap.write(offline_result(sink.candidate_q[$]));
      response(item,0,0); job=sink.accepted_q[$];
      if(!(n%2)) actual_ap.write(offline_result(job));
      finish_response(item); verify(scoreboard.matched==n+1,"synthetic numerical pair");
    end
    if(negative!="") begin
      bad=abi2_uvm_job_request::type_id::create("bad_input"); bad.copy(job); bad.submission_uid+=1000;
      case(negative)
        "input": bad.input_bytes=changed_bytes(job.input_bytes,job.input_addr,4040,0);
        "mutable": bad.input_bytes=changed_bytes(job.input_bytes,job.input_addr,4040,-1,0,1);
        "metadata": bad.model_id^=1;
        "duplicate": bad.copy(job);
        "ambiguous": begin
          if(!$cast(audio_ref,reference_model)) `uvm_fatal("AUDIO_SELF","factory override missing")
          audio_ref.vectors.inputs[0]=audio_ref.vectors.inputs[vectors.count-1];
          audio_ref.vectors.outputs[0]=changed_bytes(audio_ref.vectors.outputs[vectors.count-1],0,16,0);
        end
        default: `uvm_fatal("AUDIO_SELF","unknown negative")
      endcase
      reference_model.write(bad);
      verify(reference_model.emitted==vectors.count && reference_model.rejected==1,"negative escaped reference binder");
    end
    scoreboard.finish_checks();
    verify(scoreboard.matched==vectors.count && reference_model.received==vectors.count+(negative!=""),"reference accounting");
    $display("ABI2_AUDIO_SELF jobs=%0d matched=%0d rejected=%0d actual_first=%0d",
      vectors.count,scoreboard.matched,reference_model.rejected,scoreboard.actual_first);
    $display("ABI2_UVM_RESULT suite=audioself checks=%0d observed=%0d pending=%0d",
      checks+collector.checks+scoreboard.checks+reference_model.checks,synthetic_events,
      collector.pending_count()+scoreboard.pending_count());
    phase.drop_objection(this);
  endtask
endclass
