`timescale 1ns/1ps
// Local FE job engine. External SRAM service, NOT AXI. Banks 0/1 complex,
// 2 power, 3 Mel use 64-bit word addresses; bank 4 uses INT8 byte addresses.
module kws_fe_local_top #(parameter bit SHARE_MUL=1, parameter bit STREAM_PCM=0)(
  input logic clk_i,rst_ni,flush_i,abort_i,
  input logic cfg_valid_i,output logic cfg_ready_o,input logic [2:0] cfg_index_i,
  input logic [127:0] cfg_data_i,output logic cfg_error_o,
  input logic pcm_valid_i,output logic pcm_ready_o,input logic [13:0] pcm_addr_i,input logic [15:0] pcm_data_i,
  output logic pcm_error_o,pcm_complete_o,
  input logic cmd_valid_i,output logic cmd_ready_o,input logic [15:0] epoch_i,
  input logic [3:0] descriptor_count_i,input logic [7:0] frame_count_i,
  input logic [31:0] multiplier_i,input logic [5:0] shift_i,
  output logic busy_o,done_valid_o,input logic done_ready_i,output logic [1:0] status_o,
  output logic [15:0] epoch_o,output logic [8:0] retired_o,output logic feature_valid_o,
  output logic mem_req_valid_o,input logic mem_req_ready_i,output logic mem_write_o,
  output logic [2:0] mem_bank_o,output logic [11:0] mem_addr_o,output logic [63:0] mem_wdata_o,
  output logic [47:0] mem_tag_o,input logic mem_rsp_valid_i,output logic mem_rsp_ready_o,
  input logic [63:0] mem_rdata_i,input logic [47:0] mem_tag_i,input logic mem_error_i,
  input logic stream_begin_valid_i,output logic stream_begin_ready_o,
  input logic [15:0] stream_begin_epoch_i,input logic stream_discard_i,
  output logic [10:0] pcm_raw_free_o,output logic stream_primed_o,stream_service_fault_o
);
  wire clk=clk_i,rst_n=rst_ni,flush=flush_i;
  logic ov,oready,oa,od,odready;logic [2:0] opcode,rop;logic [6:0] frame,rf;
  logic [15:0] re;logic [1:0] rs;
  logic pending_q,sample_pending_q;logic [47:0] pending_tag_q;
  logic feature_valid_q;
  logic [13:0] pcm_count_q;logic store_load_ready,store_load_error,load_legal,preload_error_q;
  logic store_sr,store_sv,store_se;logic [15:0] store_pcm,store_coeff;logic [31:0] store_tag;
  logic resources_ready,stream_ring_fault,stream_begin_fire;
  logic wcmd,wready,wbusy,wdone,wdone_ready;logic [1:0] wstatus;logic [15:0] wepoch;logic [6:0] wframe;
  logic sq,sr,sv,sa,se;logic [13:0] pcm_addr;logic [8:0] coeff_addr;
  logic [15:0] pcm_data,coeff_data;logic [31:0] st,srt;
  logic wq,wr,wv,wa;logic [8:0] waddr;logic [63:0] wdata;logic [31:0] wt;
  logic cmd,cmd_ready,fbusy,done,done_ready,result_bank,fft_bank_q;
  logic [1:0] status;logic [15:0] done_epoch;logic [6:0] done_frame;
  logic fq,fr,fw,fb,fv,fa;logic [8:0] faddr;logic [63:0] fwd;logic [39:0] ft;
  logic pcmd,pready,pbusy,pdone,pdone_ready,pop,pdone_op;
  logic [1:0] pstatus;logic [15:0] pepoch;logic [6:0] pframe;
  logic pq,pr,pw,pv,pa;logic [1:0] pspace;logic [8:0] paddr;
  logic [63:0] pwd;logic [39:0] pt;
  logic lcmd,lready,lbusy,ldone,ldone_ready;
  logic [1:0] lstatus;logic [15:0] lepoch;logic [6:0] lframe;
  logic lq,lr,lw,ls,lv,la;logic [11:0] laddr;logic [7:0] lwd;logic [39:0] lt;
  logic raw_q,raw_ready,raw_rsp,raw_accept,raw_error,selected_done,selected_ready;
  logic [39:0] raw_tag;
  logic [1:0] mul_owner;
  logic [3:0] mul_qv,mul_qr,mul_signed,mul_rv,mul_rr;
  logic [31:0] mul_a[0:3],mul_b[0:3];
  logic [39:0] mul_qtag[0:3],mul_rtag[0:3];
  logic [63:0] mul_product[0:3];
  logic [2:0] mul_pending;
  logic mul_idle,mul_error,mul_drained,operator_abort;
  wire active=rst_ni&&!flush_i;
  // Operator issue is strictly serial. Each multiply beat nevertheless carries
  // its owner because FFT has four products simultaneously in the pipeline.
  always_comb begin
    case(opcode)
      2:mul_owner=1;
      3,4:mul_owner=2;
      5:mul_owner=3;
      default:mul_owner=0;
    endcase
  end
  assign mul_qtag[0][39:32]=0;
  assign mul_qtag[1][39:2]=0;
  assign mul_qtag[2][39:1]=0;
  assign mul_drained=mul_pending==0&&mul_idle;
  // A diagnosed internal ownership violation aborts the current operator;
  // after its responses drain, report status 2 rather than silently retiring.
  // The shared-multiplier diagnostic remains sticky until common reset/flush;
  // only the separate ring diagnostic may be cleared by a new stream begin.
  assign operator_abort=oa||mul_error||stream_ring_fault;
  if(SHARE_MUL) begin:g_shared_mul
    kws_fe_shared_mul service(
      .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),.owner_i(mul_owner),
      .req_valid_i(mul_qv),.req_ready_o(mul_qr),.a_i(mul_a),.b_i(mul_b),
      .signed_i(mul_signed),.tag_i(mul_qtag),.rsp_valid_o(mul_rv),
      .rsp_ready_i(mul_rr),.product_o(mul_product),.tag_o(mul_rtag),
      .pending_o(mul_pending),.idle_o(mul_idle),.protocol_error_o(mul_error));
  end else begin:g_private_mul
    // Explicit tie-offs keep the private-multiplier comparison mode fully
    // driven; client-side external requests/readies are disabled in this mode.
    assign mul_qr=0;assign mul_rv=0;assign mul_pending=0;
    assign mul_idle=1;assign mul_error=0;
    for(genvar g=0;g<4;g++) begin:unused_service
      assign mul_product[g]=0;assign mul_rtag[g]=0;
    end
  end
  // A streaming service diagnostic invalidates both the retained feature bit
  // and the held-success bypass, without rewriting the sequencer's held DONE.
  // The optional diagnostic is tied to zero in the legacy preload mode.
  assign feature_valid_o=active&&!stream_service_fault_o&&(feature_valid_q||(done_valid_o&&status_o==0));
  assign load_legal=pcm_addr_i==0 || (pcm_count_q<16000 && pcm_addr_i==pcm_count_q);
  if(STREAM_PCM) begin:g_stream_pcm
    logic ring_primed,ring_complete,ring_load_error,cmd_used_q;
    logic begin_locked,release_valid;
    // This barrier covers local owners only. The stream transport must also
    // drain its AXI/writeback/result ownership before offering a new begin.
    // locked_i gates generation replacement, never the current PCM service.
    assign begin_locked=busy_o||cmd_valid_i||cfg_valid_i||pending_q||sample_pending_q||
                        !mul_drained||wbusy||fbusy||pbusy||lbusy;
    assign stream_begin_fire=stream_begin_valid_i&&stream_begin_ready_o;
    assign stream_primed_o=ring_primed;
    assign stream_service_fault_o=stream_ring_fault||mul_error;
    assign pcm_complete_o=ring_complete;
    assign pcm_error_o=ring_load_error;
    // primed remains true after close/error so an already offered START may
    // still be accepted and drained. A second START without begin must not
    // reuse a ring containing only the previous job's tail. Keep cmd_ready
    // unchanged: the sequencer accepts that second attempt as BAD_CONFIG.
    assign resources_ready=ring_primed&&!cmd_used_q;
    always_ff @(posedge clk_i or negedge rst_ni) begin
      if(!rst_ni) cmd_used_q<=0;
      else if(flush_i) cmd_used_q<=0;
      else if(stream_begin_fire) cmd_used_q<=0;
      else if(cmd_valid_i&&cmd_ready_o) cmd_used_q<=1;
    end
    // Release only the same positively checked FRAME retirement that the
    // sequencer counts. od includes memory/sample/shared-multiply drainage;
    // oa includes both the current abort and the sequencer's sticky cancel.
    assign release_valid=active&&od&&odready&&opcode==1&&rop==1&&rs==0&&
                         re==epoch_o&&rf==frame&&frame<=100&&!oa&&
                         !stream_discard_i&&!stream_service_fault_o&&!sq&&!sv;
    kws_fe_pcm_ring ring(
      .clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.locked_i(begin_locked),
      .begin_valid_i(stream_begin_valid_i),.begin_ready_o(stream_begin_ready_o),.begin_epoch_i(stream_begin_epoch_i),
      .close_i(abort_i||oa||stream_service_fault_o),.discard_i(stream_discard_i),
      .release_valid_i(release_valid),.release_frame_i(frame),
      .raw_free_o(pcm_raw_free_o),.primed_o(ring_primed),.complete_o(ring_complete),.protocol_error_o(stream_ring_fault),
      .load_valid_i(pcm_valid_i),.load_ready_o(pcm_ready_o),.load_addr_i(pcm_addr_i),.load_data_i(pcm_data_i),.load_error_o(ring_load_error),
      .req_valid_i(sq),.req_ready_o(sr),.pcm_addr_i(pcm_addr),.coeff_addr_i(coeff_addr),.tag_i(st),
      .rsp_valid_o(sv),.rsp_ready_i(sa),.pcm_o(pcm_data),.coeff_o(coeff_data),.error_o(se),.tag_o(srt));
  end else begin:g_preload_pcm
    // Elaboration-time isolation: even X on an unused stream input cannot
    // affect the default preload/count/flush/reuse or operator behavior.
    assign stream_begin_ready_o=0;assign pcm_raw_free_o=0;
    assign stream_primed_o=0;assign stream_service_fault_o=0;
    assign stream_begin_fire=0;assign stream_ring_fault=0;
    assign pcm_complete_o=pcm_count_q==16000;
    assign resources_ready=pcm_complete_o;
    assign pcm_ready_o=active&&!busy_o&&!cmd_valid_i&&store_load_ready;
    assign pcm_error_o=preload_error_q;
    assign sr=store_sr;assign sv=store_sv;assign se=store_se;
    assign pcm_data=store_pcm;assign coeff_data=store_coeff;assign srt=store_tag;
  end
  kws_fe_sequencer seq(.clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),.abort_i(abort_i),
    .cfg_valid_i(cfg_valid_i),.cfg_ready_o(cfg_ready_o),.cfg_index_i(cfg_index_i),.cfg_data_i(cfg_data_i),.cfg_error_o(cfg_error_o),
    .cmd_valid_i(cmd_valid_i),.cmd_ready_o(cmd_ready_o),.epoch_i(epoch_i),.descriptor_count_i(descriptor_count_i),.frame_count_i(frame_count_i),
    .multiplier_i(multiplier_i),.shift_i(shift_i),.resources_ready_i(resources_ready),
    .busy_o(busy_o),.done_valid_o(done_valid_o),.done_ready_i(done_ready_i),.status_o(status_o),.epoch_o(epoch_o),.retired_o(retired_o),
    .op_valid_o(ov),.op_ready_i(oready),.op_abort_o(oa),.opcode_o(opcode),.frame_o(frame),
    .op_done_valid_i(od),.op_done_ready_o(odready),.op_status_i(rs),.op_epoch_i(re),.op_frame_i(rf),.op_opcode_i(rop));
  // Preserve the existing samples hierarchy for default integrations/tests.
  // Its requests are constant-disabled and outputs unobserved in STREAM_PCM,
  // allowing synthesis to remove the unused full-preload RAM in that mode.
  kws_fe_sample_store samples(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.locked_i(!STREAM_PCM&&(busy_o||cmd_valid_i)),
    .load_valid_i(!STREAM_PCM&&pcm_valid_i&&pcm_ready_o&&load_legal),.load_ready_o(store_load_ready),.load_addr_i(pcm_addr_i),.load_data_i(pcm_data_i),.load_error_o(store_load_error),
    .req_valid_i(!STREAM_PCM&&sq),.req_ready_o(store_sr),.pcm_addr_i(pcm_addr),.coeff_addr_i(coeff_addr),.tag_i(st),
    .rsp_valid_o(store_sv),.rsp_ready_i(!STREAM_PCM&&sa),.pcm_o(store_pcm),.coeff_o(store_coeff),.error_o(store_se),.tag_o(store_tag));
  kws_fe_frame_win #(.EXTERNAL_MUL(SHARE_MUL)) window_op(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.abort_i(operator_abort),
    .cmd_valid_i(wcmd),.cmd_ready_o(wready),.epoch_i(epoch_o),.frame_i(frame),.busy_o(wbusy),
    .done_valid_o(wdone),.done_ready_i(wdone_ready),.status_o(wstatus),.epoch_o(wepoch),.frame_o(wframe),
    .sample_req_valid_o(sq),.sample_req_ready_i(sr),.pcm_addr_o(pcm_addr),.coeff_addr_o(coeff_addr),.sample_tag_o(st),
    .sample_rsp_valid_i(sv),.sample_rsp_ready_o(sa),.pcm_i(pcm_data),.coeff_i(coeff_data),.sample_tag_i(srt),.sample_error_i(se),
    .write_req_valid_o(wq),.write_req_ready_i(wr),.write_addr_o(waddr),.write_data_o(wdata),.write_tag_o(wt),
    .write_rsp_valid_i(wv),.write_rsp_ready_o(wa),.write_tag_i(mem_tag_i[31:0]),.write_error_i(raw_error),
    .mul_req_valid_o(mul_qv[0]),.mul_req_ready_i(mul_qr[0]),
    .mul_a_o(mul_a[0]),.mul_b_o(mul_b[0]),.mul_signed_o(mul_signed[0]),.mul_tag_o(mul_qtag[0][31:0]),
    .mul_rsp_valid_i(mul_rv[0]),.mul_rsp_ready_o(mul_rr[0]),.mul_product_i(mul_product[0]),.mul_tag_i(mul_rtag[0][31:0]));
  kws_fe_fft512 #(.EXTERNAL_MUL(SHARE_MUL)) fft(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.abort_i(operator_abort),
    .cmd_valid_i(cmd),.cmd_ready_o(cmd_ready),.epoch_i(epoch_o),.frame_i(frame),.input_bank_i(1'b0),
    .busy_o(fbusy),.done_valid_o(done),.done_ready_i(done_ready),.status_o(status),.epoch_o(done_epoch),.frame_o(done_frame),.result_bank_o(result_bank),
    .mem_req_valid_o(fq),.mem_req_ready_i(fr),.mem_write_o(fw),.mem_bank_o(fb),.mem_addr_o(faddr),.mem_wdata_o(fwd),.mem_tag_o(ft),
    .mem_rsp_valid_i(fv),.mem_rsp_ready_o(fa),.mem_rdata_i(mem_rdata_i),.mem_tag_i(mem_tag_i[39:0]),.mem_error_i(raw_error),
    .mul_req_valid_o(mul_qv[1]),.mul_req_ready_i(mul_qr[1]),
    .mul_a_o(mul_a[1]),.mul_b_o(mul_b[1]),.mul_signed_o(mul_signed[1]),.mul_tag_o(mul_qtag[1][1:0]),
    .mul_rsp_valid_i(mul_rv[1]),.mul_rsp_ready_o(mul_rr[1]),.mul_product_i(mul_product[1]),.mul_tag_i(mul_rtag[1][1:0]));
  assign pop=opcode==4;
  kws_fe_power_mel #(.EXTERNAL_MUL(SHARE_MUL)) energy_op(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.abort_i(operator_abort),
    .cmd_valid_i(pcmd),.cmd_ready_o(pready),.op_i(pop),.epoch_i(epoch_o),.frame_i(frame),
    .busy_o(pbusy),.done_valid_o(pdone),.done_ready_i(pdone_ready),.status_o(pstatus),.epoch_o(pepoch),.frame_o(pframe),.op_o(pdone_op),
    .mem_req_valid_o(pq),.mem_req_ready_i(pr),.mem_write_o(pw),.mem_space_o(pspace),.mem_addr_o(paddr),.mem_wdata_o(pwd),.mem_tag_o(pt),
    .mem_rsp_valid_i(pv),.mem_rsp_ready_o(pa),.mem_rdata_i(mem_rdata_i),.mem_tag_i(mem_tag_i[39:0]),.mem_error_i(raw_error),
    .mul_req_valid_o(mul_qv[2]),.mul_req_ready_i(mul_qr[2]),
    .mul_a_o(mul_a[2]),.mul_b_o(mul_b[2]),.mul_signed_o(mul_signed[2]),.mul_tag_o(mul_qtag[2][0]),
    .mul_rsp_valid_i(mul_rv[2]),.mul_rsp_ready_o(mul_rr[2]),.mul_product_i(mul_product[2]),.mul_tag_i(mul_rtag[2][0]));
  kws_fe_log_frame #(.EXTERNAL_MUL(SHARE_MUL)) log_op(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.abort_i(operator_abort),
    .cmd_valid_i(lcmd),.cmd_ready_o(lready),.epoch_i(epoch_o),.frame_i(frame),
    .busy_o(lbusy),.done_valid_o(ldone),.done_ready_i(ldone_ready),.status_o(lstatus),.epoch_o(lepoch),.frame_o(lframe),
    .mem_req_valid_o(lq),.mem_req_ready_i(lr),.mem_write_o(lw),.mem_space_o(ls),.mem_addr_o(laddr),.mem_wdata_o(lwd),.mem_tag_o(lt),
    .mem_rsp_valid_i(lv),.mem_rsp_ready_o(la),.mem_rdata_i(mem_rdata_i),.mem_tag_i(mem_tag_i[39:0]),.mem_error_i(raw_error),
    .mul_req_valid_o(mul_qv[3]),.mul_req_ready_i(mul_qr[3]),
    .mul_a_o(mul_a[3]),.mul_b_o(mul_b[3]),.mul_signed_o(mul_signed[3]),.mul_tag_o(mul_qtag[3]),
    .mul_rsp_valid_i(mul_rv[3]),.mul_rsp_ready_o(mul_rr[3]),.mul_product_i(mul_product[3]),.mul_tag_i(mul_rtag[3]));
  assign wcmd=ov&&opcode==1;assign cmd=ov&&opcode==2;assign pcmd=ov&&(opcode==3||opcode==4);assign lcmd=ov&&opcode==5;
  assign od=selected_done&&!pending_q&&!sample_pending_q&&mul_drained;
  assign selected_ready=odready&&!pending_q&&!sample_pending_q&&mul_drained;
  assign wdone_ready=selected_ready&&opcode==1;assign done_ready=selected_ready&&opcode==2;
  assign pdone_ready=selected_ready&&(opcode==3||opcode==4);assign ldone_ready=selected_ready&&opcode==5;
  assign raw_ready=active&&!pending_q&&mem_req_ready_i;
  assign raw_rsp=active&&pending_q&&mem_rsp_valid_i;
  assign raw_error=mem_error_i || mem_tag_i!=pending_tag_q;
  assign wr=raw_ready&&opcode==1;assign fr=raw_ready&&opcode==2;assign pr=raw_ready&&(opcode==3||opcode==4);assign lr=raw_ready&&opcode==5;
  assign wv=raw_rsp&&opcode==1;assign fv=raw_rsp&&opcode==2;assign pv=raw_rsp&&(opcode==3||opcode==4);assign lv=raw_rsp&&opcode==5;
  assign mem_req_valid_o=active&&!pending_q&&raw_q;
  assign mem_rsp_ready_o=active&&pending_q&&raw_accept;
  assign mem_tag_o={5'b0,opcode,raw_tag};
  always_comb begin
    oready=0;selected_done=0;rs=0;re=0;rf=0;rop=0;
    raw_q=0;raw_accept=0;mem_write_o=0;mem_bank_o=0;mem_addr_o=0;mem_wdata_o=0;raw_tag=0;
    case(opcode)
      1: begin
        oready=wready;selected_done=wdone;rs=wstatus;re=wepoch;rf=wframe;rop=1;
        raw_q=wq;raw_accept=wa;mem_write_o=1;mem_bank_o=0;mem_addr_o={3'b0,waddr};mem_wdata_o=wdata;raw_tag={8'b0,wt};
      end
      2: begin
        oready=cmd_ready;selected_done=done;rs=status;re=done_epoch;rf=done_frame;rop=2;
        raw_q=fq;raw_accept=fa;mem_write_o=fw;mem_bank_o={2'b0,fb};mem_addr_o={3'b0,faddr};mem_wdata_o=fwd;raw_tag=ft;
      end
      3,4: begin
        oready=pready;selected_done=pdone;rs=pstatus;re=pepoch;rf=pframe;rop=pdone_op?3'd4:3'd3;
        raw_q=pq;raw_accept=pa;mem_write_o=pw;mem_bank_o=pspace==0?{2'b0,fft_bank_q}:({1'b0,pspace}+3'd1);
        mem_addr_o={3'b0,paddr};mem_wdata_o=pwd;raw_tag=pt;
      end
      5: begin
        oready=lready;selected_done=ldone;rs=lstatus;re=lepoch;rf=lframe;rop=5;
        raw_q=lq;raw_accept=la;mem_write_o=lw;mem_bank_o=ls?3'd4:3'd3;mem_addr_o=laddr;mem_wdata_o={56'b0,lwd};raw_tag=lt;
      end
      default: begin end
    endcase
    if(mul_error||stream_ring_fault) rs=2;
  end
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin pending_q<=0;sample_pending_q<=0;pcm_count_q<=0;preload_error_q<=0;feature_valid_q<=0;fft_bank_q<=0;end
    else if(flush_i) begin pending_q<=0;sample_pending_q<=0;preload_error_q<=0;feature_valid_q<=0;fft_bank_q<=0;end
    else begin
      preload_error_q<=0;
      if(!STREAM_PCM&&pcm_valid_i&&pcm_ready_o) begin
        if(!load_legal) preload_error_q<=1;
        else pcm_count_q<=pcm_addr_i==0?14'd1:pcm_count_q+14'd1;
      end
      if(mem_req_valid_o&&mem_req_ready_i) begin pending_q<=1;pending_tag_q<=mem_tag_o;end
      if(mem_rsp_valid_i&&mem_rsp_ready_o) pending_q<=0;
      if(sq&&sr) sample_pending_q<=1;
      if(sv&&sa) sample_pending_q<=0;
      if(done&&done_ready&&status==0) fft_bank_q<=result_bank;
      if(stream_begin_fire||stream_service_fault_o||(cmd_valid_i&&cmd_ready_o)||
         (cfg_valid_i&&cfg_ready_o)||(pcm_valid_i&&pcm_ready_o&&(STREAM_PCM||load_legal))) feature_valid_q<=0;
      else if(done_valid_o&&status_o==0) feature_valid_q<=1;
    end
  end
endmodule
