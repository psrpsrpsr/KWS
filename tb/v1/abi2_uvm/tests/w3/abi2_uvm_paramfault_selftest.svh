// Synthetic component tests only: no accepted DUT job is claimed here.
class abi2_uvm_paramfault_selftest extends uvm_test;
  `uvm_component_utils(abi2_uvm_paramfault_selftest)
  abi2_uvm_paramfault_reference reference_model;
  abi2_uvm_paramfault_collector actual;
  abi2_uvm_job_scoreboard scoreboard;
  abi2_uvm_sample0_fixture fixture;
  int checks;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void verify(logic ok,string message);
    checks++; if(ok!==1) `uvm_error("PARAM_SELF",message)
  endfunction
  function void build_phase(uvm_phase phase);
    string directory;
    super.build_phase(phase);
    if(!$value$plusargs("ABI2_FIXTURE_DIR=%s",directory)) `uvm_fatal("PARAM_SELF","missing fixture")
    fixture=abi2_uvm_sample0_fixture::type_id::create("fixture"); fixture.load(directory);
    uvm_config_db#(string)::set(this,"reference_model","fixture_directory",directory);
    reference_model=abi2_uvm_paramfault_reference::type_id::create("reference_model",this);
    actual=abi2_uvm_paramfault_collector::type_id::create("actual",this);
    scoreboard=abi2_uvm_job_scoreboard::type_id::create("scoreboard",this); scoreboard.common_reset(1);
  endfunction
  function void connect_phase(uvm_phase phase);
    reference_model.expected_ap.connect(scoreboard.expected_imp);
    actual.actual_ap.connect(scoreboard.actual_imp);
  endfunction
  function abi2_uvm_shadow_bytes bytes_copy(abi2_uvm_shadow_bytes source_bytes,int size,int changed=-1,bit omit=0,bit mutable_bytes=0);
    abi2_uvm_shadow_bytes b;
    b=abi2_uvm_shadow_bytes::type_id::create("copy");
    for(int i=0;i<size;i++) if(i!=changed || !omit) void'(b.put(i,source_bytes.get(i)^((i==changed)?8'h01:8'h00)));
    if(!mutable_bytes) b.freeze(); return b;
  endfunction
  function abi2_uvm_job_request make_job(int n);
    abi2_uvm_job_request j;
    abi2_uvm_shadow_bytes b;
    int index;
    j=abi2_uvm_job_request::type_id::create("job");
    j.epoch=1; j.submission_uid=n+1; j.job_id='hbee0; j.model_generation=n+2; j.program_generation=1;
    j.model_id=fixture.metadata[0]; j.program_id=fixture.metadata[1]; j.profile=2;
    j.descriptor_count=69; j.parameter_used=1700; j.lut_used=3072;
    j.input_addr='h1000; j.output_addr='h3000; j.published_model=1; j.published_program=1;
    j.weights=fixture.weights.snapshot(); j.parameters=fixture.parameters.snapshot(); j.lut=fixture.lut.snapshot();
    index=((n%3)==0)?3:(((n%3)==1)?695:1687);
    index+=((n/3)%2);
    b=abi2_uvm_shadow_bytes::type_id::create("bad_parameter");
    for(int i=0;i<32768;i++) begin
      if(i==index*16+15) void'(b.put(i,(n<6)?(fixture.parameters.get(i)^8'h01):((fixture.parameters.get(i)&8'h0f)|8'hf0)));
      else void'(b.put(i,fixture.parameters.get(i)));
    end
    b.freeze(); j.parameters=b; j.descriptors=fixture.descriptors.snapshot();
    b=abi2_uvm_shadow_bytes::type_id::create("input");
    for(int i=0;i<4040;i++) void'(b.put(j.input_addr+i,fixture.input_bytes.get(i)));
    b.freeze(); j.input_bytes=b; return j;
  endfunction
  function void csr_read(logic [11:0] address,logic [31:0] data);
    abi2_uvm_axil_observation o;
    o=abi2_uvm_axil_observation::type_id::create("csr");
    o.event_kind=AXIL_RESPONSE_VISIBLE; o.addr=address; o.data_read=data; o.write=0; o.rsp=0;
    actual.write_paramfault_csr(o);
  endfunction
  task run_phase(uvm_phase phase);
    string variant;
    bit binding_negative;
    abi2_uvm_job_request j;
    abi2_uvm_w3_status_event s;
    abi2_uvm_axi_observation a;
    int index,expected_matched;
    phase.raise_objection(this);
    if(!$value$plusargs("PARAM_VARIANT=%s",variant)) variant="positive";
    binding_negative=(variant!="positive" && variant!="detail" && variant!="index" && variant!="axi");
    for(int n=0;n<(binding_negative?1:12);n++) begin
      j=make_job(n); index=((n%3)==0)?0:(((n%3)==1)?34:68);
      if(n==0) case(variant)
        "wrong_mutation": j.parameters=fixture.parameters.snapshot();
        "extra_descriptor": j.descriptors=bytes_copy(j.descriptors,1104,100);
        "weight": j.weights=bytes_copy(j.weights,8192,0);
        "parameter": j.parameters=bytes_copy(j.parameters,32768,0);
        "missing": j.parameters=bytes_copy(j.parameters,32768,100,1);
        "mutable": j.parameters=bytes_copy(j.parameters,32768,-1,0,1);
        "generation": j.model_generation=99;
        "publication": j.published_program=0;
        default: begin end
      endcase
      reference_model.write(j);
      if(binding_negative) continue;
      actual.write_paramfault_candidate(j); actual.write_paramfault_accepted(j);
      if(variant=="axi" && n==0) begin
        a=abi2_uvm_axi_observation::type_id::create("unexpected_AR"); a.kind=ABI2_MEM_AR; actual.write_paramfault_axi(a);
      end
      s=abi2_uvm_w3_status_event::type_id::create("irq"); s.busy=0; s.irq=1; s.core_done=0; s.cycle=n*10+5;
      actual.write_paramfault_status(s);
      csr_read('h008,'h1d4);
      csr_read('h00c,((variant=="detail" && n==0)?32'h04000013:32'h05000013)|
        (((variant=="index" && n==0)?1:index)<<8));
      csr_read('h028,'hbee0);
      s.irq=0; actual.write_paramfault_status(s);
    end
    expected_matched=binding_negative?0:12;
    verify(reference_model.received==(binding_negative?1:12) && reference_model.emitted==expected_matched &&
           reference_model.rejected==int'(binding_negative) && scoreboard.matched==expected_matched,
           "synthetic expected/rejection conservation");
    // Binder-rejection tests intentionally emit no expected/actual jobs.
    // Their nonempty gate is one received/rejected snapshot and zero emissions,
    // checked above; the ordinary compared-job nonempty gate is inapplicable.
    if(!binding_negative) scoreboard.finish_checks();
    else verify(scoreboard.pending_count()==0,"rejected snapshot left scoreboard work");
    $display("ABI2_PARAM_SELF variant=%s emitted=%0d rejected=%0d matched=%0d",variant,reference_model.emitted,reference_model.rejected,scoreboard.matched);
    $display("ABI2_UVM_RESULT suite=paramself checks=%0d observed=%0d pending=%0d",
      checks+reference_model.checks+actual.checks+scoreboard.checks,reference_model.received,
      scoreboard.pending_count()+actual.pending_count());
    phase.drop_objection(this);
  endtask
endclass
