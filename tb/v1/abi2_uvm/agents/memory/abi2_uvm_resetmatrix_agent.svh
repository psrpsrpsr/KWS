// Scenario-owned legal slave backpressure; default memory UVC is unchanged.
class abi2_uvm_resetmatrix_cfg extends uvm_object;
  `uvm_object_utils(abi2_uvm_resetmatrix_cfg)
  bit hold_ar,hold_aw,hold_w,hold_b;
  function new(string name="write_abort_cfg"); super.new(name); endfunction
endclass
class abi2_uvm_resetmatrix_driver extends abi2_uvm_memory_driver;
  `uvm_component_utils(abi2_uvm_resetmatrix_driver)
  abi2_uvm_resetmatrix_cfg policy;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if(!uvm_config_db#(abi2_uvm_resetmatrix_cfg)::get(this,"","write_policy",policy))
      `uvm_fatal("WRITE_CFG","missing scenario policy")
  endfunction
  task run_phase(uvm_phase phase);
    forever begin
      @(negedge vif.clk);
      if (vif.rst_n!==1'b1) begin
        state=IDLE; read_valid=0; delay_left=0;
        vif.arready<=0; vif.awready<=0; vif.rvalid<=0; vif.wready<=0; vif.bvalid<=0;
        vif.rid<=0; vif.rdata<=0; vif.rresp<=0; vif.rlast<=0; vif.bid<=0; vif.bresp<=0;
      end else begin
        vif.arready<=(state==IDLE && !policy.hold_ar); vif.awready<=(state==IDLE && !policy.hold_aw);
        vif.rid<=0; vif.rresp<=0; vif.bid<=0; vif.bresp<=0;
        if (state==READ_DATA && !read_valid && delay_left==0) begin
          held_read=cfg.mem.read_beat(address+index*8); read_valid=1;
        end
        vif.rvalid<=(state==READ_DATA && read_valid);
        vif.rdata<=held_read; vif.rlast<=(state==READ_DATA && index==count-1);
        vif.wready<=(state==WRITE_DATA && delay_left==0 && !policy.hold_w);
        vif.bvalid<=(state==WRITE_RESP && delay_left==0 && !policy.hold_b);
      end
      @(vif.mon_cb);
      if (vif.mon_cb.rst_n!==1'b1) begin
        state=IDLE; read_valid=0; delay_left=0;
      end else begin
        if (delay_left!=0) delay_left--;
        case (state)
          IDLE: begin
            if (vif.mon_cb.arvalid && vif.mon_cb.arready &&
                vif.mon_cb.awvalid && vif.mon_cb.awready)
              `uvm_fatal("MEM_OUTSTANDING","Profile permits one outstanding transaction")
            if (vif.mon_cb.arvalid && vif.mon_cb.arready) begin
              address=vif.mon_cb.araddr; count=int'(vif.mon_cb.arlen)+1;
              index=0; delay_left=cfg.read_gap_cycles; read_valid=0; state=READ_DATA;
            end else if (vif.mon_cb.awvalid && vif.mon_cb.awready) begin
              address=vif.mon_cb.awaddr; count=int'(vif.mon_cb.awlen)+1;
              index=0; delay_left=cfg.write_gap_cycles; state=WRITE_DATA;
            end
          end
          READ_DATA: if (vif.mon_cb.rvalid && vif.mon_cb.rready) begin
            read_valid=0;
            if (index==count-1) state=IDLE;
            else begin index++; delay_left=cfg.read_gap_cycles; end
          end
          WRITE_DATA: if (vif.mon_cb.wvalid && vif.mon_cb.wready) begin
            if (!cfg.mem.write_beat(address+index*8,vif.mon_cb.wdata,vif.mon_cb.wstrb))
              `uvm_fatal("MEM_WRITE","Live slave memory rejected write")
            if (index==count-1) begin state=WRITE_RESP; delay_left=cfg.b_delay_cycles; end
            else begin index++; delay_left=cfg.write_gap_cycles; end
          end
          WRITE_RESP: if (vif.mon_cb.bvalid && vif.mon_cb.bready) state=IDLE;
        endcase
      end
    end
  endtask
endclass
