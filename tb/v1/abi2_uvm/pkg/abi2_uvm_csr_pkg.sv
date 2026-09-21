`timescale 1ns/1ps
package abi2_uvm_csr_pkg;
  import uvm_pkg::*;
  import abi2_uvm_axil_pkg::*;
  `include "uvm_macros.svh"

  // Immutable test intent, not an accepted architectural job or a component.
  class abi2_uvm_csr_expectation extends uvm_object;
    `uvm_object_utils(abi2_uvm_csr_expectation)
    bit write_access;
    logic [11:0] addr;
    logic [31:0] data;
    logic [3:0] strb;
    logic [1:0] response;
    logic [31:0] read_data;
    bit compare_read;
    function new(string name="abi2_uvm_csr_expectation"); super.new(name); endfunction
  endclass

  // Checker consumes passive monitor events, never driver-returned responses.
  // This control-plane checker is not the future full-job numerical reference.
  class abi2_uvm_csr_scoreboard extends uvm_scoreboard;
    `uvm_component_utils(abi2_uvm_csr_scoreboard)
    uvm_analysis_imp#(abi2_uvm_axil_observation, abi2_uvm_csr_scoreboard) observed_imp;
    abi2_uvm_csr_expectation intent_q[$];
    abi2_uvm_csr_expectation pending;
    longint unsigned pending_uid;
    int unsigned pending_epoch;
    bit visible;
    int unsigned checks, submitted, requests, responses, completed;
    int unsigned aw_first, w_first, same_cycle, write_stalls, read_stalls;
    int unsigned high_addresses, rejected, zero_strobes, sparse_strobes;

    function new(string name, uvm_component parent);
      super.new(name,parent);
      observed_imp=new("observed_imp",this);
    endfunction

    function void verify(logic condition, string id, string message);
      checks++;
      if (condition !== 1'b1) `uvm_error(id,message)
    endfunction

    function void add_intent(bit wr, logic [11:0] addr, logic [31:0] data,
                             logic [3:0] strb, logic [1:0] rsp,
                             logic [31:0] rdata, bit compare_read);
      abi2_uvm_csr_expectation intent;
      intent=abi2_uvm_csr_expectation::type_id::create("intent");
      intent.write_access=wr; intent.addr=addr; intent.data=data;
      intent.strb=strb; intent.response=rsp; intent.read_data=rdata;
      intent.compare_read=compare_read;
      intent_q.push_back(intent);
      submitted++;
    endfunction

    function void write(abi2_uvm_axil_observation item);
      case(item.event_kind)
        AXIL_RESET: begin
          verify(pending==null && intent_q.size()==0,"CHK-CSR-ORDER",
                 "unexpected reset cancelled a control-plane expectation");
        end
        AXIL_REQUEST: begin
          verify(pending==null && intent_q.size()>0,"CHK-CSR-INTENT",
                 "duplicate/unexpected observed request");
          if (pending!=null || intent_q.size()==0) return;
          pending=intent_q.pop_front();
          pending_uid=item.uid; pending_epoch=item.epoch; visible=0;
          requests++;
          verify(item.write===pending.write_access && item.addr===pending.addr,
                 "CHK-CSR-INTENT","observed direction/address differs from intent");
          if (item.write) begin
            verify(item.data===pending.data && item.strb===pending.strb,
                   "CHK-CSR-INTENT","observed write payload differs from intent");
            if (item.aw_cycle<item.w_cycle) aw_first++;
            else if (item.aw_cycle>item.w_cycle) w_first++;
            else same_cycle++;
            if (item.strb==0) zero_strobes++;
            else if (item.strb!=4'hf) sparse_strobes++;
          end
          if (item.addr>=12'h100) high_addresses++;
        end
        AXIL_RESPONSE_VISIBLE, AXIL_RESPONSE_HANDSHAKE: begin
          verify(pending!=null,"CHK-CSR-ORDER","response has no owned request");
          if(pending==null) return;
          verify(item.uid==pending_uid && item.epoch==pending_epoch,
                 "CHK-CSR-ORDER","response matched the wrong transaction/epoch");
          verify(item.rsp===pending.response,"CHK-CSR-RESPONSE",
                 $sformatf("addr=%03h rsp=%02b expected=%02b",pending.addr,item.rsp,pending.response));
          if(!pending.write_access && pending.compare_read)
            verify(item.data_read===pending.read_data,"CHK-CSR-RESPONSE",
                   $sformatf("addr=%03h data=%08h expected=%08h",pending.addr,item.data_read,pending.read_data));
          if(item.event_kind==AXIL_RESPONSE_VISIBLE) begin
            verify(!visible,"CHK-CSR-ORDER","duplicate first-visible response");
            visible=1; responses++;
            if(item.rsp==2'b10) rejected++;
          end else begin
            verify(visible,"CHK-CSR-ORDER","response handshake missing visible event");
            if(item.handshake_cycle>item.visible_cycle) begin
              if(item.write) write_stalls++; else read_stalls++;
            end
            completed++;
            pending=null;
            visible=0;
          end
        end
        default: `uvm_error("CHK-CSR-ORDER","unknown observation event")
      endcase
    endfunction

    function void finish_checks();
      verify(submitted==36 && submitted==requests && requests==responses && responses==completed,
             "CHK-CSR-NONEMPTY","exact request/response conservation failed");
      verify(pending==null && intent_q.size()==0,"CHK-CSR-NONEMPTY","pending expectations remain");
      verify(aw_first>0 && w_first>0 && same_cycle>0,"CHK-CSR-COVER","AW/W order bins incomplete");
      verify(write_stalls>0 && read_stalls>0,"CHK-CSR-COVER","B/R stall bins incomplete");
      verify(high_addresses>0 && rejected>0 && zero_strobes>0 && sparse_strobes>0,
             "CHK-CSR-COVER","access policy coverage bins incomplete");
      `uvm_info("ABI2_CSR_COUNTS",$sformatf("submitted=%0d requests=%0d visible=%0d completed=%0d aw_first=%0d w_first=%0d same=%0d b_stall=%0d r_stall=%0d high=%0d rejected=%0d zero=%0d sparse=%0d",
        submitted,requests,responses,completed,aw_first,w_first,same_cycle,write_stalls,read_stalls,
        high_addresses,rejected,zero_strobes,sparse_strobes),UVM_LOW)
    endfunction
  endclass

  class abi2_uvm_csr_test extends uvm_test;
    `uvm_component_utils(abi2_uvm_csr_test)
    abi2_uvm_axil_agent agent;
    abi2_uvm_csr_scoreboard scoreboard;
    abi2_uvm_axil_cfg cfg;
    virtual abi2_uvm_status_if status_vif;
    function new(string name, uvm_component parent); super.new(name,parent); endfunction
    function void build_phase(uvm_phase phase);
      super.build_phase(phase);
      cfg=abi2_uvm_axil_cfg::type_id::create("cfg");
      if(!uvm_config_db#(virtual abi2_uvm_axil_if)::get(this,"","axil_vif",cfg.vif))
        `uvm_fatal("CSR_CONFIG","missing AXI-Lite virtual interface")
      if(!uvm_config_db#(virtual abi2_uvm_status_if)::get(this,"","status_vif",status_vif))
        `uvm_fatal("CSR_CONFIG","missing public status interface")
      cfg.is_active=UVM_ACTIVE;
      uvm_config_db#(abi2_uvm_axil_cfg)::set(this,"agent","cfg",cfg);
      agent=abi2_uvm_axil_agent::type_id::create("agent",this);
      scoreboard=abi2_uvm_csr_scoreboard::type_id::create("scoreboard",this);
    endfunction
    function void connect_phase(uvm_phase phase);
      super.connect_phase(phase);
      agent.mon.observed_ap.connect(scoreboard.observed_imp);
    endfunction

    task access(bit wr, logic [11:0] addr, logic [31:0] data=0,
                logic [3:0] strb=4'hf, logic [1:0] rsp=0,
                logic [31:0] rdata=0, bit compare_read=0,
                int aw_delay=0, int w_delay=0, int response_delay=0);
      abi2_uvm_axil_single_seq seq;
      seq=abi2_uvm_axil_single_seq::type_id::create("access_seq");
      seq.op=abi2_uvm_axil_item::type_id::create("op");
      seq.op.write=wr; seq.op.addr=addr; seq.op.data=data; seq.op.strb=strb;
      seq.op.prot=0; seq.op.aw_delay=aw_delay; seq.op.w_delay=w_delay;
      seq.op.ar_delay=0; seq.op.response_delay=response_delay;
      scoreboard.add_intent(wr,addr,data,strb,rsp,rdata,compare_read);
      seq.start(agent.seqr);
    endtask

    task run_phase(uvm_phase phase);
      phase.raise_objection(this);
      wait(cfg.vif.rst_ni===1'b1);
      repeat(3) @(negedge cfg.vif.clk_i);
      scoreboard.verify(status_vif.busy===0 && status_vif.irq===0 && status_vif.phase===0,
                        "CHK-CSR-IDLE","DUT not idle after reset");
      access(0,12'h000,0,15,0,32'h02000000,1,0,0,6);
      access(0,12'h008,0,15,0,0,1);
      access(1,12'h018,32'h11223344,15,0,0,0,0,4,7);
      access(0,12'h018,0,15,0,32'h11223344,1,0,0,5);
      access(1,12'h018,32'haabbccdd,5,0,0,0,4,0,3);
      access(0,12'h018,0,15,0,32'h11bb33dd,1);
      access(1,12'h018,32'hffffffff,0);
      access(0,12'h018,0,15,0,32'h11bb33dd,1);
      access(1,12'h01c,32'h12345678);
      access(0,12'h01c,0,15,0,32'h12345678,1);
      access(1,12'h020,32'h00002000);
      access(1,12'h024,32'habcd0000);
      access(0,12'h024,0,15,0,32'habcd0000,1);
      access(1,12'h028,32'h00005678);
      access(0,12'h028,0,15,0,32'h00005678,1);

      // Exercise the three 12-bit regions with architecturally defined access.
      access(1,12'h700,1,1);
      access(1,12'h100,32'h01020304);
      access(0,12'h100,0,15,0,32'h01020304,1);
      access(1,12'h708,32'h76543210);
      access(0,12'h708,0,15,0,32'h76543210,1);
      access(1,12'h808,32'h89abcdef);
      access(0,12'h808,0,15,0,32'h89abcdef,1);
      access(0,12'h800,0,15,0,0,1);

      access(0,12'h001,0,15,2);
      access(0,12'h078,0,15,2);
      access(0,12'h02c,0,15,2); // deliberately unmapped DUT watchdog
      access(0,12'h030,0,15,2); // deliberately unmapped drain limit
      access(1,12'h000,32'hffffffff,15,2,0,0,0,3,4);
      access(0,12'h000,0,15,0,32'h02000000,1);
      access(1,12'h010,2,1,2);
      access(1,12'h064,4,1,2);
      access(0,12'h010,0,15,0,0,1);
      access(0,12'h064,0,15,0,0,1);

      // Only unconfigured START is covered here, not busy or configured-address
      // rejection. Those need the later actual model/program loading sequence.
      access(1,12'h004,1,1,2,0,0,5,0,8);
      access(0,12'h008,0,15,0,0,1);
      access(0,12'h014,0,15,0,0,1);
      repeat(8) @(negedge cfg.vif.clk_i);
      scoreboard.verify(status_vif.active_cycles>0 && status_vif.payload_valid_cycles==0 &&
                        status_vif.compute_valid_cycles==0,"CHK-CSR-NODMA",
                        "rejected START generated DMA or compute traffic");
      scoreboard.verify(status_vif.busy===0 && status_vif.irq===0,
                        "CHK-CSR-IDLE","rejected START changed busy/IRQ");
      scoreboard.finish_checks();
      scoreboard.verify(agent.mon.pending_count()==0,"CHK-CSR-NONEMPTY","monitor still owns a request");
      $display("ABI2_UVM_RESULT suite=csr checks=%0d observed=%0d pending=%0d",
               scoreboard.checks,scoreboard.completed,agent.mon.pending_count());
      phase.drop_objection(this);
    endtask
  endclass
endpackage
