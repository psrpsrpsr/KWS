// Object: authenticated, frozen host fixture. The runner checks hashes before
// compile and after simulation; SV never claims to implement SHA/image validation.
class abi2_uvm_sample0_fixture extends uvm_object;
  `uvm_object_utils(abi2_uvm_sample0_fixture)
  abi2_uvm_shadow_bytes weights, parameters, lut, descriptors, input_bytes, expected_bytes;
  logic [31:0] metadata[6];
  function new(string name="abi2_uvm_sample0_fixture"); super.new(name); endfunction
  function abi2_uvm_shadow_bytes read_bytes(string path, int count);
    int fd,rc,value; string trailing;
    abi2_uvm_shadow_bytes result;
    result=abi2_uvm_shadow_bytes::type_id::create("fixture_bytes");
    fd=$fopen(path,"r");
    if(!fd) `uvm_fatal("W2B_ASSET",$sformatf("cannot open %s",path))
    for(int i=0;i<count;i++) begin
      rc=$fscanf(fd,"%h",value);
      if(rc!=1 || $isunknown(value) || value<0 || value>255)
        `uvm_fatal("W2B_ASSET",$sformatf("bad byte %0d in %s",i,path))
      void'(result.put(i,value));
    end
    rc=$fscanf(fd,"%s",trailing);
    if(rc==1) `uvm_fatal("W2B_ASSET","unexpected trailing byte")
    $fclose(fd); result.freeze(); return result;
  endfunction
  function void load(string directory);
    int fd,rc; string trailing;
    weights=read_bytes({directory,"/weights.mem"},8192);
    parameters=read_bytes({directory,"/parameters.mem"},32768);
    lut=read_bytes({directory,"/lut.mem"},3072);
    descriptors=read_bytes({directory,"/descriptors.mem"},1104);
    input_bytes=read_bytes({directory,"/input.mem"},4040);
    expected_bytes=read_bytes({directory,"/expected.mem"},16);
    fd=$fopen({directory,"/metadata.mem"},"r");
    if(!fd) `uvm_fatal("W2B_ASSET","missing metadata")
    for(int i=0;i<6;i++) begin
      rc=$fscanf(fd,"%h",metadata[i]);
      if(rc!=1 || $isunknown(metadata[i])) `uvm_fatal("W2B_ASSET","invalid metadata")
    end
    rc=$fscanf(fd,"%s",trailing);
    if(rc==1) `uvm_fatal("W2B_ASSET","trailing metadata")
    $fclose(fd);
    if(metadata[2]!=2 || metadata[3]!=69 || metadata[4]!=1700 || metadata[5]!=3072)
      `uvm_fatal("W2B_ASSET","unsupported fixed fixture profile")
    for(int i=12;i<16;i++)
      if(expected_bytes.get(i)!==0) `uvm_fatal("W2B_ASSET","nonzero oracle padding")
  endfunction
endclass

// Component: only accepted configuration requests enter this numerical adapter.
// Exact byte binding permits consumption of the independently computed sample0
// oracle. No DMA result data, DUT state or test case name selects the golden.
class abi2_uvm_fixture_reference extends uvm_component;
  `uvm_component_utils(abi2_uvm_fixture_reference)
  uvm_analysis_imp#(abi2_uvm_job_request,abi2_uvm_fixture_reference) accepted_imp;
  uvm_analysis_port#(abi2_uvm_job_result) expected_ap;
  protected abi2_uvm_sample0_fixture fixture;
  protected bit seen[string];
  int unsigned checks,received,emitted,rejected;
  string fixture_directory;
  function new(string name,uvm_component parent);
    super.new(name,parent); accepted_imp=new("accepted_imp",this); expected_ap=new("expected_ap",this);
  endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if(!uvm_config_db#(string)::get(this,"","fixture_directory",fixture_directory))
      `uvm_fatal("W2B_ASSET","runner-authenticated fixture directory required")
    fixture=abi2_uvm_sample0_fixture::type_id::create("private_fixture"); fixture.load(fixture_directory);
  endfunction
  function string compare_bytes(abi2_uvm_shadow_bytes actual_bytes,
      abi2_uvm_shadow_bytes reference_bytes,longint unsigned base,int count,string label);
    if(actual_bytes==null) return {label,": null snapshot"};
    if(!actual_bytes.is_frozen()) return {label,": mutable snapshot"};
    for(int i=0;i<count;i++) begin
      checks++;
      if(!actual_bytes.has(base+i) || actual_bytes.get(base+i)!==reference_bytes.get(i))
        return $sformatf("%s: missing/different byte %0d",label,i);
    end
    return "";
  endfunction
  // D05: the exclusive tensor end must fit in 64 bits, in addition to
  // nonzero/eight-byte-aligned bases. This is stricter than AXI beat legality.
  function bit tensor_addresses_legal(logic [63:0] input_base,logic [63:0] output_base);
    if($isunknown({input_base,output_base})) return 0;
    return input_base!=0 && output_base!=0 && input_base[2:0]==0 && output_base[2:0]==0 &&
           input_base<64'hfffffffffffff038 && output_base<64'hfffffffffffffff0;
  endfunction
  function string mismatch(abi2_uvm_job_request job);
    string error_message;
    checks++;
    if(job==null) return "null request";
    if($isunknown({job.job_id,job.model_id,job.program_id,job.profile,job.input_addr,job.output_addr}))
      return "unknown identity/address/profile";
    if(!job.published_model || !job.published_program || job.model_generation==0 || job.program_generation==0)
      return "unpublished configuration";
    if(job.model_id!=fixture.metadata[0] || job.program_id!=fixture.metadata[1] ||
       job.profile!=fixture.metadata[2] || job.descriptor_count!=fixture.metadata[3] ||
       job.parameter_used!=fixture.metadata[4] || job.lut_used!=fixture.metadata[5])
      return "metadata differs from fixed fixture";
    if(!tensor_addresses_legal(job.input_addr,job.output_addr))
      return "invalid tensor base or exclusive end exceeds 64-bit address space";
    error_message=compare_bytes(job.weights,fixture.weights,0,8192,"weights");
    if(error_message!="") return error_message;
    error_message=compare_bytes(job.parameters,fixture.parameters,0,32768,"parameters");
    if(error_message!="") return error_message;
    error_message=compare_bytes(job.lut,fixture.lut,0,3072,"lut");
    if(error_message!="") return error_message;
    error_message=compare_bytes(job.descriptors,fixture.descriptors,0,1104,"descriptors");
    if(error_message!="") return error_message;
    return compare_bytes(job.input_bytes,fixture.input_bytes,job.input_addr,4040,"input");
  endfunction
  virtual function void write(abi2_uvm_job_request job);
    string reason;
    abi2_uvm_job_result result;
    received++; reason=mismatch(job);
    if(reason!="") begin rejected++; `uvm_error("W2B_BIND",reason) return; end
    if(seen.exists(job.key())) begin
      rejected++; `uvm_error("W2B_DUP","accepted request already predicted") return;
    end
    seen[job.key()]=1;
    result=abi2_uvm_job_result::type_id::create("fixture_expected");
    result.request=abi2_uvm_job_request::type_id::create("identity"); result.request.copy(job);
    result.output_addr=job.output_addr; result.output_bytes=new[16];
    for(int i=0;i<16;i++) result.output_bytes[i]=fixture.expected_bytes.get(i);
    result.success=1; result.error_code=0; result.input_beats=505;
    result.output_beats=2; result.terminal_count=1;
    // Timing is not predicted from fixture. Actual collector supplies B/completion.
    emitted++; expected_ap.write(result);
  endfunction
endclass
