`timescale 1ns/1ps
// Fast CSR lifecycle verification with explicitly mocked FE handshake endpoints.
// Numerical/AXI datapaths are verified separately by transport and chain suites.
module kws_fe_csr_tb;
  logic clk=0;bit clock_run=1;always #5 if(clock_run) clk=~clk;
  logic rst_n=0,flush=0,qv=0,qr,qw=0,rv,rr=0,re;
  logic [11:0] qa=0;logic [31:0] qd=0,rd;logic [3:0] qs=0;
  logic cv,cr=0,ce=0,jv,jr=1,ab,fb=0,manual_done=0,dr,fv=0,ao=0,poison=0,irq,busy,valid,init_done;
  logic [2:0] ci;logic [127:0] cd,program_mem[0:4];
  logic [63:0] pcm,features,error_addr=0,expected_pcm,expected_features;
  logic [15:0] epoch,done_epoch=0,expected_epoch;
  logic [1:0] status=0;logic [7:0] detail=0;
  bit complete_on_request=0,hold_job=0;integer boot=0,jobs=0,results=0,checks=0,requests=0,seed=1,bad_expect=0,arg_found;
  logic [31:0] expected_word,value;logic [63:0] saved_pcm,saved_features;
  integer bad_abort_oracle=0,abort_vectors=0,abort_states=0,probe_clock_edges=0;
  wire dv=manual_done||(complete_on_request&&qv&&qr);
  kws_fe_csr dut(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),
    .req_valid_i(qv),.req_ready_o(qr),.req_write_i(qw),.req_addr_i(qa),.req_wdata_i(qd),.req_wstrb_i(qs),
    .rsp_valid_o(rv),.rsp_ready_i(rr),.rsp_rdata_o(rd),.rsp_error_o(re),
    .cfg_valid_o(cv),.cfg_ready_i(cr),.cfg_index_o(ci),.cfg_data_o(cd),.cfg_error_i(ce),
    .job_valid_o(jv),.job_ready_i(jr),.pcm_base_o(pcm),.feature_base_o(features),.epoch_o(epoch),.abort_o(ab),
    .fe_busy_i(fb),.done_valid_i(dv),.done_ready_o(dr),.status_i(status),.detail_i(detail),
    .error_address_i(error_addr),.done_epoch_i(done_epoch),.feature_valid_i(fv),.axi_outstanding_i(ao),.poisoned_i(poison),
    .irq_o(irq),.busy_o(busy),.feature_valid_o(valid),.init_done_o(init_done));
  always @(posedge clk) if(rst_n&&!flush) begin
    if(!clock_run) probe_clock_edges++;
    if(cv&&cr) begin
      if(ci!==3'(boot%5)||cd!==program_mem[boot%5]) $fatal(1,"boot descriptor mismatch");
      boot++;
    end
    if(jv&&jr) begin
      if(pcm!==expected_pcm||features!==expected_features||epoch!==expected_epoch) $fatal(1,"START snapshot mismatch");
      jobs++;fb<=1;
    end
    if(dv&&dr) results++;
  end
  function automatic logic four(input integer v);
    case(v) 0:four=1'b0;1:four=1'b1;2:four=1'bx;default:four=1'bz;endcase
  endfunction
  task automatic abort_probe_vector(input string state_name,input integer vector_index);
    logic [31:0] masked;logic legacy_cmd,legacy_ab,shadow;
    begin
      #1;
      masked=0;for(integer b=0;b<4;b++) if(qs[b]) masked[8*b+:8]=qd[8*b+:8];
      // Unchanged generic decoder error_c is the legacy dependency under
      // review. Byte merge and both old expressions are reconstructed here.
      legacy_cmd=(qv&&qr)&&qw&&!dut.error_c&&(qa==12'h904)&&(masked==32'd2);
      legacy_ab=(rst_n&&!flush)&&dut.active_q&&(dut.cancel_q||legacy_cmd);
      if(dut.abort_cmd!==legacy_cmd||ab!==legacy_ab)
        $fatal(1,"CSR ABORT equivalence state=%s vector=%0d cmd=%b/%b abort=%b/%b",state_name,vector_index,dut.abort_cmd,legacy_cmd,ab,legacy_ab);
      shadow=legacy_cmd;
      if(bad_abort_oracle!=0&&state_name=="idle"&&vector_index==0) begin
        if(legacy_cmd!==1'b0) $fatal(1,"CSR ABORT negative anchor not known zero");
        shadow=~legacy_cmd;
        if(dut.abort_cmd!==shadow)
          $fatal(1,"FE_CSR_ABORT_ORACLE_FAIL BAD_ABORT_ORACLE state=idle vector=0 target=abort_cmd");
        $fatal(1,"CSR ABORT negative escaped");
      end
      abort_vectors++;
    end
  endtask
  task automatic abort_probe(input string state_name,input logic expected_active,expected_cancel);
    logic saved_qv,saved_qw,saved_done,saved_poison;logic [11:0] saved_qa;
    logic [31:0] saved_qd;logic [3:0] saved_qs;
    integer initial_vectors,initial_requests,initial_jobs,initial_results,initial_checks,n;
    begin
      @(negedge clk);clock_run=0;
      if(clk!==0||dut.active_q!==expected_active||dut.cancel_q!==expected_cancel||complete_on_request||rv)
        $fatal(1,"CSR ABORT natural-state anchor state=%s",state_name);
      saved_qv=qv;saved_qw=qw;saved_qa=qa;saved_qd=qd;saved_qs=qs;saved_done=manual_done;saved_poison=poison;
      initial_vectors=abort_vectors;initial_requests=requests;initial_jobs=jobs;initial_results=results;initial_checks=checks;n=0;
      // Combinational four-state equivalence class samples, NOT exhaustive
      // input enumeration or a claim that AXI permits unknown wire values.
      // A: all 4^4 valid/write/done/poison classes at a legal ABORT word.
      qa=12'h904;qd=2;qs=15;
      for(integer v=0;v<256;v++) begin
        qv=four(v&3);qw=four((v>>2)&3);manual_done=four((v>>4)&3);poison=four((v>>6)&3);
        abort_probe_vector(state_name,n);n++;
      end
      // B: eight address classes + every address bit X/Z, with four writes.
      qv=1;manual_done=0;poison=0;
      for(integer a=0;a<32;a++) begin
        case(a)
          0:qa=12'h904;1:qa=12'h905;2:qa=12'h900;3:qa=12'h908;
          4:qa=12'h910;5:qa=12'h918;6:qa=12'h980;7:qa=12'hfff;
          default:begin qa=12'h904;qa[(a-8)/2]=((a-8)%2==0)?1'bx:1'bz;end
        endcase
        for(integer w=0;w<4;w++) begin qw=four(w);abort_probe_vector(state_name,n);n++;end
      end
      // C: all 4^4 strobe classes; each higher byte carries illegal bits.
      qa=12'h904;qw=1;qd=32'h01010102;
      for(integer s=0;s<256;s++) begin
        for(integer b=0;b<4;b++) qs[b]=four((s>>(2*b))&3);
        abort_probe_vector(state_name,n);n++;
      end
      // D: selected/unselected/X/Z-select bytes, 0/1/X/Z data, four writes.
      for(integer b=0;b<4;b++) for(integer d=0;d<4;d++)
        for(integer s=0;s<4;s++) for(integer w=0;w<4;w++) begin
          qd=2;qs=1;qs[b]=four(s);qw=four(w);
          case(d) 0:qd[8*b+:8]=0;1:qd[8*b+:8]=1;2:qd[8*b+:8]=8'hxx;3:qd[8*b+:8]=8'hzz;endcase
          abort_probe_vector(state_name,n);n++;
        end
      qv=saved_qv;qw=saved_qw;qa=saved_qa;qd=saved_qd;qs=saved_qs;manual_done=saved_done;poison=saved_poison;
      #1;
      if(n!=896||abort_vectors-initial_vectors!=896||probe_clock_edges||clk!==0||requests!=initial_requests||jobs!=initial_jobs||results!=initial_results||checks!=initial_checks||
         dut.active_q!==expected_active||dut.cancel_q!==expected_cancel)
        $fatal(1,"CSR ABORT probe changed clocked state/counts");
      abort_states++;
      $display("FE_CSR_ABORT_EQ_STATE state=%s vectors=896 legacy_cmd=896 abort_out=896 clock_edges=0 requests_added=0 jobs_added=0 results_added=0",state_name);
      clock_run=1;
    end
  endtask
  task automatic access(input bit write_access,input logic [11:0] addr,input logic [31:0] data,
                        input logic [3:0] strb,input bit error_expected,output logic [31:0] value_out);
    logic [32:0] saved;
    @(negedge clk);qv=1;qw=write_access;qa=addr;qd=data;qs=strb;
    do @(posedge clk);while(!qr);
    @(negedge clk);qv=0;
    if(hold_job) jr=0;
    if(complete_on_request) begin complete_on_request=0;fb=0;end
    if(!rv) $fatal(1,"CSR response missing");
    saved={rd,re};
    repeat(3) begin @(negedge clk);if(!rv||{rd,re}!==saved) $fatal(1,"CSR response unstable");end
    if(re!==error_expected) $fatal(1,"CSR response error addr=%h got=%b expected=%b",addr,re,error_expected);
    value_out=rd;rr=1;@(negedge clk);rr=0;requests++;checks++;
  endtask
  task automatic wr(input logic [11:0] a,input logic [31:0] d,input logic [3:0] s=15,input bit error_expected=0);
    logic [31:0] unused_value;access(1,a,d,s,error_expected,unused_value);
  endtask
  task automatic expect_read(input logic [11:0] a,input logic [31:0] d,input bit error_expected=0);
    logic [31:0] v;access(0,a,0,0,error_expected,v);
    if(!error_expected&&v!==d) $fatal(1,"CSR read mismatch addr=%h got=%h expected=%h",a,v,d);
    checks++;
  endtask
  task automatic idle_ack();
    wr('h904,4);wr('h914,1);expect_read('h908,'h300);
    if(irq||valid||busy||jv) $fatal(1,"idle ACK failed");
  endtask
  task automatic finish(input logic [1:0] s,input logic [7:0] d,input logic [63:0] a,input bit poisoned);
    @(negedge clk);status=s;detail=d;error_addr=a;done_epoch=expected_epoch;
    poison=poisoned;ao=poisoned;fb=poisoned;fv=s==0;manual_done=1;
    @(posedge clk);if(!dr) $fatal(1,"terminal not accepted");
    @(negedge clk);manual_done=0;checks++;
  endtask
  initial begin
    arg_found=$value$plusargs("SEED=%d",seed);
    arg_found=$value$plusargs("BAD_EXPECT=%d",bad_expect);
    arg_found=$value$plusargs("BAD_ABORT_ORACLE=%d",bad_abort_oracle);
    if(bad_abort_oracle<0||bad_abort_oracle>1||(bad_expect!=0&&bad_abort_oracle!=0)) $fatal(1,"CSR invalid negative selection");
    $readmemh("fe_program.mem",program_mem);
    repeat(4) @(negedge clk);rst_n=1;
    expect_read('h900,32'h10000^(bad_expect?32'd1:32'd0));
    if(!cv||ci!=0||!busy||init_done) $fatal(1,"boot stalled state");
    wr('h904,1,15,1);
    cr=1;wait(init_done);@(negedge clk);cr=0;
    if(boot!=5) $fatal(1,"boot count");
    abort_probe("idle",0,0);
    expect_read('h908,'h300);
    expect_read('h938,1233805362);expect_read('h93c,47);expect_read('h940,101);
    expect_read('h944,32000);expect_read('h948,4040);expect_read('h94c,5);expect_read('h950,'h4b574645);
    for(integer i=0;i<5;i++) for(integer w=0;w<4;w++) expect_read(12'('h980+16*i+4*w),program_mem[i][w*32+:32]);
    // Unknown, unaligned, read-only and multi-command writes fail atomically.
    expect_read('h954,0,1);expect_read('h919,0,1);wr('h918,123,15);wr('h919,0,15,1);
    expect_read('h918,123);wr('h900,0,0,1);wr('h980,0,15,1);wr('h904,3,15,1);
    wr('h904,5,15,1);wr('h904,8,15,1);wr('h910,2,15,1);wr('h914,2,15,1);wr('h928,'h10000,15,1);
    expected_word=123;
    for(integer s=0;s<16;s++) begin
      value=32'hcafeba00^32'(s*17+seed);
      for(integer k=0;k<4;k++) if((s>>k)&1) expected_word[k*8+:8]=value[k*8+:8];
      wr('h918,value,4'(s));expect_read('h918,expected_word);
    end
    expected_pcm=64'h100000ff8;expected_features=64'h100010ff8;expected_epoch=16'h1234;
    wr('h918,expected_pcm[31:0]);wr('h91c,expected_pcm[63:32]);wr('h920,expected_features[31:0]);
    wr('h924,expected_features[63:32]);wr('h928,{16'd0,expected_epoch});wr('h910,1);
    jr=0;wr('h904,1,15,1);jr=1;
    // Accept START, then delay the FE job handshake; snapshot/VALID must hold.
    hold_job=1;wr('h904,1);hold_job=0;
    abort_probe("active",1,0);
    saved_pcm=pcm;saved_features=features;
    repeat(5) begin @(negedge clk);if(!jv||!busy||pcm!==saved_pcm||features!==saved_features||epoch!==expected_epoch) $fatal(1,"pending START unstable");end
    wr('h904,1,15,1);wr('h904,4,15,1);wr('h918,0,15,1);wr('h928,0,15,1);
    wr('h918,'hffffffff,0);expect_read('h918,expected_pcm[31:0]);
    wr('h904,2,0);if(ab) $fatal(1,"WSTRB0 caused abort");
    wr('h904,2);if(!ab) $fatal(1,"pending abort lost");
    abort_probe("canceled",1,1);
    jr=1;@(negedge clk);if(jv||!ab||jobs!=1) $fatal(1,"pending job release");
    finish(1,0,0,0);expect_read('h908,'h10a);expect_read('h92c,'h1234);
    if(!irq||ab||valid) $fatal(1,"abort completion");
    wr('h904,2,15,1);wr('h918,0,15,1);wr('h910,0);if(irq) $fatal(1,"IRQ mask");
    expect_read('h914,1);wr('h910,1);if(!irq) $fatal(1,"IRQ retention");
    wr('h904,4);if(!irq) $fatal(1,"CLEAR acknowledged IRQ");
    wr('h904,1,15,1);wr('h914,1);expect_read('h908,'h300);
    // Terminal error while poisoned: result acknowledgement does not free AXI.
    wr('h904,1);finish(2,'h12,expected_pcm,1);
    expect_read('h908,'h167);expect_read('h90c,'h1202);expect_read('h930,expected_pcm[31:0]);expect_read('h934,1);
    wr('h914,1);if(irq) $fatal(1,"poison IRQ acknowledge");
    wr('h904,1,15,1);wr('h904,2,15,1);wr('h904,4,15,1);
    // Stray/duplicate FE terminal cannot overwrite a first result.
    @(negedge clk);manual_done=1;status=0;detail='hff;error_addr=0;done_epoch=0;
    repeat(3) begin @(negedge clk);if(dr||irq) $fatal(1,"duplicate completion accepted");end
    manual_done=0;expect_read('h90c,'h1202);expect_read('h92c,'h1234);
    poison=0;ao=0;fb=0;expect_read('h908,'h106);idle_ack();
    // Completion has priority over W1C arriving at exactly the same edge.
    wr('h904,1);status=0;detail=0;error_addr=0;done_epoch=expected_epoch;fv=1;
    complete_on_request=1;wr('h914,1);expect_read('h908,'h112);if(!irq||!valid) $fatal(1,"completion lost to W1C");
    idle_ack();
    // Software observes a terminal before trying late abort: reject it.
    wr('h904,1);finish(0,0,0,0);wr('h904,2,15,1);expect_read('h908,'h112);idle_ack();
    // An already-published same-edge terminal rejects late abort; error survives.
    wr('h904,1);status=2;detail='h13;error_addr=expected_pcm;done_epoch=expected_epoch;fv=0;
    complete_on_request=1;wr('h904,2,15,1);expect_read('h90c,'h1302);idle_ack();
    // Common flush clears results/transactions, preserves staging and IRQ mask.
    wr('h904,1);@(negedge clk);flush=1;fb=0;manual_done=0;fv=0;
    @(negedge clk);flush=0;cr=1;wait(init_done);@(negedge clk);cr=0;
    expect_read('h918,expected_pcm[31:0]);expect_read('h910,1);expect_read('h908,'h300);
    if(irq||ab||valid||rv||jobs!=6||results!=5) $fatal(1,"flush conservation");
    // Registered init-error is sticky and prevents START until reset/flush.
    @(negedge clk);flush=1;@(negedge clk);flush=0;ce=1;
    @(negedge clk);ce=0;wr('h904,1,15,1);
    access(0,'h908,0,0,0,value);if(!value[7]||value[8]||!busy) $fatal(1,"init error not locked");
    @(negedge clk);rst_n=0;fb=0;
    repeat(3) @(negedge clk);rst_n=1;cr=1;wait(init_done);@(negedge clk);cr=0;
    expect_read('h918,0);expect_read('h910,0);expect_read('h908,'h300);
    if(boot!=15||jobs!=6||results!=5||checks<140||requests<100||rv||jv||busy||irq) $fatal(1,"CSR final conservation");
    if(abort_states!=3||abort_vectors!=2688||probe_clock_edges) $fatal(1,"CSR ABORT probe incomplete");
    $display("FE_CSR_ABORT_EQ states=3 vectors=2688 legacy_cmd=2688 abort_out=2688 clock_edges=0 requests_added=0 jobs_added=0 results_added=0 scope=combinational_4state_classes pending=0");
    $display("FE_CSR_PASS checks=%0d requests=%0d boot=15 jobs=6 results=5 flush_cancel=1 pending=0",checks,requests);
    $finish;
  end
  initial begin repeat(20000) @(posedge clk);$fatal(1,"CSR TB timeout");end
endmodule

