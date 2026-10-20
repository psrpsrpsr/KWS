// Objects hold authenticated offline vectors; they are not UVM components.
class abi2_uvm_audio_vectors extends uvm_object;
  `uvm_object_utils(abi2_uvm_audio_vectors)
  abi2_uvm_shadow_bytes inputs[],outputs[];
  int first,count;
  function new(string name="audio_vectors"); super.new(name); endfunction
  function void load(string directory);
    abi2_uvm_sample0_fixture reader;
    first=0; count=2;
    void'($value$plusargs("AUDIO_FIRST=%d",first));
    void'($value$plusargs("AUDIO_COUNT=%d",count));
    if(first<0 || count<1 || count>4 || first+count>100)
      `uvm_fatal("AUDIO_ASSET","invalid batch range")
    reader=abi2_uvm_sample0_fixture::type_id::create("byte_reader");
    inputs=new[count]; outputs=new[count];
    for(int n=0;n<count;n++) begin
      inputs[n]=reader.read_bytes($sformatf("%s/audio_%0d_input.mem",directory,first+n),4040);
      outputs[n]=reader.read_bytes($sformatf("%s/audio_%0d_expected.mem",directory,first+n),16);
      for(int i=12;i<16;i++) if(outputs[n].get(i)!==0)
        `uvm_fatal("AUDIO_ASSET","nonzero output padding")
    end
  endfunction
endclass

// Component: select an offline numerical result by full accepted input bytes,
// never by sequence index, DUT DMA data or DUT outputs. Super.write independently
// checks the accepted model/program snapshot, metadata, address and identity.
class abi2_uvm_audio_reference extends abi2_uvm_fixture_reference;
  `uvm_component_utils(abi2_uvm_audio_reference)
  abi2_uvm_audio_vectors vectors;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    vectors=abi2_uvm_audio_vectors::type_id::create("private_vectors");
    vectors.load(fixture_directory);
  endfunction
  virtual function void write(abi2_uvm_job_request job);
    int selected; bit same_input;
    selected=-1;
    if(job==null || job.input_bytes==null) begin
      received++; rejected++; `uvm_error("AUDIO_BIND","missing accepted input snapshot") return;
    end
    if(!job.input_bytes.is_frozen()) begin
      received++; rejected++; `uvm_error("AUDIO_BIND","mutable accepted input") return;
    end
    for(int n=0;n<vectors.count;n++) begin
      same_input=1;
      for(int i=0;i<4040;i++) begin
        checks++;
        if(!job.input_bytes.has(job.input_addr+i) ||
           job.input_bytes.get(job.input_addr+i)!==vectors.inputs[n].get(i)) begin
          same_input=0; break;
        end
      end
      if(same_input) begin
        if(selected>=0) for(int i=0;i<16;i++)
          if(vectors.outputs[n].get(i)!==vectors.outputs[selected].get(i)) begin
            received++; rejected++; `uvm_error("AUDIO_AMBIG","identical inputs with different oracles") return;
          end
        selected=n;
      end
    end
    if(selected<0) begin
      received++; rejected++; `uvm_error("AUDIO_BIND","input not in authenticated corpus") return;
    end
    fixture.input_bytes=vectors.inputs[selected]; fixture.expected_bytes=vectors.outputs[selected];
    super.write(job);
  endfunction
endclass
