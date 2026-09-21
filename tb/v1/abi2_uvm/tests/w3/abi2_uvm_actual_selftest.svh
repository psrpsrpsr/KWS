// Synthetic observation tests of the actual collector, not DUT simulation.
class abi2_uvm_actual_selftest extends uvm_test;
  `uvm_component_utils(abi2_uvm_actual_selftest)
  abi2_uvm_w3_actual_collector collector;
  uvm_analysis_imp#(abi2_uvm_job_result,abi2_uvm_actual_selftest) result_imp;
  abi2_uvm_job_request req;
  int checks,received,events;
  string variant;
  function new(string name,uvm_component parent);
    super.new(name,parent); result_imp=new("result_imp",this);
  endfunction
  function void verify(logic ok,string message);
    checks++; if(ok!==1) `uvm_error("ACTUAL_SELFTEST",message)
  endfunction
  function void build_phase(uvm_phase phase);
    int rc;
    super.build_phase(phase);
    collector=abi2_uvm_w3_actual_collector::type_id::create("collector",this);
    rc=$value$plusargs("ACTUAL_VARIANT=%s",variant);
  endfunction
  function void connect_phase(uvm_phase phase); collector.actual_ap.connect(result_imp); endfunction
  function void write(abi2_uvm_job_result r);
    received++;
    verify(r.key()==req.key() && r.success===1 && r.error_code===0,"result identity/status");
    // Negative AW case: collector must preserve the observed bad address,
    // while W3_JOB independently rejects its disagreement with the request.
    verify(r.output_addr===(req.output_addr+((variant=="aw_address")?8:0)) && r.input_beats==505 && r.output_beats==2 &&
           r.terminal_count==1 && r.final_b_cycle==1000 && r.completion_cycle==1001,"result framing/timing");
    for(int i=0;i<16;i++) verify(r.output_bytes[i]===8'(i+32),"actual W bytes not reconstructed");
  endfunction
  function void status_event(bit irq,longint unsigned cycle=1001);
    abi2_uvm_w3_status_event item;
    item=abi2_uvm_w3_status_event::type_id::create("status");
    item.irq=irq; item.busy=0; item.core_done=0; item.cycle=cycle;
    collector.write_w3_status(item); events++;
  endfunction
  function void csr(logic [11:0] address,logic [31:0] data);
    abi2_uvm_axil_observation item;
    item=abi2_uvm_axil_observation::type_id::create("csr");
    item.event_kind=AXIL_RESPONSE_VISIBLE; item.write=0; item.addr=address;
    item.rsp=0; item.data_read=data;
    collector.write_w3_csr(item); events++;
  endfunction
  function void axi(abi2_uvm_axi_kind_e kind,int offset=0,int beats=1);
    abi2_uvm_axi_observation item;
    item=abi2_uvm_axi_observation::type_id::create("axi");
    item.kind=kind; item.addr=((kind==ABI2_MEM_AR || kind==ABI2_MEM_R)?req.input_addr:req.output_addr)+offset;
    item.len=beats-1; item.cache=3; item.prot=0; item.qos=0; item.lock=0;
    item.strb='hff; item.cycle=1000;
    for(int i=0;i<8;i++) item.data[i*8+:8]=(kind==ABI2_MEM_R)?8'(offset+i):8'(offset+i+32);
    if(variant=="ar_address" && kind==ABI2_MEM_AR && offset==0) item.addr+=8;
    if(variant=="aw_address" && kind==ABI2_MEM_AW) item.addr+=8;
    if(variant=="read_byte" && kind==ABI2_MEM_R && offset==0) item.data[0]=!item.data[0];
    if(variant=="write_strobe" && kind==ABI2_MEM_W && offset==0) item.strb='hfe;
    collector.write_w3_axi(item); events++;
  endfunction
  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    req=abi2_uvm_job_request::type_id::create("request");
    req.epoch=1; req.submission_uid=42; req.job_id='hbee0;
    req.model_generation=1; req.program_generation=1;
    req.input_addr=64'h1234567800001000; req.output_addr=64'h2345678900002000;
    req.input_bytes=abi2_uvm_shadow_bytes::type_id::create("independent_input");
    for(int i=0;i<4040;i++) void'(req.input_bytes.put(req.input_addr+i,8'(i)));
    req.input_bytes.freeze();
    if(variant=="unowned_dma") axi(ABI2_MEM_AR,0,16);
    collector.write_w3_candidate(req); collector.write_w3_accepted(req);
    if(variant=="duplicate_accept") collector.write_w3_accepted(req);
    if(variant=="early_irq") begin status_event(1,10); status_event(0,11); end
    if(variant=="early_done") csr('h008,'h1d2);
    if(variant=="unsupported_reset") axi(ABI2_MEM_RESET);
    for(int base=0;base<505;base+=16) begin
      int count; count=(505-base<16)?505-base:16;
      axi(ABI2_MEM_AR,base*8,count);
      for(int beat=0;beat<count;beat++) axi(ABI2_MEM_R,(base+beat)*8);
    end
    axi(ABI2_MEM_AW,0,2); axi(ABI2_MEM_W,0); axi(ABI2_MEM_W,8); axi(ABI2_MEM_B);
    if(variant!="csr_before_irq") status_event(1);
    csr('h008,'h1d2); csr('h00c,0); csr('h028,(variant=="job_id")?'hbeef:'hbee0);
    if(variant=="csr_before_irq") status_event(1);
    verify(received==1 && collector.completed==1,"missing/duplicate terminal result");
    // Repeated visible state must not publish duplicate results.
    csr('h008,'h1d2); csr('h00c,0); csr('h028,'hbee0); status_event(1);
    verify(received==1,"repeated observations published duplicate result");
    $display("ABI2_UVM_RESULT suite=actual checks=%0d observed=%0d pending=%0d",
      checks+collector.checks,events,collector.pending_count());
    phase.drop_objection(this);
  endtask
endclass
