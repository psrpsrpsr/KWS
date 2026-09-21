`uvm_analysis_imp_decl(_candidate)
`uvm_analysis_imp_decl(_accepted)
class abi2_uvm_w2_sink extends uvm_component;
  `uvm_component_utils(abi2_uvm_w2_sink)
  uvm_analysis_imp_candidate#(abi2_uvm_job_request,abi2_uvm_w2_sink) candidate_imp;
  uvm_analysis_imp_accepted#(abi2_uvm_job_request,abi2_uvm_w2_sink) accepted_imp;
  abi2_uvm_job_request candidate_q[$],accepted_q[$];
  function new(string name,uvm_component parent);
    super.new(name,parent); candidate_imp=new("candidate_imp",this); accepted_imp=new("accepted_imp",this);
  endfunction
  function void write_candidate(abi2_uvm_job_request item);
    abi2_uvm_job_request copy_job;
    copy_job=abi2_uvm_job_request::type_id::create("candidate_copy"); copy_job.copy(item);
    candidate_q.push_back(copy_job);
  endfunction
  function void write_accepted(abi2_uvm_job_request item);
    abi2_uvm_job_request copy_job;
    copy_job=abi2_uvm_job_request::type_id::create("accepted_copy"); copy_job.copy(item);
    accepted_q.push_back(copy_job);
  endfunction
endclass

class abi2_uvm_w2_selftest extends uvm_test;
  `uvm_component_utils(abi2_uvm_w2_selftest)
  abi2_uvm_config_collector collector;
  abi2_uvm_job_scoreboard scoreboard;
  abi2_uvm_w2_sink sink;
  uvm_analysis_port#(abi2_uvm_axil_observation) config_ap;
  uvm_analysis_port#(abi2_uvm_job_result) expected_ap,actual_ap;
  longint unsigned uid,cycle_count;
  int unsigned checks,synthetic_events;
  string negative;
  function new(string name,uvm_component parent);
    super.new(name,parent); config_ap=new("config_ap",this);
    expected_ap=new("expected_ap",this); actual_ap=new("actual_ap",this);
  endfunction
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    collector=abi2_uvm_config_collector::type_id::create("collector",this);
    scoreboard=abi2_uvm_job_scoreboard::type_id::create("scoreboard",this);
    sink=abi2_uvm_w2_sink::type_id::create("sink",this);
  endfunction
  function void connect_phase(uvm_phase phase);
    config_ap.connect(collector.observed_imp);
    collector.candidate_ap.connect(sink.candidate_imp);
    collector.accepted_ap.connect(sink.accepted_imp);
    expected_ap.connect(scoreboard.expected_imp); actual_ap.connect(scoreboard.actual_imp);
  endfunction
  function void verify(logic ok,string message);
    checks++; if(ok!==1'b1) `uvm_error("W2_SELFTEST",message)
  endfunction
  function abi2_uvm_axil_observation request(logic [11:0] address,logic [31:0] data,
                                           logic [3:0] strb=15,bit wr=1);
    abi2_uvm_axil_observation item;
    item=abi2_uvm_axil_observation::type_id::create("stimulus_observation");
    item.epoch=1; item.uid=uid++; item.addr=address; item.data=data; item.strb=strb;
    item.write=wr; item.aw_cycle=++cycle_count; item.w_cycle=++cycle_count;
    item.event_kind=AXIL_REQUEST; config_ap.write(item); synthetic_events++;
    return item;
  endfunction
  function void response(abi2_uvm_axil_observation item,logic [1:0] rsp=0,bit finish_now=1);
    item.rsp=rsp; item.event_kind=AXIL_RESPONSE_VISIBLE;
    item.visible_cycle=++cycle_count; config_ap.write(item); synthetic_events++;
    if(finish_now) finish_response(item);
  endfunction
  function void finish_response(abi2_uvm_axil_observation item);
    item.event_kind=AXIL_RESPONSE_HANDSHAKE;
    item.handshake_cycle=cycle_count+20; cycle_count+=20;
    config_ap.write(item); synthetic_events++;
  endfunction
  function void config_write(logic [11:0] address,logic [31:0] data,logic [3:0] strb=15,logic [1:0] rsp=0);
    abi2_uvm_axil_observation item;
    item=request(address,data,strb); response(item,rsp);
  endfunction
  function abi2_uvm_job_result result_for(abi2_uvm_job_request job,bit actual_stream);
    abi2_uvm_job_result result;
    logic [127:0] independent_actual;
    result=abi2_uvm_job_result::type_id::create("synthetic_result");
    result.request=abi2_uvm_job_request::type_id::create("identity"); result.request.copy(job);
    // No model prediction: these two fixed streams test matching/checkers only.
    independent_actual=128'h000000008b8a89888786858483828180;
    result.output_bytes=new[16];
    for(int i=0;i<16;i++) begin
      if(actual_stream) result.output_bytes[i]=independent_actual[8*i+:8];
      else result.output_bytes[i]=(i<12)?128+i:0;
    end
    result.output_addr=job.output_addr; result.input_beats=505; result.output_beats=2;
    result.success=1; result.error_code=0; result.terminal_count=1;
    result.final_b_cycle=1000; result.completion_cycle=1001; return result;
  endfunction
  task run_phase(uvm_phase phase);
    abi2_uvm_axil_observation item;
    abi2_uvm_job_request first_job,second_job,third_job;
    abi2_uvm_job_result expected_result,actual_result,other_expected,other_actual;
    abi2_uvm_shadow_bytes copy_bytes;
    int before_accepted,before_candidates;
    logic [31:0] random_word,expected_word;
    phase.raise_objection(this);
    void'($value$plusargs("ABI2_W2_NEGATIVE=%s",negative));
    collector.reset_state(1); scoreboard.common_reset(1);
    collector.reference_input=abi2_uvm_shadow_bytes::type_id::create("independent_input");
    for(int i=0;i<4040;i++) void'(collector.reference_input.put(64'h1234567800001000+i,i%251));
    verify(!collector.reference_input.has(64'h1234567800000fff),"absent bytes were silently initialized");
    verify($isunknown(collector.reference_input.get(64'h1234567800000fff)),"absent byte must remain unknown");
    copy_bytes=collector.reference_input.snapshot();
    verify(copy_bytes!=collector.reference_input && copy_bytes.is_frozen(),"snapshot ownership/freeze");
    verify(!copy_bytes.put(64'h1234567800001000,99),"frozen snapshot accepted a write");
    verify(!collector.reference_input.put(0,8'hxx),"unknown reference byte accepted");

    config_write('h018,'h11223344);
    config_write('h018,'haabbccdd,5);
    verify(collector.reg_value('h018)==32'h11bb33dd,"WSTRB merge");
    config_write('h018,'hffffffff,0);
    config_write('h018,'hdeadbeef,15,2);
    verify(collector.reg_value('h018)==32'h11bb33dd,"zero/rejected write changed shadow");
    item=request('h018,0,15,0); item.data_read=32'hffffeeee; response(item);
    verify(collector.reg_value('h018)==32'h11bb33dd,"readback overwrote independent shadow");

    config_write('h018,'h1000); config_write('h01c,'h12345678);
    config_write('h020,'h2000); config_write('h024,'habcd0000);
    config_write('h028,'hffff1234); verify(collector.reg_value('h028)=='h1234,"job ID width");
    config_write('h808,'h4b575369); config_write('h80c,2);
    config_write('h810,1700); config_write('h814,3072);
    config_write('h820,7); config_write('h824,'h44332211); config_write('h828,5);
    config_write('h82c,1,0);
    verify($isunknown(collector.weight_byte(28)),"zero-strobe PUSH loaded weight");
    config_write('h82c,1,1);
    verify(collector.weight_byte(28)==8'h11 && collector.weight_byte(30)==8'h33 &&
           $isunknown(collector.weight_byte(29)),"weight location/byte validity/strobe");
    config_write('h830,11);
    config_write('h834,'h03020100); config_write('h838,'h07060504);
    config_write('h83c,'h0b0a0908); config_write('h840,'h0f0e0d0c);
    config_write('h844,1,1);
    for(int i=0;i<16;i++) verify(collector.parameter_byte(176+i)==i,"parameter lane map");
    config_write('h848,3071); config_write('h84c,'hffffff89); config_write('h850,1,1);
    verify(collector.lut_byte(3071)==8'h89,"LUT location/data narrowing");
    config_write('h800,2,1); verify(collector.model_is_valid(),"publish not reflected");
    config_write('h808,'h00000000,0);
    verify(collector.model_is_valid(),"zero-strobe metadata write invalidated model");
    config_write('h800,2,1);

    config_write('h700,1,1); config_write('h100,'h00000000,1);
    verify(collector.staged_byte(0)==0 && $isunknown(collector.staged_byte(1)),"descriptor valid bytes");
    // A patterned 69-record transport fixture, NOT executable BCResNet math.
    for(int word_index=0;word_index<276;word_index++)
      config_write('h100+word_index*4,32'h04030201+word_index);
    config_write('h704,69); config_write('h708,'h4b571069);
    config_write('h70c,'h4b575369); config_write('h710,2);
    config_write('h700,2,1,2);
    verify(collector.active_generation()==0 && collector.reg_value('h704)==69,"failed COMMIT modified active/staging");
    config_write('h700,2,1);
    verify(collector.active_generation()==1 && collector.reg_value('h704)==0 &&
           collector.reg_value('h708)==0 && collector.reg_value('h710)==2,"atomic publication/staging metadata reset");

    before_accepted=collector.accepted; before_candidates=sink.candidate_q.size();
    item=request('h004,1,1);
    verify(collector.accepted==before_accepted && sink.candidate_q.size()==before_candidates+1,
           "START intent must reserve, not accept");
    void'(collector.reference_input.put(64'h1234567800001000,99));
    // Mutate the original transaction handle: retained request must be a copy.
    item.addr='h018; item.data='hfeedface;
    response(item,0,0);
    verify(collector.accepted==before_accepted+1 && collector.handshakes+1==collector.responses,
           "START must be confirmed on first-visible response before BREADY");
    first_job=sink.accepted_q[0];
    verify(first_job.input_bytes.get(64'h1234567800001000)==0 &&
           first_job.input_addr==64'h1234567800001000 && first_job.output_addr==64'habcd000000002000,
           "START snapshot was contaminated or high addresses truncated");
    verify(first_job.descriptors.known_range(0,1104) && first_job.descriptor_count==69 &&
           first_job.parameter_used==1700 && first_job.lut_used==3072,"job descriptor/model envelope");
    verify(sink.candidate_q[0].visible_cycle==0 && first_job.visible_cycle>first_job.request_cycle,
           "candidate publication mutated after confirmation");
    finish_response(item);
    verify(collector.accepted==before_accepted+1,"handshake duplicated accepted job");
    config_write('h100,'hffffffff);
    config_write('h700,1,1);
    verify(first_job.descriptors.get(0)==1 && $isunknown(collector.staged_byte(0)),"staging CLEAR corrupted active snapshot");
    item=request('h004,1,1); response(item,2);
    verify(collector.accepted==before_accepted+1,"SLVERR START became accepted job");
    item=request('h004,1,0); response(item);
    verify(collector.accepted==before_accepted+1,"zero-strobe START became accepted job");

    // Distinct submission UIDs, same architectural job ID, out-of-order streams.
    item=request('h004,1,1); response(item); second_job=sink.accepted_q[1];
    item=request('h004,1,1); response(item); third_job=sink.accepted_q[2];
    verify(first_job.job_id==second_job.job_id && first_job.key()!=second_job.key(),"job ID reuse alias");
    expected_result=result_for(first_job,0); actual_result=result_for(first_job,1);
    actual_ap.write(actual_result); actual_result.output_bytes[0]=0;
    expected_ap.write(expected_result);
    verify(scoreboard.matched==1 && scoreboard.actual_first==1,"actual-first matching/deep copy");
    expected_result=result_for(second_job,0); actual_result=result_for(second_job,1);
    other_expected=result_for(third_job,0); other_actual=result_for(third_job,1);
    expected_ap.write(expected_result); expected_result.output_bytes[1]=0;
    actual_ap.write(other_actual); expected_ap.write(other_expected); actual_ap.write(actual_result);
    verify(scoreboard.matched==3 && scoreboard.pending_count()==0,"interleaved identical job-ID matching");

    // Every CSR WSTRB encoding, varied data but independently assembled intent.
    for(int mask=0;mask<16;mask++) begin
      config_write('h818,'h12345678);
      random_word=$urandom(); expected_word=32'h12345678;
      for(int lane=0;lane<4;lane++) if((mask>>lane)&1)
        expected_word[8*lane+:8]=random_word[8*lane+:8];
      config_write('h818,random_word,mask);
      verify(collector.reg_value('h818)===expected_word,"all-strobe independent merge");
    end
    config_write('h820,'hffffffff); config_write('h824,'hffeeddcc); config_write('h828,15);
    config_write('h82c,1,1);
    verify(collector.weight_byte(8188)==8'hcc && collector.weight_byte(8191)==8'hff,
           "highest bank/row or lane truncated");
    verify(first_job.weights.get(28)==8'h11 && !first_job.weights.has(8188),
           "subsequent model write changed old snapshot");

    // Each optional negative run must emit exactly one designated UVM_ERROR.
    if(negative!="") begin
      expected_result=result_for(third_job,0); actual_result=result_for(third_job,1);
      expected_result.request.submission_uid=1000000; actual_result.request.submission_uid=1000000;
      case(negative)
        "byte": actual_result.output_bytes[3]^=1;
        "padding": actual_result.output_bytes[15]=1;
        "unknown": actual_result.output_bytes[0]='x;
        "address": actual_result.output_addr+=8;
        "counts": actual_result.output_beats=1;
        "extra_beat": actual_result.output_beats=3;
        "size": actual_result.output_bytes=new[15](actual_result.output_bytes);
        "status": actual_result.error_code=1;
        "early_b": actual_result.completion_cycle=actual_result.final_b_cycle-1;
        "unknown_status": begin actual_result.success='x; expected_result.success='x; end
        "unknown_address": begin actual_result.output_addr='x; expected_result.output_addr='x; end
        "empty_success": begin
          actual_result.input_beats=0; expected_result.input_beats=0;
          actual_result.output_beats=0; expected_result.output_beats=0;
          actual_result.terminal_count=0; expected_result.terminal_count=0;
          actual_result.output_bytes=new[0]; expected_result.output_bytes=new[0];
        end
        "duplicate","stale","recovery","identity_x": begin end
        default: `uvm_fatal("W2_TEST_CONFIG","unknown negative variant")
      endcase
      expected_ap.write(expected_result); actual_ap.write(actual_result);
      if(negative=="duplicate") actual_ap.write(actual_result);
      if(negative=="identity_x") begin actual_result.request.job_id='x; actual_ap.write(actual_result); end
      if(negative=="stale") begin
        scoreboard.common_reset(2); actual_ap.write(actual_result);
      end
      if(negative=="recovery") begin
        item=abi2_uvm_axil_observation::type_id::create("ambiguous_reset");
        item.event_kind=AXIL_RESET; config_ap.write(item);
      end
    end

    // Explicit reset cancellation, separately accounted on both streams.
    expected_result=result_for(first_job,0); expected_result.request.submission_uid=2000000;
    actual_result=result_for(second_job,1); actual_result.request.submission_uid=2000001;
    expected_result.request.epoch=scoreboard.epoch; actual_result.request.epoch=scoreboard.epoch;
    expected_ap.write(expected_result); actual_ap.write(actual_result);
    scoreboard.common_reset(scoreboard.epoch+1);
    verify(scoreboard.cancelled_expected==1 && scoreboard.cancelled_actual==1,"reset cancellation accounting");
    // A new epoch may reuse both job ID and submission UID without aliasing.
    expected_result=result_for(first_job,0); actual_result=result_for(first_job,1);
    expected_result.request.epoch=scoreboard.epoch; actual_result.request.epoch=scoreboard.epoch;
    expected_ap.write(expected_result); actual_ap.write(actual_result);
    scoreboard.finish_checks();
    verify(collector.pending_count()==0 && collector.requests==collector.responses &&
           collector.responses==collector.handshakes,"collector pending/conservation");
    item=request('h004,1,1);
    collector.reset_state(2);
    verify(collector.cancelled_requests==1 && collector.cancelled_candidates==1 &&
           !collector.model_is_valid() && collector.active_generation()==0,"candidate reset cancellation");
    verify(first_job.weights.get(28)==8'h11 && first_job.parameters.get(191)==15 &&
           first_job.lut.get(3071)==8'h89,"reset destroyed retained immutable snapshots");
    `uvm_info("W2_COUNTS",$sformatf("synthetic_events=%0d csr_requests=%0d visible=%0d completed=%0d accepted=%0d rejected=%0d commits=%0d publishes=%0d matched=%0d actual_first=%0d reset_expected=%0d reset_actual=%0d cancelled_config=%0d cancelled_candidate=%0d negative=%s",
      synthetic_events,collector.requests,collector.responses,collector.handshakes,collector.accepted,
      collector.rejected,collector.commits,collector.publishes,scoreboard.matched,scoreboard.actual_first,
      scoreboard.cancelled_expected,scoreboard.cancelled_actual,collector.cancelled_requests,
      collector.cancelled_candidates,negative),UVM_LOW)
    $display("ABI2_UVM_RESULT suite=w2 checks=%0d observed=%0d pending=%0d",
      checks+collector.checks+scoreboard.checks,synthetic_events,collector.pending_count()+scoreboard.pending_count());
    phase.drop_objection(this);
  endtask
endclass
