class abi2_uvm_write_abort_actual extends uvm_component;
  `uvm_component_utils(abi2_uvm_write_abort_actual)
  uvm_analysis_imp_w3_candidate#(abi2_uvm_job_request,abi2_uvm_write_abort_actual) candidate_imp;
  uvm_analysis_imp_w3_accepted#(abi2_uvm_job_request,abi2_uvm_write_abort_actual) accepted_imp;
  uvm_analysis_imp_w3_axi#(abi2_uvm_axi_observation,abi2_uvm_write_abort_actual) axi_imp;
  uvm_analysis_imp_w3_csr#(abi2_uvm_axil_observation,abi2_uvm_write_abort_actual) csr_imp;
  uvm_analysis_imp_w3_status#(abi2_uvm_w3_status_event,abi2_uvm_write_abort_actual) status_imp;
  uvm_analysis_port#(abi2_uvm_job_result) actual_ap;
  abi2_uvm_job_request job;
  abi2_uvm_job_result result;
  int unsigned checks,accepted,completed,read_bytes,write_bytes,ar_count,aw_count,b_count;
  int unsigned core_before_b,start_stall_reads,no_early_status,irq_rises;
  int unsigned total_reads,total_writes,total_b;
  bit confirmed,irq_seen,status_seen,error_seen,jobid_seen,terminal,previous_irq;
  string mode="w";
  function int target_bytes(); return (accepted==1 && mode=="split")?8:16; endfunction
  bit start_handshook;
  // Opt-in full-output error observation for the completion-edge abort test.
  // This does not define the expected outcome; the independent policy does.
  bit allow_full_output_error;
  longint unsigned reserved_read_bytes,reserved_write_bytes;
  function new(string name,uvm_component parent);
    super.new(name,parent);
    candidate_imp=new("candidate_imp",this); accepted_imp=new("accepted_imp",this);
    axi_imp=new("axi_imp",this); csr_imp=new("csr_imp",this); status_imp=new("status_imp",this);
    actual_ap=new("actual_ap",this);
  endfunction
  function void verify(logic ok,string message);
    checks++; if(ok!==1'b1) `uvm_error("WRITE_ABORT",message)
  endfunction
  function void write_w3_candidate(abi2_uvm_job_request item);
    // Busy rejected START candidates must not replace an already owned job.
    if(job!=null && !terminal) return;
    job=abi2_uvm_job_request::type_id::create("candidate_identity"); job.copy(item);
    result=abi2_uvm_job_result::type_id::create("actual_result");
    result.request=abi2_uvm_job_request::type_id::create("identity"); result.request.copy(job);
    result.output_bytes=new[16]; foreach(result.output_bytes[i]) result.output_bytes[i]=8'ha5;
    confirmed=0; terminal=0; irq_seen=0; status_seen=0; error_seen=0; jobid_seen=0;
    read_bytes=0; write_bytes=0; ar_count=0; aw_count=0; b_count=0;
    reserved_read_bytes=0; reserved_write_bytes=0; start_handshook=0;
  endfunction
  function void write_w3_accepted(abi2_uvm_job_request item);
    verify(job!=null,"accepted job without candidate"); if(job==null) return;
    verify(item.key()==job.key() && !confirmed,"wrong/duplicate accepted identity");
    if(item.key()!=job.key() || confirmed) return;
    job.copy(item); result.request.copy(item); confirmed=1; accepted++;
  endfunction
  function void write_w3_axi(abi2_uvm_axi_observation item);
    if(item.kind==ABI2_MEM_RESET) begin
      verify(0,"unexpected AXI reset: W4 reconciliation not enabled"); return;
    end
    verify(job!=null && !terminal,"DMA without owned job"); if(job==null || terminal) return;
    case(item.kind)
      ABI2_MEM_AR: begin
        verify(item.addr===job.input_addr+reserved_read_bytes,"noncontiguous/wrong AR address");
        reserved_read_bytes+=(int'(item.len)+1)*8; ar_count++;
        verify(reserved_read_bytes<=4040,"excess input reservation");
        verify(item.cache===3 && item.prot===0 && item.qos===0 && item.lock===0,"AR attributes");
      end
      ABI2_MEM_R: begin
        verify(item.addr===job.input_addr+read_bytes && read_bytes<4040,"R address/count");
        for(int i=0;i<8;i++)
          verify(item.data[i*8+:8]===job.input_bytes.get(item.addr+i),"input DMA differs from frozen independent input");
        read_bytes+=8; result.input_beats++; total_reads++;
        if(!start_handshook) start_stall_reads++;
      end
      ABI2_MEM_AW: begin
        if(aw_count==0) result.output_addr=item.addr;
        verify(item.addr===job.output_addr+reserved_write_bytes,"noncontiguous/wrong AW address");
        reserved_write_bytes+=(int'(item.len)+1)*8; aw_count++;
        verify(reserved_write_bytes<=16,"unexpected output reservation/guard write");
        verify(item.cache===3 && item.prot===0 && item.qos===0 && item.lock===0,"AW attributes");
      end
      ABI2_MEM_W: begin
        verify(item.addr===job.output_addr+write_bytes && write_bytes<target_bytes() && item.strb===((accepted!=1)?8'hff:((mode=="aw" || write_bytes!=0)?8'h00:8'hff)),"output address/strobe/count");
        for(int i=0;i<8;i++) if(write_bytes+i<16 && item.strb[i]) result.output_bytes[write_bytes+i]=item.data[i*8+:8];
        write_bytes+=8; result.output_beats++; total_writes++;
      end
      ABI2_MEM_B: begin b_count++; total_b++; result.final_b_cycle=item.cycle; end
      default: verify(0,"unknown AXI event");
    endcase
  endfunction
  function void write_w3_status(abi2_uvm_w3_status_event item);
    verify(!$isunknown({item.irq,item.busy,item.core_done}),"unknown public status");
    if(job!=null && !terminal) begin
      if(item.core_done && (write_bytes<target_bytes() || b_count<aw_count)) core_before_b++;
      if(item.irq && !previous_irq) begin
        verify(confirmed && write_bytes==target_bytes() && read_bytes==4040 && b_count==aw_count && b_count>0,
               "IRQ before output final B/input completion");
        irq_seen=1; irq_rises++; result.completion_cycle=item.cycle;
      end
    end
    previous_irq=item.irq;
    // CSR and status analysis callbacks may arrive in either order.
    maybe_publish();
  endfunction
  function void maybe_publish();
    if(terminal || !(confirmed && irq_seen && status_seen && error_seen && jobid_seen)) return;
    verify(read_bytes==4040 && write_bytes==target_bytes() && reserved_read_bytes==4040 &&
           reserved_write_bytes==target_bytes() && b_count==aw_count && b_count>0,"incomplete DMA at successful status");
    verify(result.final_b_cycle>0 && result.completion_cycle>=result.final_b_cycle,"cancel completion before final B");
    result.terminal_count=1; terminal=1; completed++; actual_ap.write(result);
    `uvm_info("W3_JOB_DONE",$sformatf("job=%0h input_beats=%0d output_beats=%0d ar=%0d aw=%0d b=%0d final_b=%0d irq=%0d",
      job.job_id,result.input_beats,result.output_beats,ar_count,aw_count,b_count,
      result.final_b_cycle,result.completion_cycle),UVM_LOW)
  endfunction
  function void write_w3_csr(abi2_uvm_axil_observation item);
    if(item.event_kind==AXIL_RESET) return;
    if(job==null) return;
    if(item.write && item.addr=='h004 && item.uid==job.submission_uid) begin
      if(item.event_kind==AXIL_RESPONSE_VISIBLE && item.rsp!==0 && !confirmed) job=null;
      if(item.event_kind==AXIL_RESPONSE_HANDSHAKE) start_handshook=1;
      return;
    end
    if(item.event_kind!=AXIL_RESPONSE_VISIBLE || item.write || item.rsp!==0 || terminal) return;
    case(item.addr)
      'h008: begin
        if(write_bytes<target_bytes() || b_count<aw_count) begin
          verify(item.data_read[2:1]===0 && item.data_read[6]===0,"early DONE/ERROR/IRQ_PENDING before final B");
          if(write_bytes==target_bytes()) no_early_status++;
        end
        if(item.data_read[1]===1) begin
          verify(item.data_read[2]===0 && item.data_read[0]===0,"successful STATUS contains ERROR/BUSY");
          result.success=item.data_read[1] && !item.data_read[2]; status_seen=1;
        end
        if(allow_full_output_error && item.data_read[2]===1) begin
          verify(item.data_read[1]===0 && item.data_read[0]===0,
                 "error STATUS contains DONE/BUSY");
          result.success=0; status_seen=1;
        end
      end
      'h00c: begin result.error_code=item.data_read[7:0]; error_seen=1; end
      'h028: begin verify(item.data_read[15:0]===job.job_id,"observed job ID mismatch"); jobid_seen=1; end
      default: begin end
    endcase
    maybe_publish();
  endfunction
  function int pending_count(); return (job!=null && !terminal)?1:0; endfunction
endclass
