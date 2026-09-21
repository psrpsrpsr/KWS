// Synthetic accepted-transaction test using the real frozen model, not a DUT
// simulation. Reuses W2 observation construction and its independent ledger.
class abi2_uvm_w2b_selftest extends abi2_uvm_w2_selftest;
  `uvm_component_utils(abi2_uvm_w2b_selftest)
  abi2_uvm_fixture_reference reference_model;
  abi2_uvm_sample0_fixture source_fixture;
  abi2_uvm_shadow_bytes offline;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    string directory;
    super.build_phase(phase);
    if(!$value$plusargs("ABI2_FIXTURE_DIR=%s",directory))
      `uvm_fatal("W2B_ASSET","missing authenticated asset directory")
    uvm_config_db#(string)::set(this,"reference_model","fixture_directory",directory);
    reference_model=abi2_uvm_fixture_reference::type_id::create("reference_model",this);
    source_fixture=abi2_uvm_sample0_fixture::type_id::create("scenario_source");
    source_fixture.load(directory);
    offline=source_fixture.read_bytes({directory,"/offline.mem"},16);
  endfunction
  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    collector.accepted_ap.connect(reference_model.accepted_imp);
    reference_model.expected_ap.connect(scoreboard.expected_imp);
  endfunction
  function logic [31:0] source_word(abi2_uvm_shadow_bytes source_bytes,int offset);
    logic [31:0] word_value;
    for(int i=0;i<4;i++) word_value[i*8+:8]=source_bytes.get(offset+i);
    return word_value;
  endfunction
  function void prepare_input(longint unsigned base);
    collector.reference_input=abi2_uvm_shadow_bytes::type_id::create("scenario_input");
    for(int i=0;i<4040;i++)
      void'(collector.reference_input.put(base+i,source_fixture.input_bytes.get(i)));
    config_write('h018,base[31:0]); config_write('h01c,base[63:32]);
  endfunction
  function void load_model_program();
    config_write('h800,1); config_write('h700,1);
    config_write('h828,15);
    for(int location=0;location<2048;location++) begin
      config_write('h820,location);
      config_write('h824,source_word(source_fixture.weights,location*4));
      config_write('h82c,1);
    end
    for(int location=0;location<2048;location++) begin
      config_write('h830,location);
      for(int w=0;w<4;w++)
        config_write('h834+w*4,source_word(source_fixture.parameters,location*16+w*4));
      config_write('h844,1);
    end
    for(int i=0;i<3072;i++) begin
      config_write('h848,i); config_write('h84c,source_fixture.lut.get(i)); config_write('h850,1);
    end
    for(int i=0;i<276;i++) config_write('h100+i*4,source_word(source_fixture.descriptors,i*4));
    config_write('h704,69); config_write('h708,source_fixture.metadata[1]);
    config_write('h70c,source_fixture.metadata[0]); config_write('h710,2); config_write('h700,2);
    config_write('h808,source_fixture.metadata[0]); config_write('h80c,2);
    config_write('h810,1700); config_write('h814,3072); config_write('h800,2);
  endfunction
  function abi2_uvm_job_result offline_result(abi2_uvm_job_request job);
    abi2_uvm_job_result result;
    result=abi2_uvm_job_result::type_id::create("synthetic_offline_actual");
    result.request=abi2_uvm_job_request::type_id::create("identity"); result.request.copy(job);
    result.output_bytes=new[16];
    for(int i=0;i<16;i++) result.output_bytes[i]=offline.get(i);
    result.output_addr=job.output_addr; result.success=1; result.error_code=0;
    result.input_beats=505; result.output_beats=2; result.terminal_count=1;
    result.final_b_cycle=cycle_count+10; result.completion_cycle=cycle_count+11; return result;
  endfunction
  function abi2_uvm_shadow_bytes changed_bytes(abi2_uvm_shadow_bytes original_bytes,
      longint unsigned base,int count,int changed_index,bit omit=0,bit mutable_result=0);
    abi2_uvm_shadow_bytes result;
    result=abi2_uvm_shadow_bytes::type_id::create("fault_snapshot");
    for(int i=0;i<count;i++) begin
      if(i!=changed_index) void'(result.put(base+i,original_bytes.get(base+i)));
      else if(!omit) void'(result.put(base+i,original_bytes.get(base+i)^8'h01));
    end
    if(!mutable_result) result.freeze(); return result;
  endfunction
  task run_phase(uvm_phase phase);
    abi2_uvm_axil_observation item;
    abi2_uvm_job_request job,bad;
    abi2_uvm_job_result result;
    longint unsigned input_base,output_base;
    int before_emitted;
    phase.raise_objection(this);
    void'($value$plusargs("ABI2_W2B_NEGATIVE=%s",negative));
    collector.reset_state(1); scoreboard.common_reset(1);
    load_model_program();
    // Rejected write and zero-strobe PUSH cannot change the authenticated shadow.
    config_write('h82c,1,15,2); config_write('h82c,1,0);
    verify(collector.model_is_valid(),"rejected/zero-strobe PUSH invalidated publication");
    for(int n=0;n<2;n++) begin
      input_base=64'h1234567800001000+n*8192;
      output_base=64'h2345678900002000+n*8192;
      prepare_input(input_base);
      config_write('h020,output_base[31:0]); config_write('h024,output_base[63:32]);
      config_write('h028,'hbee0); // Same job ID; distinct submission UID/address.
      before_emitted=reference_model.emitted;
      item=request('h004,1,1);
      verify(reference_model.emitted==before_emitted,"candidate incorrectly predicted before success response");
      // Mutation after AW/W pairing must not change the frozen candidate.
      void'(collector.reference_input.put(input_base,source_fixture.input_bytes.get(0)^8'h01));
      if(n==1) begin
        // Supply synthetic actual first, using the candidate's independent identity.
        result=offline_result(sink.candidate_q[$]); actual_ap.write(result);
      end
      response(item,0,0);
      verify(reference_model.emitted==before_emitted+1,"first BVALID failed to emit expected before BREADY");
      job=sink.accepted_q[$];
      if(n==0) begin result=offline_result(job); actual_ap.write(result); end
      finish_response(item);
      verify(reference_model.emitted==before_emitted+1,"B handshake duplicated expected");
    end
    verify(scoreboard.matched==2 && scoreboard.actual_first==1,"expected/actual asynchronous matching");
    verify(collector.accepted==2 && collector.commits==1 && collector.publishes==1,
           "accepted/commit/publish accounting");
    if(negative!="") begin
      bad=abi2_uvm_job_request::type_id::create("negative_request"); bad.copy(job);
      bad.submission_uid+=1000;
      case(negative)
        "weight": bad.weights=changed_bytes(job.weights,0,8192,7);
        "parameter": bad.parameters=changed_bytes(job.parameters,0,32768,31);
        "lut": bad.lut=changed_bytes(job.lut,0,3072,3071);
        "descriptor": bad.descriptors=changed_bytes(job.descriptors,0,1104,1103);
        "input": bad.input_bytes=changed_bytes(job.input_bytes,job.input_addr,4040,0);
        "missing": bad.weights=changed_bytes(job.weights,0,8192,8191,1);
        "mutable": bad.input_bytes=changed_bytes(job.input_bytes,job.input_addr,4040,-1,0,1);
        "metadata": bad.model_id^=1;
        "profile": bad.profile=1;
        "count": bad.parameter_used=1699;
        "publication": bad.published_model=0;
        "address": bad.input_addr+=8; // Legal address, but snapshot not relocated.
        "unknown": bad.job_id='x;
        "alignment": bad.output_addr+=1;
        "wrapping": bad.input_addr=64'hfffffffffffffff8;
        "null_snapshot": bad.parameters=null;
        "duplicate": bad.copy(job);
        default: `uvm_fatal("W2B_VARIANT","unknown negative variant")
      endcase
      before_emitted=reference_model.emitted;
      reference_model.write(bad);
      verify(reference_model.emitted==before_emitted && reference_model.rejected==1,
             "negative request escaped fail-closed binder");
    end
    scoreboard.finish_checks();
    verify(collector.pending_count()==0 && collector.requests==collector.handshakes &&
           collector.responses==collector.handshakes,"configuration conservation");
    verify(reference_model.emitted==2 && reference_model.received==2+(negative!=""),
           "reference request accounting");
    `uvm_info("W2B_COUNTS",$sformatf("synthetic_events=%0d requests=%0d accepted=%0d emitted=%0d rejected=%0d matched=%0d actual_first=%0d fixture=sample0 negative=%s",
      synthetic_events,collector.requests,collector.accepted,reference_model.emitted,
      reference_model.rejected,scoreboard.matched,scoreboard.actual_first,negative),UVM_LOW)
    $display("ABI2_UVM_RESULT suite=w2b checks=%0d observed=%0d pending=%0d",
      checks+collector.checks+scoreboard.checks+reference_model.checks,synthetic_events,
      collector.pending_count()+scoreboard.pending_count());
    phase.drop_objection(this);
  endtask
endclass
