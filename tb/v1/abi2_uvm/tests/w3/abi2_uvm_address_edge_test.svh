// Approved D05: exclusive end must be representable; the two exact endpoints
// remain rejected. Check neighboring legal limits in the reference separately.
class abi2_uvm_address_edge_test extends abi2_uvm_w3_test;
  `uvm_component_utils(abi2_uvm_address_edge_test)
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  virtual task before_start();
    int accepted_before,reads_before,writes_before;
    verify(!reference_model.tensor_addresses_legal(64'hfffffffffffff038,64'h2000),"D05 input endpoint accepted by reference");
    verify(reference_model.tensor_addresses_legal(64'hfffffffffffff030,64'h2000),"D05 valid input neighbor rejected");
    verify(!reference_model.tensor_addresses_legal(64'h1000,64'hfffffffffffffff0),"D05 output endpoint accepted by reference");
    verify(reference_model.tensor_addresses_legal(64'h1000,64'hffffffffffffffe8),"D05 valid output neighbor rejected");
    verify(!reference_model.tensor_addresses_legal(64'hfffffffffffffff8,64'h2000),"wrapping input accepted");
    verify(!reference_model.tensor_addresses_legal(64'h1000,64'hfffffffffffffff8),"wrapping output accepted");
    verify(!reference_model.tensor_addresses_legal(0,64'h2000),"zero input accepted");
    verify(!reference_model.tensor_addresses_legal(64'h1000,64'h2001),"unaligned output accepted");
    $display("ABI2_D05_REFERENCE endpoint_rejects=2 legal_neighbors=2 wrapping_rejects=2 zero_unaligned_rejects=2");
    accepted_before=collector.accepted;
    reads_before=memory_agent.monitor.r_count; writes_before=memory_agent.monitor.w_count;
    access(0,'h008,0,0,'h190,1);
    // Last input byte is ffff_ffff_ffff_ffff, no beat crosses the boundary.
    access(1,'h018,32'hfffff038); access(1,'h01c,32'hffffffff);
    access(1,'h004,1,2);
    access(0,'h008,0,0,'h190,1);
    `uvm_info("ADDRESS_EDGE","input=fffffffffffff038 bytes=4040 last=ffffffffffffffff START=SLVERR",UVM_LOW)
    access(1,'h018,32'h00001000); access(1,'h01c,32'h12345678);
    access(1,'h020,32'hfffffff0); access(1,'h024,32'hffffffff);
    access(1,'h004,1,2);
    access(0,'h008,0,0,'h190,1);
    `uvm_info("ADDRESS_EDGE","output=fffffffffffffff0 bytes=16 last=ffffffffffffffff START=SLVERR",UVM_LOW)
    access(1,'h020,32'h00002000); access(1,'h024,32'h23456789);
    verify(collector.accepted==accepted_before && memory_agent.monitor.r_count==reads_before &&
           memory_agent.monitor.w_count==writes_before && !memory_agent.monitor.read_pending &&
           !memory_agent.monitor.write_pending,"rejected edge START caused DMA/job");
    $display("ABI2_ADDRESS_EDGE_CHARACTERIZATION input_rejected=1 output_rejected=1 extra_dma=0");
    // Parent then runs the normal fully checked legal job without reset/reload.
  endtask
endclass
