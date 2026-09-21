// Component: successful observed writes -> independent shadow and START snapshot.
// This does not validate descriptor arithmetic or replace the fixture binder.
class abi2_uvm_config_collector extends uvm_component;
  `uvm_component_utils(abi2_uvm_config_collector)
  uvm_analysis_imp#(abi2_uvm_axil_observation,abi2_uvm_config_collector) observed_imp;
  uvm_analysis_port#(abi2_uvm_job_request) candidate_ap, accepted_ap;
  // Populated by the test's independent input source, never from DUT RDATA.
  abi2_uvm_shadow_bytes reference_input;
  protected logic [31:0] regs[int unsigned];
  protected abi2_uvm_shadow_bytes weights, parameters, lut, descriptor_bank[2];
  protected abi2_uvm_axil_observation pending[string];
  protected abi2_uvm_job_request candidates[string];
  protected bit visible[string];
  protected bit active_bank, model_valid, program_valid;
  protected int unsigned model_generation, program_generation, epoch;
  protected logic [31:0] active_program, active_model;
  protected logic [7:0] active_profile;
  protected int unsigned active_count;
  int unsigned checks, requests, responses, handshakes, accepted, rejected;
  int unsigned cancelled_requests, cancelled_candidates, commits, publishes;
  function new(string name,uvm_component parent);
    super.new(name,parent); observed_imp=new("observed_imp",this);
    candidate_ap=new("candidate_ap",this); accepted_ap=new("accepted_ap",this);
    reset_state(0);
  endfunction
  function void verify(logic ok,string id,string message);
    checks++; if(ok!==1'b1) `uvm_error(id,message)
  endfunction
  function void reset_state(int unsigned new_epoch);
    cancelled_requests+=pending.num(); cancelled_candidates+=candidates.num();
    pending.delete(); candidates.delete(); visible.delete(); regs.delete();
    epoch=new_epoch; active_bank=0; model_valid=0; program_valid=0;
    model_generation=0; program_generation=0; active_count=0;
    active_program=0; active_model=0; active_profile=0;
    regs['h710]=2; regs['h80c]=2; regs['h828]=15;
    weights=abi2_uvm_shadow_bytes::type_id::create("weights");
    parameters=abi2_uvm_shadow_bytes::type_id::create("parameters");
    lut=abi2_uvm_shadow_bytes::type_id::create("lut");
    for(int b=0;b<2;b++) descriptor_bank[b]=abi2_uvm_shadow_bytes::type_id::create($sformatf("desc%0d",b));
    // reference_input belongs to the external scenario, not DUT reset state.
  endfunction
  function int pending_count(); return pending.num()+candidates.num(); endfunction
  function logic [31:0] reg_value(int unsigned address);
    if(regs.exists(address)) return regs[address]; return 0;
  endfunction
  function logic [7:0] staged_byte(int unsigned address); return descriptor_bank[!active_bank].get(address); endfunction
  function logic [7:0] weight_byte(int unsigned address); return weights.get(address); endfunction
  function logic [7:0] parameter_byte(int unsigned address); return parameters.get(address); endfunction
  function logic [7:0] lut_byte(int unsigned address); return lut.get(address); endfunction
  function bit model_is_valid(); return model_valid; endfunction
  function int active_generation(); return program_generation; endfunction
  function logic [31:0] merge_bytes(logic [31:0] before_value,
                                    logic [31:0] value,logic [3:0] strb);
    logic [31:0] result;
    result=before_value;
    for(int i=0;i<4;i++) if(strb[i]) result[8*i+:8]=value[8*i+:8];
    return result;
  endfunction
  function void apply_write(abi2_uvm_axil_observation item);
    logic [31:0] strobed,merged,location;
    int unsigned address;
    address=item.addr; strobed=merge_bytes(0,item.data,item.strb);
    if(address>='h100 && address<='h6ff) begin
      for(int i=0;i<4;i++) if(item.strb[i])
        void'(descriptor_bank[!active_bank].put(address-'h100+i,item.data[8*i+:8]));
      return;
    end
    case(address)
      'h700: begin
        if(strobed[0]) begin
          descriptor_bank[!active_bank]=abi2_uvm_shadow_bytes::type_id::create("cleared_staging");
          regs['h704]=0; regs['h708]=0; regs['h70c]=0; regs['h710]=2;
        end
        if(strobed[1]) begin
          active_bank=!active_bank; active_count=reg_value('h704);
          active_program=reg_value('h708); active_model=reg_value('h70c);
          active_profile=reg_value('h710); program_generation++; commits++; program_valid=1;
          regs['h704]=0; regs['h708]=0; regs['h70c]=0; regs['h710]=2;
        end
      end
      'h800: begin
        if(strobed[0]) model_valid=0; // Portal CLEAR does not clear physical RAM.
        if(strobed[1]) begin model_valid=1; model_generation++; publishes++; end
      end
      'h82c: if(strobed[0]) begin
        location=reg_value('h820);
        for(int i=0;i<4;i++) if((reg_value('h828)>>i)&1)
          // Physical mapping is interleaved bank per 32-bit word: {row,bank}.
          void'(weights.put(location*4+i,(reg_value('h824)>>(8*i))&255));
        model_valid=0;
      end
      'h844: if(strobed[0]) begin
        location=reg_value('h830);
        for(int word_index=0;word_index<4;word_index++)
          for(int i=0;i<4;i++)
            void'(parameters.put(location*16+word_index*4+i,
                  (reg_value('h834+word_index*4)>>(8*i))&255));
        model_valid=0;
      end
      'h850: if(strobed[0]) begin
        void'(lut.put(reg_value('h848),reg_value('h84c))); model_valid=0;
      end
      'h004,'h014: begin end // Lifecycle/IRQ checking belongs to the job checker.
      'h010,'h018,'h01c,'h020,'h024,'h028,'h064,
      'h704,'h708,'h70c,'h710,'h808,'h80c,'h810,'h814,'h818,'h81c,
      'h820,'h824,'h828,'h830,'h834,'h838,'h83c,'h840,'h848,'h84c: begin
        merged=merge_bytes(reg_value(address),item.data,item.strb);
        case(address)
          'h010: merged &= 1;
          'h028: merged &= 'hffff;
          'h064: merged &= 3;
          'h704: merged &= 'h7f;
          'h710,'h80c,'h84c: merged &= 'hff;
          'h810,'h848: merged &= 'hfff;
          'h814: merged &= 'h1fff;
          'h820,'h830: merged &= 'h7ff;
          'h828: merged &= 15;
          default: begin end
        endcase
        regs[address]=merged;
        if(address>='h808 && address<='h81c && (|item.strb)) model_valid=0;
      end
      default: verify(0,"W2_CONFIG_ADDR","successful write outside implemented shadow contract");
    endcase
  endfunction
  function abi2_uvm_job_request snapshot(abi2_uvm_axil_observation item);
    abi2_uvm_job_request job;
    job=abi2_uvm_job_request::type_id::create("candidate_job");
    job.epoch=item.epoch; job.submission_uid=item.uid; job.job_id=reg_value('h028);
    job.model_generation=model_generation; job.program_generation=program_generation;
    job.model_id=reg_value('h808); job.program_id=active_program; job.profile=active_profile;
    job.descriptor_count=active_count; job.parameter_used=reg_value('h810); job.lut_used=reg_value('h814);
    job.input_addr={reg_value('h01c),reg_value('h018)};
    job.output_addr={reg_value('h024),reg_value('h020)};
    job.request_cycle=(item.aw_cycle>item.w_cycle)?item.aw_cycle:item.w_cycle;
    job.published_model=model_valid; job.published_program=program_valid;
    job.weights=weights.snapshot(); job.parameters=parameters.snapshot(); job.lut=lut.snapshot();
    job.descriptors=descriptor_bank[active_bank].snapshot();
    if(reference_input!=null) job.input_bytes=reference_input.snapshot();
    return job;
  endfunction
  function void write(abi2_uvm_axil_observation item);
    string transaction_key;
    abi2_uvm_axil_observation held;
    abi2_uvm_job_request job,published;
    logic [31:0] strobed;
    transaction_key=$sformatf("%0d:%0d",item.epoch,item.uid);
    // W1 AXIL_RESET combines hard reset and flush without a reason field.
    // A later recovery bridge must call reset_state for POR/hard reset only.
    // Do not silently destroy persistent model/program shadow on hard flush.
    if(item.event_kind==AXIL_RESET) begin
      verify(0,"W2_RECOVERY_KIND","route reset/flush through a reason-aware recovery bridge"); return;
    end
    verify(item.epoch==epoch,"W2_EPOCH","stale/unannounced AXIL epoch");
    if(item.epoch!=epoch) return;
    case(item.event_kind)
      AXIL_REQUEST: begin
        verify(!pending.exists(transaction_key),"W2_ORDER","duplicate request UID");
        if(pending.exists(transaction_key)) return;
        verify(!$isunknown({item.addr,item.data,item.strb}) || !item.write,
               "W2_CONFIG_X","unknown accepted write payload");
        held=abi2_uvm_axil_observation::type_id::create("held_request"); held.copy(item);
        pending[transaction_key]=held; visible[transaction_key]=0; requests++;
        strobed=merge_bytes(0,item.data,item.strb);
        if(item.write && item.addr=='h004 && strobed[0]) begin
          job=snapshot(item); candidates[transaction_key]=job;
          published=abi2_uvm_job_request::type_id::create("candidate_publication");
          published.copy(job); candidate_ap.write(published);
        end
      end
      AXIL_RESPONSE_VISIBLE: begin
        verify(pending.exists(transaction_key) && !visible[transaction_key],"W2_ORDER","missing/duplicate first response");
        if(!pending.exists(transaction_key) || visible[transaction_key]) return;
        held=pending[transaction_key]; visible[transaction_key]=1; responses++;
        verify(item.rsp===2'b00 || item.rsp===2'b10,"W2_RESPONSE","unknown/unsupported CSR response");
        if(item.rsp===2'b00) begin
          if(held.write) apply_write(held);
          if(candidates.exists(transaction_key)) begin
            job=candidates[transaction_key]; job.visible_cycle=item.visible_cycle;
            verify(job.published_model && job.published_program && job.model_id==active_model,
                   "W2_START_CONFIG","successful START without compatible publication");
            published=abi2_uvm_job_request::type_id::create("accepted_publication");
            published.copy(job); accepted_ap.write(published); accepted++;
          end
        end else rejected++;
        candidates.delete(transaction_key);
      end
      AXIL_RESPONSE_HANDSHAKE: begin
        verify(pending.exists(transaction_key) && visible[transaction_key],"W2_ORDER","response handshake without first-visible response");
        if(!pending.exists(transaction_key) || !visible[transaction_key]) return;
        pending.delete(transaction_key); visible.delete(transaction_key); handshakes++;
      end
      default: verify(0,"W2_ORDER","unrecognized AXIL observation");
    endcase
  endfunction
endclass
