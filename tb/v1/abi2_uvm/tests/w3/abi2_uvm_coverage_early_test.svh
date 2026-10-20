// First-beat early RLAST has different burst accounting from the existing
// middle-beat matrix. Reuse its independent fault and numerical checkers.
class abi2_uvm_coverage_early_test extends abi2_uvm_lastmatrix_test;
  `uvm_component_utils(abi2_uvm_coverage_early_test)
  function new(string name,uvm_component parent);super.new(name,parent);endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if(!early || burst_index!=0) `uvm_fatal("EARLY_CFG","requires first burst early RLAST")
    fault.early_beat=0;limit_beats=1;first_beats=1;
    lifecycle.limit_beats=1;
  endfunction
endclass
