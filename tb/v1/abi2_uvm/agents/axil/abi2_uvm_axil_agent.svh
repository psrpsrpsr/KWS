class abi2_uvm_axil_agent extends uvm_agent;
  `uvm_component_utils(abi2_uvm_axil_agent)
  abi2_uvm_axil_cfg cfg;
  abi2_uvm_axil_sequencer seqr;
  abi2_uvm_axil_driver drv;
  abi2_uvm_axil_monitor mon;
  function new(string name, uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(abi2_uvm_axil_cfg)::get(this,"","cfg",cfg))
      `uvm_fatal("AXIL_CFG", "Missing agent cfg")
    if (cfg.vif==null) `uvm_fatal("AXIL_CFG", "Missing agent vif")
    uvm_config_db#(abi2_uvm_axil_cfg)::set(this,"*","cfg",cfg);
    is_active=cfg.is_active;
    mon=abi2_uvm_axil_monitor::type_id::create("mon",this);
    if (is_active==UVM_ACTIVE) begin
      seqr=abi2_uvm_axil_sequencer::type_id::create("seqr",this);
      drv=abi2_uvm_axil_driver::type_id::create("drv",this);
    end
  endfunction
  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    if (is_active==UVM_ACTIVE) drv.seq_item_port.connect(seqr.seq_item_export);
  endfunction
endclass
