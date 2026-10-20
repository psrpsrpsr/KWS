// Three observed AW/W orderings for each CSR access category, then full inference.
class abi2_uvm_coverage_csr_test extends abi2_uvm_w3_test;
  `uvm_component_utils(abi2_uvm_coverage_csr_test)
  function new(string name,uvm_component parent);super.new(name,parent);endfunction
  task ordered_access(logic [11:0] address,logic [31:0] data,logic [3:0] strb,
                      logic [1:0] response,int order);
    abi2_uvm_axil_single_seq seq;
    seq=abi2_uvm_axil_single_seq::type_id::create("coverage_csr_access");
    seq.op=abi2_uvm_axil_item::type_id::create("coverage_csr_item");
    seq.op.write=1;seq.op.addr=address;seq.op.data=data;seq.op.strb=strb;
    seq.op.aw_delay=(order==1)?4:0;seq.op.w_delay=(order==0)?4:0;
    csr_checker.add_intent(1,address,data,strb,response,0,0);
    seq.start(axil_agent.seqr);
    verify(!seq.op.aborted && seq.op.rsp===response,"coverage CSR access response");
  endtask
  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    wait(axil_cfg.vif.rst_ni===1);repeat(3) @(negedge axil_cfg.vif.clk_i);
    for(int order=0;order<3;order++) begin
      ordered_access('h028,'hbee0,15,0,order);
      ordered_access('h000,0,15,2,order);
      ordered_access('h078,0,15,2,order);
      ordered_access('h019,0,15,2,order);
      ordered_access('h028,'hdead,0,0,order);
      ordered_access('h028,'hbee0,3,0,order);
      ordered_access('h100,0,15,0,order);
      ordered_access('h808,fixture.metadata[0],15,0,order);
    end
    access(0,'h028,0,0,'hbee0,1);
    access(0,'h000,0,0,'h02000000,1);
    access(0,'h078,0,2);access(0,'h019,0,2);
    access(1,'h004,1,2); // START before a published model/program.
    // Metadata writes invalidate publication even when the value is unchanged.
    // Perform the access matrix before the ordinary authenticated full reload.
    super.run_phase(phase);
    phase.drop_objection(this);
  endtask
endclass
