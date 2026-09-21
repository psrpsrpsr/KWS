// Synthetic analysis-event selftest; explicitly NOT a DUT recovery run.
class abi2_uvm_compute_abort_selftest extends uvm_test;
  `uvm_component_utils(abi2_uvm_compute_abort_selftest)
  abi2_uvm_compute_abort_collector collector;
  abi2_uvm_job_scoreboard scoreboard;
  abi2_uvm_job_request req;
  int checks,events;
  string variant;
  bit read_mode;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void verify(logic ok,string message);
    checks++; if(ok!==1) `uvm_error("ABORT_SELFTEST",message)
  endfunction
  function void build_phase(uvm_phase phase);
    int rc;
    super.build_phase(phase);
    collector=abi2_uvm_compute_abort_collector::type_id::create("collector",this);
    scoreboard=abi2_uvm_job_scoreboard::type_id::create("scoreboard",this);
    scoreboard.common_reset(1);
    rc=$value$plusargs("ACTUAL_VARIANT=%s",variant);
    read_mode=(variant=="read_burst" || variant=="read_burst_csr_before_irq" ||
               variant=="drain_read_byte" || variant=="drain_wrong_last" || variant=="drain_early_irq");
    collector.read_burst_mode=read_mode;
  endfunction
  function void connect_phase(uvm_phase phase);
    collector.actual_ap.connect(scoreboard.actual_imp);
    collector.expected_ap.connect(scoreboard.expected_imp);
  endfunction
  function void status_event(bit irq,longint unsigned cycle=1001);
    abi2_uvm_w3_status_event item;
    item=abi2_uvm_w3_status_event::type_id::create("status");
    item.irq=irq; item.busy=0; item.core_done=0; item.cycle=cycle;
    collector.write_ca_status(item); events++;
  endfunction
  function void csr(logic [11:0] address,logic [31:0] data,bit wr=0);
    abi2_uvm_axil_observation item;
    item=abi2_uvm_axil_observation::type_id::create("csr");
    item.event_kind=AXIL_RESPONSE_VISIBLE; item.write=wr; item.addr=address;
    item.rsp=0; item.data_read=data; item.data=data; item.strb=15;
    collector.write_ca_csr(item); events++;
  endfunction
  function void axi(abi2_uvm_axi_kind_e kind,int offset=0,int beats=1);
    abi2_uvm_axi_observation item;
    item=abi2_uvm_axi_observation::type_id::create("axi");
    item.kind=kind; item.addr=req.input_addr+offset; item.len=beats-1;
    item.last=(offset==120); item.cycle=100+offset/8;
    for(int i=0;i<8;i++) item.data[i*8+:8]=8'(offset+i);
    if(variant=="read_byte" && kind==ABI2_MEM_R && offset==0) item.data[0]=!item.data[0];
    if(variant=="drain_read_byte" && kind==ABI2_MEM_R && offset==0) item.data[0]=!item.data[0];
    if(variant=="drain_wrong_last" && kind==ABI2_MEM_R && offset==64) item.last=1;
    collector.write_ca_axi(item); events++;
  endfunction
  task run_phase(uvm_phase phase);
    abi2_uvm_job_result golden;
    phase.raise_objection(this);
    req=abi2_uvm_job_request::type_id::create("request");
    req.epoch=1; req.submission_uid=42; req.job_id='hbee0;
    req.model_generation=1; req.program_generation=1;
    req.input_addr=64'h1234567800001000; req.output_addr=64'h2345678900002000;
    req.input_bytes=abi2_uvm_shadow_bytes::type_id::create("input");
    for(int i=0;i<4040;i++) void'(req.input_bytes.put(req.input_addr+i,8'(i)));
    req.input_bytes.freeze();
    collector.write_ca_candidate(req); collector.write_ca_accepted(req);
    golden=abi2_uvm_job_result::type_id::create("golden");
    golden.request=abi2_uvm_job_request::type_id::create("identity"); golden.request.copy(req);
    golden.output_addr=req.output_addr; golden.success=1; golden.error_code=0;
    golden.input_beats=505; golden.output_beats=2; golden.output_bytes=new[16]; golden.terminal_count=1;
    collector.write_ca_expected(golden);
    if(variant=="duplicate_accept") collector.write_ca_accepted(req);
    if(variant=="early_irq") begin status_event(1,10); status_event(0,11); end
    if(variant=="unexpected_write") axi(ABI2_MEM_AW);
    if(variant=="unsupported_reset") axi(ABI2_MEM_RESET);
    if(read_mode) begin
      axi(ABI2_MEM_AR,0,16); axi(ABI2_MEM_R,0);
      csr('h004,2,1);
      for(int beat=1;beat<16;beat++) begin
        if(variant=="drain_early_irq" && beat==15) begin status_event(1,114); status_event(0,115); end
        axi(ABI2_MEM_R,beat*8);
      end
    end else begin
    for(int base=0;base<505;base+=16) begin
      int count; count=(505-base<16)?505-base:16;
      axi(ABI2_MEM_AR,base*8,count);
      for(int beat=0;beat<count;beat++) axi(ABI2_MEM_R,(base+beat)*8);
    end
    csr('h004,2,1);
    end
    if(variant!="csr_before_irq" && variant!="read_burst_csr_before_irq") status_event(1);
    csr('h008,(variant=="wrong_status")?'h1d5:'h1d4);
    csr('h00c,(variant=="wrong_error")?3:'he);
    csr('h028,(variant=="job_id")?'hbeef:'hbee0);
    if(variant=="csr_before_irq" || variant=="read_burst_csr_before_irq") status_event(1);
    verify(scoreboard.matched==1 && collector.completed==1,"missing terminal result");
    csr('h008,'h1d4); csr('h00c,'he); csr('h028,'hbee0); status_event(1);
    verify(scoreboard.matched==1 && collector.completed==1,"duplicate terminal result");
    scoreboard.finish_checks();
    $display("ABI2_UVM_RESULT suite=abortself checks=%0d observed=%0d pending=%0d",
      checks+collector.checks+scoreboard.checks,events,collector.pending_count()+scoreboard.pending_count());
    phase.drop_objection(this);
  endtask
endclass
