// Synthetic collector/checker test only; no production DUT.
class abi2_uvm_d08_selftest extends uvm_test;
  `uvm_component_utils(abi2_uvm_d08_selftest)
  abi2_uvm_d08_shadow shadows[4];
  abi2_uvm_d08_csr checkers[4];
  int checks,events;
  string variant;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void verify(bit ok,string message); checks++; if(!ok) `uvm_error("D08_SELFTEST",message) endfunction
  function void build_phase(uvm_phase phase);
    int rc;
    super.build_phase(phase); rc=$value$plusargs("ACTUAL_VARIANT=%s",variant);
    for(int i=0;i<4;i++) begin
      shadows[i]=abi2_uvm_d08_shadow::type_id::create($sformatf("shadow%0d",i),this);
      checkers[i]=abi2_uvm_d08_csr::type_id::create($sformatf("checker%0d",i),this);
    end
  endfunction
  task run_phase(uvm_phase phase);
    abi2_uvm_axil_observation o;
    int count;
    phase.raise_objection(this);
    for(int i=0;i<4;i++) begin
      o=abi2_uvm_axil_observation::type_id::create("event");
      o.write=1; o.strb=15; o.epoch=1; o.uid=1; o.rsp=0;
      shadows[i].reset_state(1);
      o.addr='h800; o.data=2; shadows[i].apply_write(o);
      o.addr='h704; o.data=69; shadows[i].apply_write(o);
      o.addr='h700; o.data=2; shadows[i].apply_write(o);
      o.addr='h704; o.data=69; shadows[i].apply_write(o);
      o.addr=(i==3)?'h808:'h700; o.data=(i==3)?32'h1234:2;
      shadows[i].target=(variant=="wrong_target" && i==1)?'h704:o.addr;
      shadows[i].armed=1; shadows[i].effect_expected=(i!=0);
      checkers[i].armed=1; checkers[i].add_intent(1,o.addr,o.data,15,0,0,0);
      o.event_kind=AXIL_REQUEST; shadows[i].write(o); checkers[i].recovery_imp.write(o); events++;
      if(i==2) begin
        o.event_kind=AXIL_RESPONSE_VISIBLE; shadows[i].write(o); checkers[i].recovery_imp.write(o); events++;
      end
      o.event_kind=AXIL_RESET; o.epoch=2;
      checkers[i].recovery_imp.write(o); shadows[i].reconcile(2); events++;
      verify(shadows[i].active_generation()==((i==1 || i==2)?2:1),"generation/repeated COMMIT");
      verify(shadows[i].model_is_valid()==(i!=3),"metadata invalidation persistence");
      verify(shadows[i].pending_count()==0 && shadows[i].cancelled_requests==1 && shadows[i].flushes==1,"shadow cancellation accounting");
      verify(checkers[i].cancelled==1 && checkers[i].cancelled_visible==(i==2) &&
             checkers[i].pending==null && checkers[i].intent_q.size()==0,"intent cancellation accounting");
      verify(shadows[i].reg_value('h704)==((i==1 || i==2)?0:69),"staging retention/clear");
    end
    count=checks;
    for(int i=0;i<4;i++) count+=shadows[i].checks+checkers[i].checks;
    $display("ABI2_D08_SELFTEST cases=4 cancelled=4 duplicate_commit=0");
    $display("ABI2_UVM_RESULT suite=d08self checks=%0d observed=%0d pending=0",count,events);
    phase.drop_objection(this);
  endtask
endclass
