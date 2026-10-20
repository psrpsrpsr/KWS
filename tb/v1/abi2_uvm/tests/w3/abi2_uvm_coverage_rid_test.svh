// Explicit malformed-slave scenario. Generic legal memory UVC is unchanged.
// Exactly the configured R beat has foreign RID=1; matching ID closes the burst.
class abi2_uvm_coverage_rid_cfg extends uvm_object;
  `uvm_object_utils(abi2_uvm_coverage_rid_cfg)
  longint unsigned target=64'h1234567800001000;
  int target_beat;
  logic [1:0] response=0;
  bit release_late; // test releases matching drain only after checking the reported fault
  function new(string name="readmatrix_cfg"); super.new(name); endfunction
endclass
class abi2_uvm_coverage_rid_driver extends abi2_uvm_memory_driver;
  `uvm_component_utils(abi2_uvm_coverage_rid_driver)
  abi2_uvm_coverage_rid_cfg policy;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if(!uvm_config_db#(abi2_uvm_coverage_rid_cfg)::get(this,"","fault_policy",policy))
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
        vif.rid<=((address==policy.target && index==policy.target_beat)?1:0); vif.rresp<=0; vif.bid<=0; vif.bresp<=0;
        if (state==READ_DATA && !read_valid && delay_left==0 &&
            !(address==policy.target && index>policy.target_beat && !policy.release_late)) begin
          held_read=cfg.mem.read_beat(address+index*8); read_valid=1;
        end
        vif.rvalid<=(state==READ_DATA && read_valid);
        vif.rdata<=held_read; vif.rlast<=(state==READ_DATA && (index==count-1));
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
            if (index==(count-1)) state=IDLE;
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
class abi2_uvm_coverage_rid_monitor extends abi2_uvm_memory_monitor;
  `uvm_component_utils(abi2_uvm_coverage_rid_monitor)
  abi2_uvm_coverage_rid_cfg policy;
  int missing_count,late_count;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if(!uvm_config_db#(abi2_uvm_coverage_rid_cfg)::get(this,"","fault_policy",policy))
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
          verify(vif.mon_cb.rid===((read_address==policy.target && read_index==policy.target_beat)?1:0) && vif.mon_cb.rresp===0,"Unexpected RID/RRESP (legal W1 policy)");
          verify(vif.mon_cb.rlast===(read_index==read_beats-1),"RLAST outside exact configured missing/late policy");
          verify(read_index<read_beats,"extra read beat outside late recovery");
        end
        if (vif.mon_cb.bvalid) begin
          verify(write_pending && write_index==write_beats,"B before complete accepted write burst");
          verify(vif.mon_cb.bid===0 && vif.mon_cb.bresp===0,"Unexpected BID/BRESP");
        end
        if (vif.mon_cb.rvalid && vif.mon_cb.rready) begin
          if(read_address==policy.target && read_index==policy.target_beat && vif.mon_cb.rid===1) missing_count++;
          if(read_address==policy.target && read_index==read_beats) late_count++;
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

// Passive two-job checker: a foreign-ID fault is reported before the poisoned
// burst drains; the terminal result contains only the prefix observed then.
// Remaining matching-ID beats are checked separately before ownership releases.
// Both the prefix length and error05 oracle come from fixed scenario policy.
`uvm_analysis_imp_decl(_coverage_rid_candidate)
`uvm_analysis_imp_decl(_coverage_rid_accepted)
`uvm_analysis_imp_decl(_coverage_rid_expected)
`uvm_analysis_imp_decl(_coverage_rid_axi)
`uvm_analysis_imp_decl(_coverage_rid_csr)
`uvm_analysis_imp_decl(_coverage_rid_status)
class abi2_uvm_coverage_rid_collector extends uvm_component;
  `uvm_component_utils(abi2_uvm_coverage_rid_collector)
  uvm_analysis_imp_coverage_rid_candidate#(abi2_uvm_job_request,abi2_uvm_coverage_rid_collector) candidate_imp;
  uvm_analysis_imp_coverage_rid_accepted#(abi2_uvm_job_request,abi2_uvm_coverage_rid_collector) accepted_imp;
  uvm_analysis_imp_coverage_rid_expected#(abi2_uvm_job_result,abi2_uvm_coverage_rid_collector) expected_imp;
  uvm_analysis_imp_coverage_rid_axi#(abi2_uvm_axi_observation,abi2_uvm_coverage_rid_collector) axi_imp;
  uvm_analysis_imp_coverage_rid_csr#(abi2_uvm_axil_observation,abi2_uvm_coverage_rid_collector) csr_imp;
  uvm_analysis_imp_coverage_rid_status#(abi2_uvm_w3_status_event,abi2_uvm_coverage_rid_collector) status_imp;
  uvm_analysis_port#(abi2_uvm_job_result) expected_ap,actual_ap;
  abi2_uvm_w3_actual_collector success_collector;
  abi2_uvm_job_request job;
  abi2_uvm_job_result result;
  int unsigned checks,accepted,predicted,reads,reserved,abort_requests,completed,irq_rises;
  bit read_burst_mode=1;
  int late_seen,wrong_seen,error_rechecks;
  int fault_beat=0,drained;
  int unsigned drain_reads;
  longint unsigned final_read_cycle;
  bit confirmed,aborted,irq_seen,status_seen,error_seen,jobid_seen,terminal,second,previous_irq;
  function new(string name,uvm_component parent);
    super.new(name,parent);
    candidate_imp=new("candidate_imp",this); accepted_imp=new("accepted_imp",this);
    expected_imp=new("expected_imp",this); axi_imp=new("axi_imp",this);
    csr_imp=new("csr_imp",this); status_imp=new("status_imp",this);
    expected_ap=new("expected_ap",this); actual_ap=new("actual_ap",this);
  endfunction
  function void verify(logic ok,string message);
    checks++; if(ok!==1'b1) `uvm_error("COVERAGE_RID",message)
  endfunction
  function void write_coverage_rid_candidate(abi2_uvm_job_request item);
    if(terminal && late_seen==1) begin second=1; success_collector.write_w3_candidate(item); return; end
    // A busy rejected START must not replace the owned cancellation job.
    // An erroneously accepted duplicate is still rejected by accepted_imp.
    if(job!=null) return;
    job=abi2_uvm_job_request::type_id::create("abort_identity"); job.copy(item);
    result=abi2_uvm_job_result::type_id::create("abort_actual");
    result.request=abi2_uvm_job_request::type_id::create("identity"); result.request.copy(item);
    result.output_addr=item.output_addr; result.output_bytes=new[0];
  endfunction
  function void write_coverage_rid_accepted(abi2_uvm_job_request item);
    accepted++;
    if(second) begin success_collector.write_w3_accepted(item); return; end
    verify(job!=null && !confirmed,"missing/duplicate first acceptance");
    if(job==null) return;
    verify(job.key()==item.key(),"accepted identity differs from candidate");
    job.copy(item); result.request.copy(item); confirmed=1;
  endfunction
  function void write_coverage_rid_expected(abi2_uvm_job_result item);
    abi2_uvm_job_result expected_result;
    predicted++;
    expected_result=abi2_uvm_job_result::type_id::create("lifecycle_expected"); expected_result.copy(item);
    // Oracle policy is fixed by the scenario, never by DUT outcome/WDATA.
    // The upstream independent fixture reference still binds the full image.
    if(predicted==1) begin
      expected_result.success=0; expected_result.error_code=8'h05;
      expected_result.input_beats=fault_beat+1; expected_result.output_beats=0;
      expected_result.output_bytes=new[0];
    end
    expected_ap.write(expected_result);
  endfunction
  function void write_coverage_rid_axi(abi2_uvm_axi_observation item);
    if(second) begin success_collector.write_w3_axi(item); return; end
    if(terminal && item.kind==ABI2_MEM_R) begin
      verify(late_seen==0 && item.id===0 && item.resp===0 &&
             item.addr===job.input_addr+(fault_beat+1+drained)*8 &&
             item.beat==fault_beat+1+drained && item.last===(item.beat==15),
             "matching drain beat order/ID/LAST mismatch");
      for(int i=0;i<8;i++) verify(item.data[i*8+:8]===job.input_bytes.get(item.addr+i),"drain data differs from independent input");
      drained++;
      if(item.last && item.id==0) begin
        verify(drained==15-fault_beat,"matching LAST released incomplete drain");
        late_seen++;
      end
      return;
    end
    verify(job!=null && !terminal,"DMA without first-job ownership");
    if(job==null || terminal) return;
    case(item.kind)
      ABI2_MEM_AR: begin
        verify(!aborted && item.addr===job.input_addr+reserved*8,"wrong/new AR after abort");
        reserved+=int'(item.len)+1; verify(reserved<=(read_burst_mode?16:505),"excess AR reservation");
      end
      ABI2_MEM_R: begin
        verify(item.addr===job.input_addr+reads*8 && reads<=fault_beat,"wrong R address/count");
        verify(item.id===((reads==fault_beat)?1:0) && item.last===0 && item.resp===0,"normal-read wrong-RID scenario unexpected response");
        if(reads==fault_beat) begin aborted=1; abort_requests++; end
        for(int i=0;i<8;i++) verify(item.data[i*8+:8]===job.input_bytes.get(item.addr+i),"input differs from frozen reference");
        reads++; result.input_beats++; final_read_cycle=item.cycle;
        if(aborted) drain_reads++;
      end
      default: verify(0,"unexpected write/reset in compute-abort job");
    endcase
  endfunction
  function void publish_if_complete();
    if(terminal || !(confirmed && aborted && irq_seen && status_seen && error_seen && jobid_seen)) return;
    verify(reads==fault_beat+1 && reserved==16 && abort_requests==1,"abort accounting");
    verify(result.completion_cycle>=final_read_cycle,"error before normal-read wrong-RID observation");
    result.terminal_count=1; terminal=1; completed++; actual_ap.write(result);
    $display("ABI2_COVERAGE_RID_RESULT beat=%0d accepted=1 R=%0d W=0 error=05 terminal=1 owner_retained=1",fault_beat,reads);
  endfunction
  function void write_coverage_rid_status(abi2_uvm_w3_status_event item);
    if(second) begin success_collector.write_w3_status(item); return; end
    verify(!$isunknown({item.busy,item.irq,item.core_done}),"unknown status");
    if(item.irq && !previous_irq) begin
      verify(job!=null && confirmed && aborted && reads==fault_beat+1 && item.busy===1 && !terminal,
             "unexpected/early/duplicate abort IRQ");
      irq_seen=1; irq_rises++; result.completion_cycle=item.cycle;
    end
    previous_irq=item.irq; publish_if_complete();
  endfunction
  function void write_coverage_rid_csr(abi2_uvm_axil_observation item);
    if(second) begin success_collector.write_w3_csr(item); return; end
    if(terminal && item.event_kind==AXIL_RESPONSE_VISIBLE && item.rsp===0 &&
       !item.write && item.addr=='h00c) begin
      verify(item.data_read[7:0]===8'h05 && item.data_read[31:24]===8'h11,
             "wrong RID replaced first error code/detail");
      error_rechecks++;
    end
    if(item.event_kind!=AXIL_RESPONSE_VISIBLE || item.rsp!==0 || job==null || terminal) return;
    if(item.write) begin
      if(item.addr=='h004 && item.data==2 && item.strb[0]) verify(0,"unexpected software ABORT in fault test");
    end else case(item.addr)
      'h008: if(item.data_read[2:1]!=0) begin
        verify((item.data_read & ~32'h20)===32'h1d5,"abort terminal status is not idle ERROR+IRQ");
        result.success=item.data_read[1]; status_seen=1;
      end
      'h00c: begin result.error_code=item.data_read[7:0]; error_seen=1; end
      'h028: begin verify(item.data_read[15:0]===job.job_id,"wrong aborted job ID"); jobid_seen=1; end
      default: begin end
    endcase
    publish_if_complete();
  endfunction
  function int pending_count(); return (job!=null && (!terminal || late_seen!=1))?1:0; endfunction
endclass

class abi2_uvm_coverage_rid_test extends abi2_uvm_w3_test;
  `uvm_component_utils(abi2_uvm_coverage_rid_test)
  abi2_uvm_coverage_rid_collector lifecycle;
  string abort_phase="read";
  abi2_uvm_coverage_rid_cfg fault;
  abi2_uvm_coverage_rid_monitor fault_mon;
  bit read_burst_mode;
  int first_beats,target_beat=0,overlap_start=0;
  function new(string name,uvm_component parent); super.new(name,parent); endfunction
  function void build_phase(uvm_phase phase);
    int rc;
    rc=$value$plusargs("COVERAGE_RID_BEAT=%d",target_beat);
    rc=$value$plusargs("COVERAGE_OVERLAP=%d",overlap_start);
    if(target_beat<0 || target_beat>14) `uvm_fatal("RID_CFG","target beat must precede matching final beat15")
    if(overlap_start!=0 && overlap_start!=1) `uvm_fatal("RID_CFG","overlap must be 0 or 1")
    abi2_uvm_memory_driver::type_id::set_inst_override(abi2_uvm_coverage_rid_driver::get_type(),"uvm_test_top.memory_agent.driver");
    abi2_uvm_memory_monitor::type_id::set_inst_override(abi2_uvm_coverage_rid_monitor::get_type(),"uvm_test_top.memory_agent.monitor");
    fault=abi2_uvm_coverage_rid_cfg::type_id::create("fault");
    uvm_config_db#(abi2_uvm_coverage_rid_cfg)::set(this,"memory_agent.*","fault_policy",fault);
    super.build_phase(phase);
    read_burst_mode=1; first_beats=16;
    fault.target_beat=target_beat;
    lifecycle=abi2_uvm_coverage_rid_collector::type_id::create("lifecycle",this);
    lifecycle.read_burst_mode=read_burst_mode;
    lifecycle.fault_beat=target_beat;
    lifecycle.success_collector=actual_collector;
  endfunction
  function void connect_phase(uvm_phase phase);
    axil_agent.mon.observed_ap.connect(csr_checker.observed_imp);
    axil_agent.mon.observed_ap.connect(bridge.observed_imp);
    axil_agent.mon.observed_ap.connect(lifecycle.csr_imp);
    collector.candidate_ap.connect(lifecycle.candidate_imp);
    collector.accepted_ap.connect(reference_model.accepted_imp);
    collector.accepted_ap.connect(lifecycle.accepted_imp);
    reference_model.expected_ap.connect(lifecycle.expected_imp);
    lifecycle.expected_ap.connect(scoreboard.expected_imp);
    lifecycle.actual_ap.connect(scoreboard.actual_imp);
    memory_agent.monitor.observed_ap.connect(lifecycle.axi_imp);
    status_monitor.observed_ap.connect(lifecycle.status_imp);
    actual_collector.actual_ap.connect(scoreboard.actual_imp);
  endfunction
  task run_phase(uvm_phase phase);
    abi2_uvm_w3_control_seq load_seq;
    longint unsigned input_base,output_base,compute_before_success;
    phase.raise_objection(this);
    wait(axil_cfg.vif.rst_ni===1); repeat(3) @(negedge axil_cfg.vif.clk_i);
    if(!$cast(fault_mon,memory_agent.monitor)) `uvm_fatal("FAULT_CFG","monitor override missing")
    load_seq=abi2_uvm_w3_control_seq::type_id::create("load_model_program");
    load_seq.intent_checker=csr_checker; load_seq.fixture=fixture; load_seq.load_all=1;
    load_seq.start(axil_agent.seqr);
    access(1,'h010,1);
    for(int n=0;n<2;n++) begin
      memory_cfg.read_gap_cycles=(read_burst_mode && n==0)?64:2;
      input_base=(n==0)?64'h1234567800001000:64'h1234567800003ff8;
      output_base=(n==0)?64'h2345678900002000:64'h2345678900004ff8;
      collector.reference_input=abi2_uvm_shadow_bytes::type_id::create("independent_input");
      for(int i=0;i<4072;i++) void'(memory_cfg.mem.write_byte(input_base-16+i,8'h3c));
      for(int i=0;i<48;i++) void'(memory_cfg.mem.write_byte(output_base-16+i,8'ha5));
      for(int i=0;i<4040;i++) begin
        void'(memory_cfg.mem.write_byte(input_base+i,fixture.input_bytes.get(i)));
        void'(collector.reference_input.put(input_base+i,fixture.input_bytes.get(i)));
      end
      access(1,'h018,input_base[31:0]); access(1,'h01c,input_base[63:32]);
      access(1,'h020,output_base[31:0]); access(1,'h024,output_base[63:32]);
      access(1,'h028,'hbee0);
      compute_before_success=status_vif.compute_valid_cycles;
      access(1,'h004,1,0,0,0,(n==0)?0:8000);
      verify(collector.accepted==n+1 && reference_model.emitted==n+1,"accept/reference accounting");
      if(n==0) begin
        if(overlap_start) begin
          verify(status_vif.busy===1 && status_vif.irq===0,"overlap must precede the fault terminal event");
          access(1,'h004,1,2);
          verify(collector.accepted==1 && lifecycle.completed==0,"busy START replaced original RID-fault job");
          $display("ABI2_COVERAGE_RID_OVERLAP accepted=1 START=SLVERR terminal=0");
        end
        while(memory_agent.monitor.r_count<target_beat+1) @(negedge axil_cfg.vif.clk_i);
        verify(fault_mon.missing_count==1 && memory_agent.monitor.read_pending &&
               memory_agent.monitor.ar_count==1 && memory_agent.monitor.aw_count==0,"exact wrong-RID injection missing");
        for(int budget=0;budget<10000 && status_vif.irq!==1;budget++) @(negedge axil_cfg.vif.clk_i);
        if(status_vif.irq!==1) `uvm_fatal("RID_TIMEOUT","wrong RID did not report fault while owner retained")
        access(0,'h008);access(0,'h00c);access(0,'h028,0,0,'hbee0,1);
        verify(scoreboard.matched==1 && lifecycle.completed==1 && lifecycle.pending_count()==1 &&
               status_vif.busy===1 && memory_agent.monitor.read_pending,"fault did not retain original owner");
        access(0,'h05c,0,0,input_base[31:0]+target_beat*8,1);access(0,'h060,0,0,input_base[63:32],1);
        access(1,'h004,1,2);
        repeat(64) @(negedge axil_cfg.vif.clk_i);
        verify(collector.accepted==1 && lifecycle.irq_rises==1 && memory_agent.monitor.r_count==target_beat+1 &&
               status_vif.busy===1 && status_vif.irq===1,"held poisoned burst lost owner or duplicated result");
        access(0,'h00c);
        verify(lifecycle.error_rechecks==1,"first-error detail must survive held ownership");
        $display("ABI2_COVERAGE_RID_HOLD beat=%0d R=%0d error=05 busy=1 START=SLVERR terminal=1",target_beat,target_beat+1);
        fault.release_late=1;
        for(int budget=0;budget<10000 && status_vif.busy!==0;budget++) @(negedge axil_cfg.vif.clk_i);
        verify(status_vif.busy===0 && !memory_agent.monitor.read_pending && lifecycle.late_seen==1 &&
               lifecycle.drained==15-target_beat && lifecycle.pending_count()==0,"matching final LAST did not release original owner");
        verify(memory_agent.monitor.r_count==16 && memory_agent.monitor.aw_count==0,"unexpected DMA during RID drain");
        for(int i=0;i<16;i++) verify(memory_cfg.mem.read_byte(output_base+i)===8'ha5,"failed job wrote output");
        $display("ABI2_COVERAGE_RID_DRAIN beat=%0d R=16 matching_last=1 busy=0 terminal=1",target_beat);
      end else begin
        wait(actual_collector.write_bytes==16);
        access(0,'h008,0,0,'h191,1);
        wait(status_vif.irq===1);
        access(0,'h008,0,0,'h1d2,1); access(0,'h00c); access(0,'h028,0,0,'hbee0,1);
        verify(scoreboard.matched==2 && actual_collector.completed==1,"recovery result not matched");
        verify(status_vif.compute_valid_cycles-compute_before_success==16667,"recovery compute count");
        for(int i=0;i<16;i++) verify(memory_cfg.mem.read_byte(output_base+i)===fixture.expected_bytes.get(i),"recovery output differs");
      end
      for(int i=0;i<4040;i++) verify(memory_cfg.mem.read_byte(input_base+i)===fixture.input_bytes.get(i),"input modified");
      for(int i=0;i<16;i++) begin
        verify(memory_cfg.mem.read_byte(input_base-16+i)===8'h3c && memory_cfg.mem.read_byte(input_base+4040+i)===8'h3c,"input guard");
        verify(memory_cfg.mem.read_byte(output_base-16+i)===8'ha5 && memory_cfg.mem.read_byte(output_base+16+i)===8'ha5,"output guard");
      end
      access(1,'h004,4); access(1,'h014,1); access(0,'h008,0,0,'h190,1);
      verify(status_vif.busy===0 && status_vif.irq===0,"idle after clear/ack");
    end
    repeat(8) @(negedge axil_cfg.vif.clk_i);
    scoreboard.finish_checks();
    verify(collector.accepted==2 && lifecycle.accepted==2 && lifecycle.predicted==2 &&
           collector.commits==1 && collector.publishes==1 && lifecycle.completed==1 &&
           actual_collector.completed==1 && scoreboard.matched==2,"lifecycle/publication conservation");
    verify(csr_checker.submitted==csr_checker.completed && csr_checker.requests==csr_checker.responses &&
           csr_checker.responses==csr_checker.completed && csr_checker.intent_q.size()==0 && csr_checker.pending==null,
           "CSR conservation");
    verify(collector.requests==collector.handshakes && memory_agent.monitor.r_count==first_beats+505 &&
           memory_agent.monitor.w_count==2 && memory_agent.monitor.b_count==2 &&
           !memory_agent.monitor.read_pending && !memory_agent.monitor.write_pending,"DMA/config conservation");
    $display("ABI2_COVERAGE_RID_RECOVERY accepted=2 failed=1 successful=1 matched=2 input_beats=%0d output_beats=2 b=2 publishes=1 commits=1 same_job_id=1",first_beats+505);
    $display("ABI2_UVM_RESULT suite=coveragerid checks=%0d observed=%0d pending=%0d",
      checks+lifecycle.checks+csr_checker.checks+collector.checks+reference_model.checks+scoreboard.checks+
      actual_collector.checks+memory_agent.monitor.checks+axil_agent.mon.checks,
      memory_agent.monitor.r_count+memory_agent.monitor.w_count+csr_checker.completed,
      scoreboard.pending_count()+collector.pending_count()+lifecycle.pending_count()+actual_collector.pending_count()+axil_agent.mon.pending_count());
    phase.drop_objection(this);
  endtask
endclass
