// Synthetic passive-collector tests: not DUT or numerical inference evidence.
class abi2_uvm_matrix_selftest extends uvm_test;
  `uvm_component_utils(abi2_uvm_matrix_selftest)
  abi2_uvm_readmatrix_collector rd;
  abi2_uvm_writematrix_actual wr;
  abi2_uvm_resetmatrix_actual recovery;
  abi2_uvm_job_scoreboard rd_jobs,wr_jobs;
  int checks;
  string variant="positive";
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    rd=abi2_uvm_readmatrix_collector::type_id::create("rd",this);
    wr=abi2_uvm_writematrix_actual::type_id::create("wr",this); wr.allow_full_output_error=1;
    recovery=abi2_uvm_resetmatrix_actual::type_id::create("recovery",this);
    rd_jobs=abi2_uvm_job_scoreboard::type_id::create("rd_jobs",this); rd_jobs.common_reset(1);
    wr_jobs=abi2_uvm_job_scoreboard::type_id::create("wr_jobs",this); wr_jobs.common_reset(1);
  endfunction
  function void connect_phase(uvm_phase phase);
    rd.actual_ap.connect(rd_jobs.actual_imp); wr.actual_ap.connect(wr_jobs.actual_imp);
  endfunction
  function void verify(bit ok,string message);
    checks++; if(!ok) `uvm_error("MATRIX_SELF",message)
  endfunction
  function abi2_uvm_job_request request();
    abi2_uvm_job_request j;
    j=abi2_uvm_job_request::type_id::create("synthetic_identity");
    j.epoch=1; j.submission_uid=1; j.job_id='hbee0; j.input_addr='h1000; j.output_addr='h3000;
    j.input_bytes=abi2_uvm_shadow_bytes::type_id::create("independent_input");
    for(int i=0;i<4040;i++) void'(j.input_bytes.put(j.input_addr+i,i));
    j.input_bytes.freeze(); return j;
  endfunction
  function abi2_uvm_job_result expected(abi2_uvm_job_request j,bit writing);
    abi2_uvm_job_result e;
    e=abi2_uvm_job_result::type_id::create("independent_policy"); e.request=j;
    e.output_addr=j.output_addr; e.success=0; e.error_code=writing?4:3;
    e.input_beats=writing?505:16; e.output_beats=writing?2:0; e.terminal_count=1;
    e.output_bytes=new[writing?16:0]; foreach(e.output_bytes[i]) e.output_bytes[i]=(i==0)?8'ha5:i;
    return e;
  endfunction
  function abi2_uvm_axi_observation bus(abi2_uvm_axi_kind_e kind);
    abi2_uvm_axi_observation o;
    o=abi2_uvm_axi_observation::type_id::create("observed"); o.kind=kind;
    o.id=0; o.resp=0; o.cache=3; o.prot=0; o.qos=0; o.lock=0;
    return o;
  endfunction
  function void csr(bit writing,int address,int data);
    abi2_uvm_axil_observation o;
    o=abi2_uvm_axil_observation::type_id::create("csr"); o.event_kind=AXIL_RESPONSE_VISIBLE;
    o.write=0; o.rsp=0; o.addr=address; o.data_read=data;
    if(writing) wr.write_w3_csr(o); else rd.write_rm_csr(o);
  endfunction
  task run_phase(uvm_phase phase);
    abi2_uvm_job_request j;
    abi2_uvm_axi_observation o;
    abi2_uvm_w3_status_event s;
    int rc;
    phase.raise_objection(this); rc=$value$plusargs("MATRIX_VARIANT=%s",variant);
    j=request();
    rd_jobs.write_expected_job(expected(j,0)); rd.write_rm_candidate(j); rd.write_rm_accepted(j);
    o=bus(ABI2_MEM_AR); o.addr=j.input_addr; o.len=15; rd.write_rm_axi(o);
    for(int b=0;b<16;b++) begin
      o=bus(ABI2_MEM_R); o.addr=j.input_addr+b*8; o.last=(b==15); o.resp=(b==0)?2:0; o.cycle=b+1;
      for(int i=0;i<8;i++) o.data[i*8+:8]=b*8+i;
      if(b==0 && variant=="read_resp") o.resp=0;
      if(b==3 && variant=="read_byte") o.data[0]=~o.data[0];
      if(b==4 && variant=="read_last") o.last=1;
      rd.write_rm_axi(o);
    end
    s=abi2_uvm_w3_status_event::type_id::create("status"); s.irq=1; s.busy=0; s.core_done=0; s.cycle=20;
    rd.write_rm_status(s); csr(0,'h008,'h1d4); csr(0,'h00c,'h13000003); csr(0,'h028,'hbee0);
    rd_jobs.finish_checks();
    wr_jobs.write_expected_job(expected(j,1)); wr.write_w3_candidate(j); wr.write_w3_accepted(j);
    for(int b=0;b<505;b++) begin
      if(b%16==0) begin o=bus(ABI2_MEM_AR); o.addr=j.input_addr+b*8; o.len=(b==496)?8:15; wr.write_w3_axi(o); end
      o=bus(ABI2_MEM_R); o.addr=j.input_addr+b*8; o.last=(b%16==15 || b==504); o.cycle=b+1;
      for(int i=0;i<8;i++) o.data[i*8+:8]=b*8+i;
      wr.write_w3_axi(o);
    end
    o=bus(ABI2_MEM_AW); o.addr=j.output_addr; o.len=1; wr.write_w3_axi(o);
    for(int b=0;b<2;b++) begin
      o=bus(ABI2_MEM_W); o.addr=j.output_addr+b*8; o.strb='hff; o.last=(b==1);
      for(int i=0;i<8;i++) o.data[i*8+:8]=b*8+i;
      if(b==0) o.data[7:0]=8'ha5;
      if(b==0 && variant=="write_byte") o.data[0]=~o.data[0];
      // Byte zero already equals the untouched memory sentinel. Dropping only
      // its strobe isolates the protocol checker from byte-mismatch checkers.
      if(b==0 && variant=="write_strobe") o.strb='hfe;
      wr.write_w3_axi(o);
    end
    o=bus(ABI2_MEM_B); o.resp=2; o.cycle=510; wr.write_w3_axi(o);
    s.cycle=512; wr.write_w3_status(s); csr(1,'h008,'h1d4); csr(1,'h00c,4); csr(1,'h028,'hbee0);
    wr_jobs.finish_checks();
    if(variant!="reset_unowned") begin
      recovery.write_w3_candidate(j); recovery.write_w3_accepted(j);
      o=bus(ABI2_MEM_AR); o.addr=j.input_addr; o.len=15; recovery.write_w3_axi(o);
      o=bus(ABI2_MEM_R); o.addr=j.input_addr; for(int i=0;i<8;i++) o.data[i*8+:8]=i; recovery.write_w3_axi(o);
    end
    o=bus(ABI2_MEM_RESET); recovery.write_w3_axi(o);
    if(variant=="reset_duplicate") recovery.write_w3_axi(o);
    s.irq=(variant=="ghost_irq"); s.busy=0; s.core_done=0; recovery.write_w3_status(s);
    verify(rd_jobs.matched==1 && wr_jobs.matched==1 && recovery.pending_count()==0,"synthetic accounting");
    $display("ABI2_MATRIX_SELF variant=%s read_matched=1 write_matched=1 cancelled=%0d pending=0",variant,recovery.cancelled);
    $display("ABI2_UVM_RESULT suite=matrixself checks=%0d observed=3 pending=%0d",
      checks+rd.checks+wr.checks+recovery.checks+rd_jobs.checks+wr_jobs.checks,
      rd_jobs.pending_count()+wr_jobs.pending_count()+recovery.pending_count());
    phase.drop_objection(this);
  endtask
endclass
