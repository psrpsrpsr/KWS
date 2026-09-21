// Explicit malformed-slave scenario. Generic legal memory UVC is unchanged.
// Wrong RID LAST is discarded; a separately released matching RID closes the burst.
class abi2_uvm_d10_fault_cfg extends uvm_object;
  `uvm_object_utils(abi2_uvm_d10_fault_cfg)
  longint unsigned target=64'h1234567800001000;
  bit release_wrong, release_late;
  function new(string name="d10_fault_cfg"); super.new(name); endfunction
endclass
class abi2_uvm_d10_fault_driver extends abi2_uvm_memory_driver;
  `uvm_component_utils(abi2_uvm_d10_fault_driver)
  abi2_uvm_d10_fault_cfg policy;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if(!uvm_config_db#(abi2_uvm_d10_fault_cfg)::get(this,"","fault_policy",policy))
      `uvm_fatal("FAULT_CFG","missing configured fault")
  endfunction
  task run_phase(uvm_phase phase);
    forever begin
      @(negedge vif.clk);
      if (vif.rst_n!==1'b1) begin
        state=IDLE; read_valid=0; delay_left=0;
        vif.arready<=0; vif.awready<=0; vif.rvalid<=0; vif.wready<=0; vif.bvalid<=0;
        vif.rid<=0; vif.rdata<=0; vif.rresp<=0; vif.rlast<=0; vif.bid<=0; vif.bresp<=0;
      end else begin
        vif.arready<=(state==IDLE); vif.awready<=(state==IDLE);
        vif.rid<=((address==policy.target && index==count)?1:0); vif.rresp<=((address==policy.target && index==0)?2:0); vif.bid<=0; vif.bresp<=0;
        if (state==READ_DATA && !read_valid && delay_left==0 && !(address==policy.target && ((index==count && !policy.release_wrong) || (index==count+1 && !policy.release_late)))) begin
          held_read=cfg.mem.read_beat(address+index*8); read_valid=1;
        end
        vif.rvalid<=(state==READ_DATA && read_valid);
        vif.rdata<=held_read; vif.rlast<=(state==READ_DATA && ((address==policy.target)?index>=count:index==count-1));
        vif.wready<=(state==WRITE_DATA && delay_left==0);
        vif.bvalid<=(state==WRITE_RESP && delay_left==0);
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
            if (index==((address==policy.target)?count+1:count-1)) state=IDLE;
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
class abi2_uvm_d10_fault_monitor extends abi2_uvm_memory_monitor;
  `uvm_component_utils(abi2_uvm_d10_fault_monitor)
  abi2_uvm_d10_fault_cfg policy;
  int missing_count,late_count,resp_count,wrong_count;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if(!uvm_config_db#(abi2_uvm_d10_fault_cfg)::get(this,"","fault_policy",policy))
      `uvm_fatal("FAULT_CFG","missing configured fault")
  endfunction
  task run_phase(uvm_phase phase);
    abi2_uvm_axi_observation obs;
    forever begin
      @(vif.mon_cb); cycle++;
      if (vif.mon_cb.rst_n!==1'b1) begin
        if (!in_reset) begin
          if (read_pending) cancelled_reads++;
          if (write_pending) cancelled_writes++;
          epoch++; reset_count++; obs=item(ABI2_MEM_RESET); observed_ap.write(obs);
        end
        read_pending=0; write_pending=0; in_reset=1;
        foreach (was_stalled[i]) was_stalled[i]=0;
      end else begin
        in_reset=0;
        stable(0,vif.mon_cb.arvalid,vif.mon_cb.arready,{vif.mon_cb.arid,vif.mon_cb.araddr,
          vif.mon_cb.arlen,vif.mon_cb.arsize,vif.mon_cb.arburst,vif.mon_cb.arlock,
          vif.mon_cb.arcache,vif.mon_cb.arprot,vif.mon_cb.arqos});
        stable(1,vif.mon_cb.rvalid,vif.mon_cb.rready,{vif.mon_cb.rid,vif.mon_cb.rdata,
          vif.mon_cb.rresp,vif.mon_cb.rlast});
        stable(2,vif.mon_cb.awvalid,vif.mon_cb.awready,{vif.mon_cb.awid,vif.mon_cb.awaddr,
          vif.mon_cb.awlen,vif.mon_cb.awsize,vif.mon_cb.awburst,vif.mon_cb.awlock,
          vif.mon_cb.awcache,vif.mon_cb.awprot,vif.mon_cb.awqos});
        stable(3,vif.mon_cb.wvalid,vif.mon_cb.wready,{vif.mon_cb.wdata,vif.mon_cb.wstrb,vif.mon_cb.wlast});
        stable(4,vif.mon_cb.bvalid,vif.mon_cb.bready,{vif.mon_cb.bid,vif.mon_cb.bresp});
        // VALID already promises an owned, known response even when READY is
        // low. Checking only handshakes would miss a spurious response held
        // under backpressure and then erased by reset.
        if (vif.mon_cb.rvalid) begin
          verify(read_pending,"R without accepted AR");
          verify(!$isunknown({vif.mon_cb.rid,vif.mon_cb.rdata,vif.mon_cb.rresp,vif.mon_cb.rlast}),"Unknown R payload");
          verify(vif.mon_cb.rid===((read_address==policy.target && read_index==read_beats)?1:0) && vif.mon_cb.rresp===((read_address==policy.target && read_index==0)?2:0),"Unexpected RID/RRESP (legal W1 policy)");
          verify(vif.mon_cb.rlast===((read_address==policy.target)?read_index>=read_beats:read_index==read_beats-1),"RLAST outside exact configured missing/late policy");
          verify(read_index<read_beats || (read_address==policy.target && read_index<=read_beats+1),"extra read beat outside late recovery");
        end
        if (vif.mon_cb.bvalid) begin
          verify(write_pending && write_index==write_beats,"B before complete accepted write burst");
          verify(vif.mon_cb.bid===0 && vif.mon_cb.bresp===0,"Unexpected BID/BRESP");
        end
        if (vif.mon_cb.rvalid && vif.mon_cb.rready) begin
          if(read_address==policy.target && read_index==0 && vif.mon_cb.rresp===2) resp_count++;
          if(read_address==policy.target && read_index==read_beats-1) missing_count++;
          if(read_address==policy.target && read_index==read_beats) wrong_count++;
          if(read_address==policy.target && read_index==read_beats+1) late_count++;
          obs=item(ABI2_MEM_R); obs.id=vif.mon_cb.rid; obs.addr=read_address+read_index*8;
          obs.beat=read_index; obs.data=vif.mon_cb.rdata; obs.last=vif.mon_cb.rlast;
          obs.resp=vif.mon_cb.rresp; observed_ap.write(obs); r_count++; read_index++;
          if (vif.mon_cb.rlast && vif.mon_cb.rid===0) read_pending=0;
        end
        if (vif.mon_cb.bvalid && vif.mon_cb.bready) begin
          obs=item(ABI2_MEM_B); obs.id=vif.mon_cb.bid; obs.resp=vif.mon_cb.bresp;
          observed_ap.write(obs); b_count++; write_pending=0;
        end
        if (vif.mon_cb.arvalid && vif.mon_cb.arready) begin
          verify(!read_pending && !write_pending,"AR violates one-outstanding policy");
          obs=item(ABI2_MEM_AR); obs.id=vif.mon_cb.arid; obs.addr=vif.mon_cb.araddr;
          obs.len=vif.mon_cb.arlen; obs.size=vif.mon_cb.arsize; obs.burst=vif.mon_cb.arburst;
          obs.lock=vif.mon_cb.arlock; obs.cache=vif.mon_cb.arcache; obs.prot=vif.mon_cb.arprot; obs.qos=vif.mon_cb.arqos;
          address_check(obs); observed_ap.write(obs); ar_count++;
          read_pending=1; read_address=obs.addr; read_beats=int'(obs.len)+1; read_index=0;
        end
        if (vif.mon_cb.awvalid && vif.mon_cb.awready) begin
          verify(!read_pending && !write_pending,"AW violates one-outstanding policy");
          obs=item(ABI2_MEM_AW); obs.id=vif.mon_cb.awid; obs.addr=vif.mon_cb.awaddr;
          obs.len=vif.mon_cb.awlen; obs.size=vif.mon_cb.awsize; obs.burst=vif.mon_cb.awburst;
          obs.lock=vif.mon_cb.awlock; obs.cache=vif.mon_cb.awcache; obs.prot=vif.mon_cb.awprot; obs.qos=vif.mon_cb.awqos;
          address_check(obs); observed_ap.write(obs); aw_count++;
          write_pending=1; write_address=obs.addr; write_beats=int'(obs.len)+1; write_index=0;
        end
        if (vif.mon_cb.wvalid && vif.mon_cb.wready) begin
          verify(write_pending && write_index<write_beats,"W without outstanding AW / extra beat");
          verify(!$isunknown({vif.mon_cb.wdata,vif.mon_cb.wstrb,vif.mon_cb.wlast}),"Unknown W payload");
          verify(vif.mon_cb.wlast===(write_index==write_beats-1),"WLAST inconsistent with AWLEN");
          obs=item(ABI2_MEM_W); obs.addr=write_address+write_index*8; obs.beat=write_index;
          obs.data=vif.mon_cb.wdata; obs.strb=vif.mon_cb.wstrb; obs.last=vif.mon_cb.wlast;
          observed_ap.write(obs); w_count++; write_index++;
        end
      end
    end
  endtask
endclass
