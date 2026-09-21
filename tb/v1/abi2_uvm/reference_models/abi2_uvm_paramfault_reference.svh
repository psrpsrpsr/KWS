// Independent full-image binding plus one illegal scalar-record version/type.
// Only a repaired COPY is normalized for the existing full-image binder; the
// observed job remains immutable and the error expected never uses DUT output.
class abi2_uvm_paramfault_reference extends abi2_uvm_fixture_reference;
  `uvm_component_utils(abi2_uvm_paramfault_reference)
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  virtual function void write(abi2_uvm_job_request job);
    abi2_uvm_job_request checked;
    abi2_uvm_shadow_bytes repaired;
    abi2_uvm_job_result result;
    int index,offset;
    string reason;
    if(received>=12) begin super.write(job); return; end
    index=(received%3==0)?3:((received%3==1)?695:1687);
    offset=(index+((received/3)%2))*16+15;
    received++;
    if(job==null || job.parameters==null || !job.parameters.is_frozen()) begin
      rejected++; `uvm_error("PARAM_BIND","missing immutable parameter snapshot") return;
    end
    if(job.parameters.get(offset)!==((received<=6)?(fixture.parameters.get(offset)^8'h01):((fixture.parameters.get(offset)&8'h0f)|8'hf0)) ||
       job.model_generation!=received+1 || job.program_generation!=1) begin
      rejected++; `uvm_error("PARAM_BIND","wrong mutation or generation") return;
    end
    checked=abi2_uvm_job_request::type_id::create("checked_copy"); checked.copy(job);
    repaired=abi2_uvm_shadow_bytes::type_id::create("normalized_descriptor");
    for(int i=0;i<32768;i++) begin
      if(!job.parameters.has(i)) begin rejected++; `uvm_error("PARAM_BIND","missing parameter byte") return; end
      void'(repaired.put(i,(i==offset)?fixture.parameters.get(i):job.parameters.get(i)));
    end
    repaired.freeze(); checked.parameters=repaired;
    reason=mismatch(checked);
    if(reason!="" || seen.exists(job.key())) begin
      rejected++; `uvm_error("PARAM_BIND",{"bad immutable image/duplicate: ",reason}) return;
    end
    seen[job.key()]=1;
    result=abi2_uvm_job_result::type_id::create("paramfault_expected");
    result.request=abi2_uvm_job_request::type_id::create("identity"); result.request.copy(job);
    result.output_addr=job.output_addr; result.output_bytes=new[0];
    result.success=0; result.error_code=8'h13; result.input_beats=0;
    result.output_beats=0; result.terminal_count=1;
    emitted++; expected_ap.write(result);
  endfunction
endclass
