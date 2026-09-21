// COMMIT rejects malformed staging without changing the published program.
// Expected error classes are contract constants; golden output stays independent.
class abi2_uvm_commit_mask_seq extends abi2_uvm_w3_control_seq;
  `uvm_object_utils(abi2_uvm_commit_mask_seq)
  logic [3:0] mask;
  function new(string name="commit_mask"); super.new(name); endfunction
  task body();
    abi2_uvm_axil_item op;
    op=abi2_uvm_axil_item::type_id::create("masked_write");
    op.write=1; op.addr=address; op.data=data; op.strb=mask; op.prot=0;
    intent_checker.add_intent(1,address,data,mask,0,0,0);
    start_item(op); finish_item(op);
    if(op.aborted || op.rsp!==0) `uvm_fatal("COMMIT_MASK","masked write failed")
  endtask
endclass

class abi2_uvm_commit_reject_test extends abi2_uvm_w3_test;
  `uvm_component_utils(abi2_uvm_commit_reject_test)
  int rejected_commits;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  task masked_write(int word_index,logic [31:0] value,logic [3:0] mask);
    abi2_uvm_commit_mask_seq seq;
    seq=abi2_uvm_commit_mask_seq::type_id::create("mask");
    seq.intent_checker=csr_checker; seq.address='h100+word_index*4; seq.data=value; seq.mask=mask;
    seq.start(axil_agent.seqr);
  endtask
  task stage_image(int partial_word=-1);
    abi2_uvm_w3_control_seq helper;
    helper=abi2_uvm_w3_control_seq::type_id::create("words");
    access(1,'h700,1);
    for(int i=0;i<276;i++) begin
      if(i==partial_word) masked_write(i,helper.word_value(fixture.descriptors,i*4),7);
      else access(1,'h100+i*4,helper.word_value(fixture.descriptors,i*4));
    end
    access(1,'h704,69); access(1,'h708,fixture.metadata[1]);
    access(1,'h70c,fixture.metadata[0]); access(1,'h710,2);
  endtask
  task reject_commit(string name,int detail);
    access(1,'h700,2,2);
    access(0,'h724,0,0,'h100|detail,1);
    access(0,'h714,0,0,'h20345,1); // profile=2, bank=1, valid, count=69
    access(0,'h718,0,0,1,1); access(0,'h71c,0,0,fixture.metadata[1],1);
    access(0,'h008,0,0,'h190,1);
    verify(collector.active_generation()==1 && collector.commits==1 && collector.publishes==1 &&
           collector.accepted==0 && memory_agent.monitor.ar_count==0 && memory_agent.monitor.aw_count==0 &&
           status_vif.busy===0 && status_vif.irq===0,"rejected COMMIT changed active state or launched work");
    rejected_commits++;
    $display("ABI2_COMMIT_REJECT case=%s detail=%0d active_generation=1 AR=0 AW=0",name,detail);
  endtask
  virtual task prepare_job(int index);
    abi2_uvm_w3_control_seq helper;
    logic [31:0] value;
    int pos;
    helper=abi2_uvm_w3_control_seq::type_id::create("helper");
    if(index==0) begin
      stage_image();
      access(1,'h704,0); reject_commit("count_zero",2);
      access(1,'h704,68); reject_commit("count_short",2);
      access(1,'h704,70); reject_commit("count_long",2); access(1,'h704,69);
      access(1,'h708,0); reject_commit("program_zero",1); access(1,'h708,fixture.metadata[1]);
      access(1,'h70c,fixture.metadata[0]^1); reject_commit("model_mismatch",5); access(1,'h70c,fixture.metadata[0]);
      access(1,'h710,1); reject_commit("profile_mismatch",6); access(1,'h710,2);
      for(int k=0;k<3;k++) begin
        pos=(k==0)?0:((k==1)?136:272);
        stage_image(pos);
        value=helper.word_value(fixture.descriptors,pos*4);
        masked_write(pos,value,0); // Zero strobe must not make missing byte valid.
        reject_commit($sformatf("missing_byte_%0d",k),3);
        masked_write(pos,value,8);
        access(0,'h100+pos*4,0,0,value,1);
      end
      value=helper.word_value(fixture.descriptors,0);
      access(1,'h100,value|32'h80); reject_commit("early_last",4); access(1,'h100,value);
      value=helper.word_value(fixture.descriptors,272*4);
      access(1,'h540,value&~32'h80); reject_commit("missing_last",4);
      verify(rejected_commits==11,"COMMIT reject matrix incomplete");
      // Leave staging invalid while the already-published program executes.
      $display("ABI2_COMMIT_PRESERVED rejected=11 active_generation=1 publishes=1");
    end else begin
      verify(scoreboard.matched==1,"original active program failed after rejects");
      value=helper.word_value(fixture.descriptors,272*4);
      access(1,'h540,value); access(1,'h700,2);
      access(0,'h724,0,0,0,1); access(0,'h718,0,0,2,1);
      access(0,'h714,0,0,'h20245,1);
      verify(collector.commits==2 && collector.publishes==1,"repair publication accounting");
      $display("ABI2_COMMIT_REPAIRED active_generation=2 prior_matched=1 publishes=1");
    end
  endtask
  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    if(jobs!=2) `uvm_fatal("COMMIT_CFG","requires two jobs")
    super.run_phase(phase);
    verify(rejected_commits==11 && collector.rejected==11 && collector.commits==2 &&
           scoreboard.matched==2,"missing reject/recovery evidence");
    $display("ABI2_UVM_RESULT suite=commitreject checks=%0d observed=%0d pending=%0d",
      checks+csr_checker.checks,csr_checker.completed,
      collector.pending_count()+scoreboard.pending_count()+actual_collector.pending_count());
    phase.drop_objection(this);
  endtask
endclass
