// Sequence object, not a component. Intent is independently checked through
// the passive AXI-Lite monitor. Driver responses only provide fail-fast control.
class abi2_uvm_w3_control_seq extends uvm_sequence#(abi2_uvm_axil_item);
  `uvm_object_utils(abi2_uvm_w3_control_seq)
  abi2_uvm_csr_scoreboard intent_checker;
  abi2_uvm_sample0_fixture fixture;
  bit load_all;
  bit wr;
  logic [11:0] address;
  logic [31:0] data,expected_read;
  logic [1:0] expected_rsp;
  bit compare_read;
  int response_delay;
  function new(string name="w3_control_seq"); super.new(name); endfunction
  task access(bit write_access,logic [11:0] addr,logic [31:0] value=0,
              logic [1:0] rsp=0,logic [31:0] read_value=0,bit compare=0,int delay_ready=0);
    abi2_uvm_axil_item op;
    op=abi2_uvm_axil_item::type_id::create("op");
    op.write=write_access; op.addr=addr; op.data=value; op.strb=15; op.prot=0;
    op.response_delay=delay_ready;
    intent_checker.add_intent(write_access,addr,value,15,rsp,read_value,compare);
    start_item(op); finish_item(op);
    if(op.aborted || op.rsp!==rsp)
      `uvm_fatal("W3_ACCESS",$sformatf("unexpected response addr=%03h data=%08h rsp=%b expected=%b",addr,value,op.rsp,rsp))
  endtask
  function logic [31:0] word_value(abi2_uvm_shadow_bytes source_bytes,int offset);
    logic [31:0] value;
    for(int i=0;i<4;i++) value[i*8+:8]=source_bytes.get(offset+i);
    return value;
  endfunction
  task body();
    if(intent_checker==null) `uvm_fatal("W3_CFG","missing independent intent checker")
    if(!load_all) begin access(wr,address,data,expected_rsp,expected_read,compare_read,response_delay); return; end
    if(fixture==null) `uvm_fatal("W3_CFG","missing authenticated load fixture")
    access(1,'h800,1); access(1,'h700,1); access(1,'h828,15);
    for(int loc=0;loc<2048;loc++) begin
      access(1,'h820,loc); access(1,'h824,word_value(fixture.weights,loc*4)); access(1,'h82c,1);
    end
    for(int loc=0;loc<2048;loc++) begin
      access(1,'h830,loc);
      for(int w=0;w<4;w++) access(1,'h834+w*4,word_value(fixture.parameters,loc*16+w*4));
      access(1,'h844,1);
    end
    for(int i=0;i<3072;i++) begin
      access(1,'h848,i); access(1,'h84c,fixture.lut.get(i)); access(1,'h850,1);
    end
    // The actual CSR requires a published compatible model BEFORE program COMMIT.
    access(1,'h808,fixture.metadata[0]); access(1,'h80c,2);
    access(1,'h810,1700); access(1,'h814,3072); access(1,'h800,2);
    for(int i=0;i<276;i++) access(1,'h100+i*4,word_value(fixture.descriptors,i*4));
    access(1,'h704,69); access(1,'h708,fixture.metadata[1]);
    access(1,'h70c,fixture.metadata[0]); access(1,'h710,2); access(1,'h700,2);
    access(0,'h718,0,0,1,1); access(0,'h71c,0,0,fixture.metadata[1],1);
    `uvm_info("W3_LOAD","real portal loading and COMMIT complete",UVM_LOW)
  endtask
endclass
