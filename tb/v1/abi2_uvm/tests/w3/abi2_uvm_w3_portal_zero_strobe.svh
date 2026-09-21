// Characterization, NOT an approved new ABI rule or a normal inference test.
// Demonstrates the existing metadata side effect so the owner can decide the
// contract before RTL or the already-tested shadow is changed.
class abi2_uvm_w3_zero_write_seq extends uvm_sequence#(abi2_uvm_axil_item);
  `uvm_object_utils(abi2_uvm_w3_zero_write_seq)
  abi2_uvm_csr_scoreboard checker_component;
  logic [11:0] address;
  function new(string name="zero_write"); super.new(name); endfunction
  task body();
    abi2_uvm_axil_item op;
    op=abi2_uvm_axil_item::type_id::create("zero_strobe_op");
    op.write=1; op.addr=address; op.data=32'hdeadbeef; op.strb=0; op.prot=0;
    checker_component.add_intent(1,address,op.data,0,0,0,0);
    start_item(op); finish_item(op);
    if(op.aborted || op.rsp!==0) `uvm_fatal("W3_ACCESS","zero-strobe access did not return OKAY")
  endtask
endclass

class abi2_uvm_w3_portal_zero_strobe_test extends abi2_uvm_w3_test;
  `uvm_component_utils(abi2_uvm_w3_portal_zero_strobe_test)
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  task run_phase(uvm_phase phase);
    abi2_uvm_w3_zero_write_seq zero_seq;
    logic [31:0] expected_value[6];
    int unsigned reads_before,writes_before,compute_before,accepted_before;
    phase.raise_objection(this);
    // Keep an outer objection while the full real-job parent test runs first.
    super.run_phase(phase);
    reads_before=memory_agent.monitor.r_count; writes_before=memory_agent.monitor.w_count;
    compute_before=status_vif.compute_valid_cycles; accepted_before=collector.accepted;
    expected_value[0]=fixture.metadata[0]; expected_value[1]=2;
    expected_value[2]=1700; expected_value[3]=3072;
    expected_value[4]=0; expected_value[5]=0;
    for(int i=0;i<6;i++) begin
      if(i!=0) access(1,'h800,2);
      access(0,'h008,0,0,32'h190,1);
      access(0,'h808+i*4,0,0,expected_value[i],1);
      zero_seq=abi2_uvm_w3_zero_write_seq::type_id::create("zero_metadata_write");
      zero_seq.address='h808+i*4; zero_seq.checker_component=csr_checker;
      zero_seq.start(axil_agent.seqr);
      access(0,'h808+i*4,0,0,expected_value[i],1);
      // Explicitly observe existing RTL behavior; this is the decision subject.
      access(0,'h008,0,0,32'h100,1);
      verify(!collector.model_is_valid(),"shadow and observed MODEL_VALID disagree");
      access(1,'h004,1,2);
      `uvm_info("W3_ZERO_STROBE",$sformatf("addr=%03h WSTRB=0 data_unchanged=1 STATUS_before=190 STATUS_after=100 START_response=SLVERR",'h808+i*4),UVM_LOW)
    end
    access(1,'h800,2); access(0,'h008,0,0,32'h190,1);
    repeat(8) @(negedge axil_cfg.vif.clk_i);
    verify(collector.accepted==accepted_before && reference_model.emitted==jobs && scoreboard.pending_count()==0,
           "characterization unexpectedly accepted numerical job");
    verify(memory_agent.monitor.r_count==reads_before && memory_agent.monitor.w_count==writes_before &&
           status_vif.compute_valid_cycles==compute_before,"invalidated-model START caused DMA/compute");
    verify(collector.pending_count()==0 && axil_agent.mon.pending_count()==0 && actual_collector.pending_count()==0,
           "characterization pending request");
    verify(csr_checker.submitted==csr_checker.completed && csr_checker.pending==null &&
           csr_checker.intent_q.size()==0,"characterization CSR conservation");
    $display("ABI2_W3_PORTAL_CHARACTERIZATION metadata_cases=6 extra_accepted=0 extra_dma_reads=0 extra_dma_writes=0 model_republished=1");
    $display("ABI2_UVM_RESULT suite=w3portal checks=%0d observed=%0d pending=%0d",
      checks+csr_checker.checks+collector.checks,csr_checker.completed,
      collector.pending_count()+axil_agent.mon.pending_count()+scoreboard.pending_count());
    phase.drop_objection(this);
  endtask
endclass
