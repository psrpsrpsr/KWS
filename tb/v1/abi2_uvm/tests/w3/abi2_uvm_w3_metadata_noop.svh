// D04 approved contract regression. Objects generate traffic; passive components
// check observed CSR responses and independently reconstruct the numerical job.
class abi2_uvm_w3_masked_write_seq extends uvm_sequence#(abi2_uvm_axil_item);
  `uvm_object_utils(abi2_uvm_w3_masked_write_seq)
  abi2_uvm_csr_scoreboard checker_component;
  logic [11:0] address;
  logic [31:0] data;
  logic [3:0] strobe;
  function new(string name="masked_write"); super.new(name); endfunction
  task body();
    abi2_uvm_axil_item op;
    op=abi2_uvm_axil_item::type_id::create("metadata_write");
    op.write=1; op.addr=address; op.data=data; op.strb=strobe; op.prot=0;
    checker_component.add_intent(1,address,data,strobe,0,0,0);
    start_item(op); finish_item(op);
    if(op.aborted || op.rsp!==0) `uvm_fatal("D04_ACCESS","metadata write did not return OKAY")
  endtask
endclass

class abi2_uvm_w3_metadata_noop_test extends abi2_uvm_w3_test;
  `uvm_component_utils(abi2_uvm_w3_metadata_noop_test)
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  task masked_write(logic [11:0] address,logic [31:0] data,logic [3:0] strobe);
    abi2_uvm_w3_masked_write_seq seq;
    seq=abi2_uvm_w3_masked_write_seq::type_id::create("masked_write");
    seq.address=address; seq.data=data; seq.strobe=strobe; seq.checker_component=csr_checker;
    seq.start(axil_agent.seqr);
  endtask
  virtual task before_start();
    logic [31:0] values[6];
    int accepted_before,reads_before,writes_before,publishes_before,commits_before;
    values[0]=fixture.metadata[0]; values[1]=2; values[2]=1700;
    values[3]=3072; values[4]=0; values[5]=0;
    accepted_before=collector.accepted;
    reads_before=memory_agent.monitor.r_count; writes_before=memory_agent.monitor.w_count;
    // Every nonzero mask must still invalidate, including same-value writes
    // and masks that select only reserved bytes in narrow metadata fields.
    for(int i=0;i<6;i++) begin
      for(int mask=1;mask<16;mask++) begin
        access(0,'h008,0,0,'h190,1);
        masked_write('h808+4*i,values[i],mask);
        access(0,'h808+4*i,0,0,values[i],1);
        access(0,'h008,0,0,'h100,1);
        verify(!collector.model_is_valid(),"nonzero metadata strobe failed to invalidate shadow");
        // Empty writes must not revalidate an already-invalid model either.
        masked_write('h808+4*i,'hdeadbeef,0);
        access(0,'h808+4*i,0,0,values[i],1);
        access(0,'h008,0,0,'h100,1);
        access(1,'h004,1,2); // Invalid model: START must remain rejected.
        access(1,'h800,2);
        `uvm_info("D04_NONZERO",$sformatf("addr=%03h mask=%01h same_data=1 invalidated=1 empty_kept_invalid=1 START=SLVERR",'h808+4*i,mask),UVM_LOW)
      end
    end
    publishes_before=collector.publishes; commits_before=collector.commits;
    // Crucial ordering: after these six empty writes there is NO publish,
    // reload, reset or COMMIT before the parent's fully checked real START.
    for(int i=0;i<6;i++) begin
      masked_write('h808+4*i,'hdeadbeef,0);
      access(0,'h808+4*i,0,0,values[i],1);
      access(0,'h008,0,0,'h190,1);
      verify(collector.model_is_valid(),"empty metadata write invalidated shadow");
      `uvm_info("D04_NOOP",$sformatf("addr=%03h WSTRB=0 data_unchanged=1 STATUS=190",'h808+4*i),UVM_LOW)
    end
    verify(collector.publishes==publishes_before && collector.commits==commits_before,
           "empty writes changed publication accounting");
    verify(collector.accepted==accepted_before && memory_agent.monitor.r_count==reads_before &&
           memory_agent.monitor.w_count==writes_before && !memory_agent.monitor.read_pending &&
           !memory_agent.monitor.write_pending,"rejected START caused DMA/accepted job");
    $display("ABI2_D04_CHECKED zero_valid=6 nonzero_invalidates=90 zero_invalid=90 rejected_starts=90 no_republish_before_job=1");
  endtask
endclass
