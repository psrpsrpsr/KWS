class abi2_uvm_axil_driver extends uvm_driver #(abi2_uvm_axil_item);
  `uvm_component_utils(abi2_uvm_axil_driver)
  abi2_uvm_axil_cfg cfg;
  virtual abi2_uvm_axil_if vif;
  function new(string name, uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(abi2_uvm_axil_cfg)::get(this,"","cfg",cfg))
      `uvm_fatal("AXIL_CFG", "Missing driver cfg")
    if (cfg.vif == null) `uvm_fatal("AXIL_CFG", "Missing driver vif")
    vif = cfg.vif;
  endfunction
  function bit resetting(); return vif.rst_ni !== 1'b1 || vif.flush_i !== 1'b0; endfunction
  task idle_bus();
    vif.awvalid=0; vif.awaddr=0; vif.awprot=0;
    vif.wvalid=0; vif.wdata=0; vif.wstrb=0; vif.bready=0;
    vif.arvalid=0; vif.araddr=0; vif.arprot=0; vif.rready=0;
  endtask
  task delay_cycles(int unsigned count, abi2_uvm_axil_item op);
    repeat(count) begin
      @(negedge vif.clk_i);
      if (resetting()) begin op.aborted=1; return; end
    end
  endtask
  task send_aw(abi2_uvm_axil_item op);
    delay_cycles(op.aw_delay,op);
    @(negedge vif.clk_i);
    if (op.aborted || resetting()) begin op.aborted=1; return; end
    vif.awaddr=op.addr; vif.awprot=op.prot; vif.awvalid=1;
    forever begin
      @(posedge vif.clk_i);
      if (resetting()) begin op.aborted=1; break; end
      if (vif.awready === 1'b1) break;
    end
    @(negedge vif.clk_i); vif.awvalid=0;
  endtask
  task send_w(abi2_uvm_axil_item op);
    delay_cycles(op.w_delay,op);
    @(negedge vif.clk_i);
    if (op.aborted || resetting()) begin op.aborted=1; return; end
    vif.wdata=op.data; vif.wstrb=op.strb; vif.wvalid=1;
    forever begin
      @(posedge vif.clk_i);
      if (resetting()) begin op.aborted=1; break; end
      if (vif.wready === 1'b1) break;
    end
    @(negedge vif.clk_i); vif.wvalid=0;
  endtask
  task send_ar(abi2_uvm_axil_item op);
    delay_cycles(op.ar_delay,op);
    @(negedge vif.clk_i);
    if (op.aborted || resetting()) begin op.aborted=1; return; end
    vif.araddr=op.addr; vif.arprot=op.prot; vif.arvalid=1;
    forever begin
      @(posedge vif.clk_i);
      if (resetting()) begin op.aborted=1; break; end
      if (vif.arready === 1'b1) break;
    end
    @(negedge vif.clk_i); vif.arvalid=0;
  endtask
  task get_response(abi2_uvm_axil_item op);
    // Delay READY relative to first visible response, not request issue.
    forever begin
      @(posedge vif.clk_i);
      if (resetting()) begin op.aborted=1; return; end
      if (op.write ? (vif.bvalid === 1'b1) : (vif.rvalid === 1'b1)) break;
    end
    delay_cycles(op.response_delay,op);
    @(negedge vif.clk_i);
    if (op.aborted || resetting()) begin op.aborted=1; return; end
    if (op.write) vif.bready=1; else vif.rready=1;
    forever begin
      @(posedge vif.clk_i);
      if (resetting()) begin op.aborted=1; break; end
      if (op.write && vif.bvalid === 1'b1) begin op.rsp=vif.bresp; break; end
      if (!op.write && vif.rvalid === 1'b1) begin
        op.rsp=vif.rresp; op.data_read=vif.rdata; break;
      end
    end
    @(negedge vif.clk_i); vif.bready=0; vif.rready=0;
  endtask
  task run_phase(uvm_phase phase);
    abi2_uvm_axil_item op;
    idle_bus();
    forever begin
      seq_item_port.get_next_item(op);
      op.aborted=0; op.rsp='x; op.data_read='x;
      while (resetting()) @(negedge vif.clk_i);
      if (op.write) begin
        fork send_aw(op); send_w(op); join
      end else send_ar(op);
      if (!op.aborted) get_response(op);
      @(negedge vif.clk_i); idle_bus();
      seq_item_port.item_done();
    end
  endtask
endclass
