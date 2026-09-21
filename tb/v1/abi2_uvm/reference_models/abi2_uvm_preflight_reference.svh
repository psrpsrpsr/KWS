// Independently authenticated image plus exactly one permitted illegal opcode.
// Only a repaired COPY is normalized for the existing full-image binder; the
// observed job remains immutable and the error expected never uses DUT output.
class abi2_uvm_preflight_reference extends abi2_uvm_fixture_reference;
  `uvm_component_utils(abi2_uvm_preflight_reference)
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  virtual function void write(abi2_uvm_job_request job);
    abi2_uvm_job_request checked;
    abi2_uvm_shadow_bytes repaired;
    abi2_uvm_job_result result;
    int index,offset;
    string reason;
    if(received>=3) begin super.write(job); return; end
    index=(received==0)?0:((received==1)?34:68); offset=index*16;
    received++;
    if(job==null || job.descriptors==null || !job.descriptors.is_frozen()) begin
      rejected++; `uvm_error("PREF_BIND","missing immutable descriptor snapshot") return;
    end
    if(job.descriptors.get(offset)!==(fixture.descriptors.get(offset)|8'h1f) ||
       job.program_generation!=received+1) begin
      rejected++; `uvm_error("PREF_BIND","wrong mutation or generation") return;
    end
    checked=abi2_uvm_job_request::type_id::create("checked_copy"); checked.copy(job);
    repaired=abi2_uvm_shadow_bytes::type_id::create("normalized_descriptor");
    for(int i=0;i<1104;i++) begin
      if(!job.descriptors.has(i)) begin rejected++; `uvm_error("PREF_BIND","missing descriptor byte") return; end
      void'(repaired.put(i,(i==offset)?fixture.descriptors.get(i):job.descriptors.get(i)));
    end
    repaired.freeze(); checked.descriptors=repaired;
    reason=mismatch(checked);
    if(reason!="" || seen.exists(job.key())) begin
      rejected++; `uvm_error("PREF_BIND",{"bad immutable image/duplicate: ",reason}) return;
    end
    seen[job.key()]=1;
    result=abi2_uvm_job_result::type_id::create("preflight_expected");
    result.request=abi2_uvm_job_request::type_id::create("identity"); result.request.copy(job);
    result.output_addr=job.output_addr; result.output_bytes=new[0];
    result.success=0; result.error_code=8'h02; result.input_beats=0;
    result.output_beats=0; result.terminal_count=1;
    emitted++; expected_ap.write(result);
  endfunction
endclass
