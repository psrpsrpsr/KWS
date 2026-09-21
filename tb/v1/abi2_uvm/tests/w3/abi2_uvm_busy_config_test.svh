// Real busy CSR protection and concurrent inactive-bank staging, per the
// architecture guide. No changes to active program until idle COMMIT.
class abi2_uvm_busy_config_test extends abi2_uvm_w3_test;
  `uvm_component_utils(abi2_uvm_busy_config_test)
  int rejected_writes,staged_words;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  task reject_write(logic [11:0] address,logic [31:0] value);
    logic [31:0] before_value;
    before_value=collector.reg_value(address);
    access(0,'h008,0,0,'h191,1);
    verify(status_vif.busy===1,"busy protection stimulus missed busy window");
    access(1,address,value,2);
    if(address!='h004 && address!='h700 && address!='h800)
      access(0,address,0,0,before_value,1);
    verify(collector.model_is_valid() && collector.active_generation()==1 &&
           collector.accepted==1,"rejected write changed active ownership/configuration");
    rejected_writes++;
    `uvm_info("BUSY_REJECT",$sformatf("addr=%03h data=%08h rsp=SLVERR",address,value),UVM_LOW)
  endtask
  virtual task after_start();
    abi2_uvm_w3_control_seq helper;
    logic [31:0] word_data;
    if(collector.accepted!=1) return;
    helper=abi2_uvm_w3_control_seq::type_id::create("word_helper");
    reject_write('h004,1); reject_write('h004,4);
    for(int i=0;i<5;i++) reject_write('h018+i*4,'hdeadbeef);
    reject_write('h800,1); reject_write('h800,2);
    for(int i=0;i<6;i++) reject_write('h808+i*4,'hdeadbeef);
    for(int i=0;i<4;i++) reject_write('h820+i*4,(i==3)?1:'hdeadbeef);
    for(int i=0;i<6;i++) reject_write('h830+i*4,(i==5)?1:'hdeadbeef);
    for(int i=0;i<3;i++) reject_write('h848+i*4,(i==2)?1:'hdeadbeef);
    // CLEAR and writes apply only to the inactive bank and are legal while busy.
    access(1,'h700,1);
    for(int i=0;i<276;i++) begin
      word_data=helper.word_value(fixture.descriptors,i*4);
      verify(status_vif.busy===1,"staging stimulus escaped busy window");
      access(1,'h100+i*4,word_data);
      access(0,'h100+i*4,0,0,word_data,1);
      staged_words++;
    end
    access(1,'h704,69); access(1,'h708,fixture.metadata[1]);
    access(1,'h70c,fixture.metadata[0]); access(1,'h710,2);
    access(0,'h704,0,0,69,1); access(0,'h708,0,0,fixture.metadata[1],1);
    access(0,'h70c,0,0,fixture.metadata[0],1); access(0,'h710,0,0,2,1);
    // All other COMMIT prerequisites are now valid: refusal isolates busy.
    reject_write('h700,2);
    access(0,'h718,0,0,1,1); access(0,'h71c,0,0,fixture.metadata[1],1);
    verify(rejected_writes==29 && collector.commits==1 && collector.publishes==1,
           "busy access count or publication changed");
    $display("ABI2_BUSY_CONFIG rejected=29 staged_words=276 staging_metadata=4 active_generation=1");
  endtask
  virtual task prepare_job(int index);
    if(index==1) begin
      verify(status_vif.busy===0 && scoreboard.matched==1,"idle recommit before first result retired");
      access(1,'h700,2);
      access(0,'h718,0,0,2,1); access(0,'h71c,0,0,fixture.metadata[1],1);
      verify(collector.active_generation()==2 && collector.commits==2 && collector.publishes==1,
             "idle COMMIT did not advance only program generation");
      $display("ABI2_IDLE_RECOMMIT generation=2 model_publishes=1 prior_matched=1");
    end
  endtask
  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    if(jobs!=2) `uvm_fatal("BUSY_CFG","busy test requires two jobs")
    super.run_phase(phase);
    verify(collector.commits==2 && collector.publishes==1 && scoreboard.matched==2,
           "post-recommit numerical job missing");
    $display("ABI2_UVM_RESULT suite=busyconfig checks=%0d observed=%0d pending=%0d",
      checks+csr_checker.checks,csr_checker.completed,collector.pending_count()+scoreboard.pending_count()+actual_collector.pending_count());
    phase.drop_objection(this);
  endtask
endclass
