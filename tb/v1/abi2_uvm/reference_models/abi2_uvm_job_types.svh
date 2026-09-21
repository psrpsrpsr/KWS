// Objects, not components. Unknown/unwritten bytes must not become zero goldens.
class abi2_uvm_shadow_bytes extends uvm_object;
  `uvm_object_utils(abi2_uvm_shadow_bytes)
  protected logic [7:0] bytes_by_addr[longint unsigned];
  protected bit frozen;
  function new(string name="abi2_uvm_shadow_bytes"); super.new(name); endfunction
  function bit put(longint unsigned address, logic [7:0] value);
    if(frozen || $isunknown(value)) return 0;
    bytes_by_addr[address]=value; return 1;
  endfunction
  function bit has(longint unsigned address); return bytes_by_addr.exists(address)!=0; endfunction
  function logic [7:0] get(longint unsigned address);
    if(!has(address)) return 8'hxx;
    return bytes_by_addr[address];
  endfunction
  function int size(); return bytes_by_addr.num(); endfunction
  function void freeze(); frozen=1; endfunction
  function bit is_frozen(); return frozen; endfunction
  function bit known_range(longint unsigned address, int count);
    if(count<0 || (count>0 && address+count-1<address)) return 0;
    for(int i=0;i<count;i++) if(!has(address+i)) return 0;
    return 1;
  endfunction
  virtual function void do_copy(uvm_object rhs);
    abi2_uvm_shadow_bytes r;
    super.do_copy(rhs);
    if(!$cast(r,rhs)) `uvm_fatal("W2_COPY","wrong byte-state type")
    bytes_by_addr.delete();
    foreach(r.bytes_by_addr[a]) bytes_by_addr[a]=r.bytes_by_addr[a];
    frozen=r.frozen;
  endfunction
  function abi2_uvm_shadow_bytes snapshot();
    abi2_uvm_shadow_bytes result;
    result=abi2_uvm_shadow_bytes::type_id::create("frozen_bytes");
    result.copy(this); result.freeze(); return result;
  endfunction
endclass

class abi2_uvm_job_request extends uvm_sequence_item;
  `uvm_object_utils(abi2_uvm_job_request)
  int unsigned epoch, model_generation, program_generation;
  longint unsigned submission_uid, request_cycle, visible_cycle;
  logic [15:0] job_id;
  logic [31:0] model_id, program_id;
  logic [63:0] input_addr, output_addr;
  logic [7:0] profile;
  int unsigned descriptor_count, parameter_used, lut_used;
  bit published_model, published_program;
  abi2_uvm_shadow_bytes weights, parameters, lut, descriptors, input_bytes;
  function new(string name="abi2_uvm_job_request"); super.new(name); endfunction
  function string key();
    return $sformatf("%0d:%0d:%0d:%0d:%0d",epoch,submission_uid,
                     model_generation,program_generation,job_id);
  endfunction
  virtual function void do_copy(uvm_object rhs);
    abi2_uvm_job_request r;
    super.do_copy(rhs);
    if(!$cast(r,rhs)) `uvm_fatal("W2_COPY","wrong job-request type")
    epoch=r.epoch; submission_uid=r.submission_uid; job_id=r.job_id;
    model_generation=r.model_generation; program_generation=r.program_generation;
    request_cycle=r.request_cycle; visible_cycle=r.visible_cycle;
    input_addr=r.input_addr; output_addr=r.output_addr;
    model_id=r.model_id; program_id=r.program_id; profile=r.profile;
    descriptor_count=r.descriptor_count; parameter_used=r.parameter_used; lut_used=r.lut_used;
    published_model=r.published_model; published_program=r.published_program;
    if(r.weights!=null) weights=r.weights.snapshot(); else weights=null;
    if(r.parameters!=null) parameters=r.parameters.snapshot(); else parameters=null;
    if(r.lut!=null) lut=r.lut.snapshot(); else lut=null;
    if(r.descriptors!=null) descriptors=r.descriptors.snapshot(); else descriptors=null;
    if(r.input_bytes!=null) input_bytes=r.input_bytes.snapshot(); else input_bytes=null;
  endfunction
endclass

// Expected and actual use the same value container, but independent streams.
// A later bus collector, not the memory driver, supplies actual job summaries.
class abi2_uvm_job_result extends uvm_sequence_item;
  `uvm_object_utils(abi2_uvm_job_result)
  abi2_uvm_job_request request;
  logic [7:0] output_bytes[];
  logic [63:0] output_addr;
  logic [7:0] error_code;
  logic success;
  int unsigned input_beats, output_beats, terminal_count;
  longint unsigned final_b_cycle, completion_cycle;
  function new(string name="abi2_uvm_job_result"); super.new(name); endfunction
  function string key(); return request.key(); endfunction
  virtual function void do_copy(uvm_object rhs);
    abi2_uvm_job_result r;
    super.do_copy(rhs);
    if(!$cast(r,rhs)) `uvm_fatal("W2_COPY","wrong job-result type")
    if(r.request==null) `uvm_fatal("W2_COPY","result lacks job identity")
    request=abi2_uvm_job_request::type_id::create("result_identity"); request.copy(r.request);
    output_bytes=new[r.output_bytes.size()];
    foreach(r.output_bytes[i]) output_bytes[i]=r.output_bytes[i];
    output_addr=r.output_addr; error_code=r.error_code; success=r.success;
    input_beats=r.input_beats; output_beats=r.output_beats; terminal_count=r.terminal_count;
    final_b_cycle=r.final_b_cycle; completion_cycle=r.completion_cycle;
  endfunction
endclass
