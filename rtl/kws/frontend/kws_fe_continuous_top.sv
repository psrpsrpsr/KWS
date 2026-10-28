`timescale 1ns/1ps
// Continuous same-clock PCM16 -> five 64-bit beats per 40-band A8 frame.
// Uses the unchanged fixed-profile arithmetic leaves with one local frame tag.
// External frame/session identities remain owned until all five beats retire.
module kws_fe_continuous_top (
  input logic clk_i, rst_ni, flush_i,
  input logic begin_valid_i, output logic begin_ready_o,
  input logic [31:0] session_id_i,
  input logic pcm_valid_i, output logic pcm_ready_o, input logic [15:0] pcm_i,
  input logic stop_valid_i, output logic stop_ready_o,
  input logic abort_valid_i, output logic abort_ready_o,
  output logic busy_o,
  output logic feature_valid_o, input logic feature_ready_i,
  output logic [63:0] feature_data_o, output logic [2:0] feature_beat_o,
  output logic feature_last_o,
  output logic [31:0] feature_frame_id_o, feature_session_id_o,
  output logic done_valid_o, input logic done_ready_i,
  output logic [1:0] done_status_o,
  output logic [31:0] done_session_id_o, frames_emitted_o,
  output logic [10:0] pcm_level_o
);
  typedef enum logic [2:0] {IDLE, WAIT_FRAME, OP_ISSUE, OP_WAIT, OUTPUT_FRAME, RESULT} state_t;
  state_t state_q;
  logic [31:0] session_q, frame_q, emitted_q;
  logic [39:0] center_q;
  logic [2:0] opcode_q, beat_q;
  logic stop_q, abort_q;
  logic [1:0] status_q;
  logic [319:0] feature_buffer_q;
  wire active=rst_ni && !flush_i;
  wire begin_fire=begin_valid_i && begin_ready_o;
  wire stop_fire=stop_valid_i && stop_ready_o;
  wire abort_fire=abort_valid_i && abort_ready_o;
  wire local_flush=flush_i || begin_fire;
  logic ring_ready, ring_fault, mul_fault, mul_idle;
  logic [2:0] mul_pending;
  logic [39:0] loaded_end, retain_floor, required_end, release_floor;
  logic release_pcm;
  logic sq,sr,sv,sa,se;logic [39:0] sample_addr;logic [8:0] coeff_addr;
  logic [15:0] sample_pcm,sample_coeff;logic [31:0] sample_tag,sample_rtag;
  logic wcmd,wready,wbusy,wdone,wdone_ready;
  logic [1:0] wstatus;logic [15:0] wepoch;logic [31:0] wframe;
  logic wq,wr,wv,wa;logic [8:0] waddr;logic [63:0] wdata;logic [31:0] wtag;
  logic fcmd,fready,fbusy,fdone,fdone_ready,fbank;
  logic [1:0] fstatus;logic [15:0] fepoch;logic [6:0] fframe;
  logic fq,fr,fw,fb,fv,fa;logic [8:0] faddr;logic [63:0] fdata;logic [39:0] ftag;
  logic pcmd,pready,pbusy,pdone,pdone_ready,pdone_op;
  logic [1:0] pstatus;logic [15:0] pepoch;logic [6:0] pframe;
  logic pq,pr,pw,pv,pa;logic [1:0] pspace;logic [8:0] paddr;
  logic [63:0] pdata;logic [39:0] ptag;
  logic lcmd,lready,lbusy,ldone,ldone_ready;
  logic [1:0] lstatus;logic [15:0] lepoch;logic [6:0] lframe;
  logic lq,lr,lw,ls,lv,la;logic [11:0] laddr;logic [7:0] ldata;logic [39:0] ltag;
  logic [1:0] mul_owner;
  logic [3:0] mul_qv,mul_qr,mul_signed,mul_rv,mul_rr;
  logic [31:0] mul_a[0:3],mul_b[0:3];
  logic [39:0] mul_qtag[0:3],mul_rtag[0:3];
  logic [63:0] mul_product[0:3];
  logic raw_q,raw_write,raw_feature,raw_accept,raw_ready,raw_rsp,raw_error;
  logic [11:0] raw_addr,physical_addr;
  logic [63:0] raw_data,mem_rdata;
  logic [39:0] raw_tag,mem_rtag,pending_tag_q;
  logic selected_ready,selected_done,selected_identity;
  logic [1:0] selected_status;
  logic pending_q,pending_feature_q;
  logic scratch_ready,scratch_valid,scratch_error;
  logic [63:0] scratch_data;logic [39:0] scratch_tag;
  logic feature_ack_q,feature_error_q;logic [39:0] feature_tag_q;
  wire fault=ring_fault || mul_fault;
  wire cancel=abort_q || abort_fire || fault;
  wire owners_drained=!pending_q && !sv && !sq && mul_idle && mul_pending==0;
  wire op_retire=active && state_q==OP_WAIT && selected_done && owners_drained;
  wire mem_fire=raw_q && raw_ready;

  assign begin_ready_o=active && state_q==IDLE;
  assign busy_o=state_q!=IDLE;
  assign stop_ready_o=active && state_q!=IDLE && state_q!=RESULT && !stop_q && !abort_q;
  assign abort_ready_o=active && state_q!=IDLE && state_q!=RESULT && !abort_q;
  // STOP/ABORT own this edge: no simultaneous sample is silently included.
  assign pcm_ready_o=active && state_q!=IDLE && state_q!=RESULT && !stop_q && !abort_q &&
                     !stop_valid_i && !abort_valid_i && !fault && ring_ready;
  assign required_end=frame_q==0 ? 40'd257 : center_q+40'd224;
  assign release_floor=frame_q==0 ? 40'd0 : center_q-40'd96;
  assign release_pcm=op_retire && opcode_q==1 && selected_status==0 && selected_identity && !cancel;
  assign feature_valid_o=active && state_q==OUTPUT_FRAME;
  assign feature_data_o=feature_buffer_q[64*beat_q+:64];
  assign feature_beat_o=beat_q;
  assign feature_last_o=beat_q==4;
  assign feature_frame_id_o=frame_q;
  assign feature_session_id_o=session_q;
  assign done_valid_o=active && state_q==RESULT;
  assign done_status_o=status_q;
  assign done_session_id_o=session_q;
  assign frames_emitted_o=emitted_q;

  kws_fe_continuous_pcm_ring pcm_ring(
    .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(flush_i),.begin_i(begin_fire),.epoch_i(session_id_i[15:0]),
    .pcm_valid_i(pcm_valid_i && pcm_ready_o),.pcm_ready_o(ring_ready),.pcm_i(pcm_i),
    .release_i(release_pcm),.release_floor_i(release_floor),
    .loaded_end_o(loaded_end),.retain_floor_o(retain_floor),.level_o(pcm_level_o),.fault_o(ring_fault),
    .req_valid_i(sq),.req_ready_o(sr),.addr_i(sample_addr),.coeff_addr_i(coeff_addr),.tag_i(sample_tag),
    .rsp_valid_o(sv),.rsp_ready_i(sa),.pcm_o(sample_pcm),.coeff_o(sample_coeff),.tag_o(sample_rtag),.error_o(se));
  always_comb begin
    case(opcode_q)
      2:mul_owner=1;
      3,4:mul_owner=2;
      5:mul_owner=3;
      default:mul_owner=0;
    endcase
  end
  assign mul_qtag[0][39:32]=0;
  assign mul_qtag[1][39:2]=0;
  assign mul_qtag[2][39:1]=0;
  kws_fe_shared_mul shared_mul(
    .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(local_flush),.owner_i(mul_owner),
    .req_valid_i(mul_qv),.req_ready_o(mul_qr),.a_i(mul_a),.b_i(mul_b),.signed_i(mul_signed),.tag_i(mul_qtag),
    .rsp_valid_o(mul_rv),.rsp_ready_i(mul_rr),.product_o(mul_product),.tag_o(mul_rtag),
    .pending_o(mul_pending),.idle_o(mul_idle),.protocol_error_o(mul_fault));
  assign wcmd=active && state_q==OP_ISSUE && opcode_q==1;
  assign fcmd=active && state_q==OP_ISSUE && opcode_q==2;
  assign pcmd=active && state_q==OP_ISSUE && (opcode_q==3 || opcode_q==4);
  assign lcmd=active && state_q==OP_ISSUE && opcode_q==5;
  assign wdone_ready=active && state_q==OP_WAIT && opcode_q==1 && owners_drained;
  assign fdone_ready=active && state_q==OP_WAIT && opcode_q==2 && owners_drained;
  assign pdone_ready=active && state_q==OP_WAIT && (opcode_q==3 || opcode_q==4) && owners_drained;
  assign ldone_ready=active && state_q==OP_WAIT && opcode_q==5 && owners_drained;

  kws_fe_continuous_frame_win window_op(
    .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(local_flush),.abort_i(cancel),
    .cmd_valid_i(wcmd),.cmd_ready_o(wready),.epoch_i(session_q[15:0]),.frame_i(frame_q),.center_i(center_q),
    .busy_o(wbusy),.done_valid_o(wdone),.done_ready_i(wdone_ready),.status_o(wstatus),.epoch_o(wepoch),.frame_o(wframe),
    .sample_req_valid_o(sq),.sample_req_ready_i(sr),.pcm_addr_o(sample_addr),.coeff_addr_o(coeff_addr),.sample_tag_o(sample_tag),
    .sample_rsp_valid_i(sv),.sample_rsp_ready_o(sa),.pcm_i(sample_pcm),.coeff_i(sample_coeff),.sample_tag_i(sample_rtag),.sample_error_i(se),
    .write_req_valid_o(wq),.write_req_ready_i(wr),.write_addr_o(waddr),.write_data_o(wdata),.write_tag_o(wtag),
    .write_rsp_valid_i(wv),.write_rsp_ready_o(wa),.write_tag_i(mem_rtag[31:0]),.write_error_i(raw_error),
    .mul_req_valid_o(mul_qv[0]),.mul_req_ready_i(mul_qr[0]),.mul_a_o(mul_a[0]),.mul_b_o(mul_b[0]),
    .mul_signed_o(mul_signed[0]),.mul_tag_o(mul_qtag[0][31:0]),
    .mul_rsp_valid_i(mul_rv[0]),.mul_rsp_ready_o(mul_rr[0]),.mul_product_i(mul_product[0]),.mul_tag_i(mul_rtag[0][31:0]));
  kws_fe_fft512 #(.EXTERNAL_MUL(1'b1)) fft(
    .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(local_flush),.abort_i(cancel),
    .cmd_valid_i(fcmd),.cmd_ready_o(fready),.epoch_i(session_q[15:0]),.frame_i(7'd0),.input_bank_i(1'b0),
    .busy_o(fbusy),.done_valid_o(fdone),.done_ready_i(fdone_ready),.status_o(fstatus),.epoch_o(fepoch),.frame_o(fframe),.result_bank_o(fbank),
    .mem_req_valid_o(fq),.mem_req_ready_i(fr),.mem_write_o(fw),.mem_bank_o(fb),.mem_addr_o(faddr),.mem_wdata_o(fdata),.mem_tag_o(ftag),
    .mem_rsp_valid_i(fv),.mem_rsp_ready_o(fa),.mem_rdata_i(mem_rdata),.mem_tag_i(mem_rtag),.mem_error_i(raw_error),
    .mul_req_valid_o(mul_qv[1]),.mul_req_ready_i(mul_qr[1]),.mul_a_o(mul_a[1]),.mul_b_o(mul_b[1]),
    .mul_signed_o(mul_signed[1]),.mul_tag_o(mul_qtag[1][1:0]),
    .mul_rsp_valid_i(mul_rv[1]),.mul_rsp_ready_o(mul_rr[1]),.mul_product_i(mul_product[1]),.mul_tag_i(mul_rtag[1][1:0]));
  kws_fe_power_mel #(.EXTERNAL_MUL(1'b1)) power_mel(
    .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(local_flush),.abort_i(cancel),
    .cmd_valid_i(pcmd),.cmd_ready_o(pready),.op_i(opcode_q==4),.epoch_i(session_q[15:0]),.frame_i(7'd0),
    .busy_o(pbusy),.done_valid_o(pdone),.done_ready_i(pdone_ready),.status_o(pstatus),.epoch_o(pepoch),.frame_o(pframe),.op_o(pdone_op),
    .mem_req_valid_o(pq),.mem_req_ready_i(pr),.mem_write_o(pw),.mem_space_o(pspace),.mem_addr_o(paddr),.mem_wdata_o(pdata),.mem_tag_o(ptag),
    .mem_rsp_valid_i(pv),.mem_rsp_ready_o(pa),.mem_rdata_i(mem_rdata),.mem_tag_i(mem_rtag),.mem_error_i(raw_error),
    .mul_req_valid_o(mul_qv[2]),.mul_req_ready_i(mul_qr[2]),.mul_a_o(mul_a[2]),.mul_b_o(mul_b[2]),
    .mul_signed_o(mul_signed[2]),.mul_tag_o(mul_qtag[2][0]),
    .mul_rsp_valid_i(mul_rv[2]),.mul_rsp_ready_o(mul_rr[2]),.mul_product_i(mul_product[2]),.mul_tag_i(mul_rtag[2][0]));
  kws_fe_log_frame #(.EXTERNAL_MUL(1'b1)) log_op(
    .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(local_flush),.abort_i(cancel),
    .cmd_valid_i(lcmd),.cmd_ready_o(lready),.epoch_i(session_q[15:0]),.frame_i(7'd0),
    .busy_o(lbusy),.done_valid_o(ldone),.done_ready_i(ldone_ready),.status_o(lstatus),.epoch_o(lepoch),.frame_o(lframe),
    .mem_req_valid_o(lq),.mem_req_ready_i(lr),.mem_write_o(lw),.mem_space_o(ls),.mem_addr_o(laddr),.mem_wdata_o(ldata),.mem_tag_o(ltag),
    .mem_rsp_valid_i(lv),.mem_rsp_ready_o(la),.mem_rdata_i(mem_rdata),.mem_tag_i(mem_rtag),.mem_error_i(raw_error),
    .mul_req_valid_o(mul_qv[3]),.mul_req_ready_i(mul_qr[3]),.mul_a_o(mul_a[3]),.mul_b_o(mul_b[3]),
    .mul_signed_o(mul_signed[3]),.mul_tag_o(mul_qtag[3]),
    .mul_rsp_valid_i(mul_rv[3]),.mul_rsp_ready_o(mul_rr[3]),.mul_product_i(mul_product[3]),.mul_tag_i(mul_rtag[3]));

  // Strict serial operator ownership: every accepted memory request captures
  // its destination and tag, and no operator changes before the response drains.
  always_comb begin
    selected_ready=0;selected_done=0;selected_status=0;selected_identity=0;
    raw_q=0;raw_write=0;raw_feature=0;raw_addr=0;raw_data=0;raw_tag=0;raw_accept=0;
    case(opcode_q)
      1: begin
        selected_ready=wready;selected_done=wdone;selected_status=wstatus;selected_identity=wepoch==session_q[15:0] && wframe==frame_q;
        raw_q=wq;raw_write=1;raw_addr={3'd0,waddr};raw_data=wdata;raw_tag={8'd0,wtag};raw_accept=wa;
      end
      2: begin
        selected_ready=fready;selected_done=fdone;selected_status=fstatus;selected_identity=fepoch==session_q[15:0] && fframe==0;
        raw_q=fq;raw_write=fw;raw_addr={3'd0,faddr};raw_data=fdata;raw_tag=ftag;raw_accept=fa;
      end
      3,4: begin
        selected_ready=pready;selected_done=pdone;selected_status=pstatus;
        selected_identity=pepoch==session_q[15:0] && pframe==0 && pdone_op==(opcode_q==4);
        raw_q=pq;raw_write=pw;raw_addr={3'd0,paddr};raw_data=pdata;raw_tag=ptag;raw_accept=pa;
      end
      5: begin
        selected_ready=lready;selected_done=ldone;selected_status=lstatus;selected_identity=lepoch==session_q[15:0] && lframe==0;
        raw_q=lq;raw_write=lw;raw_feature=lw;raw_addr=laddr;raw_data={56'd0,ldata};raw_tag=ltag;raw_accept=la;
      end
      default: begin end
    endcase
  end
  // In-place proof is the same as the existing single-scratch mapping: FFT
  // reads both operands before either write; butterflies in one stage are
  // disjoint. POWER reads a complex bin then overwrites that bin. MEL consumes
  // all power reads before writing its 40 outputs. LOG then reads those outputs.
  // FRAME overwrites all 512 words before the next FFT, also after cancellation.
  assign physical_addr=((opcode_q==3 && raw_addr>=257) ||
                        (opcode_q==4 && ((pspace==2 && raw_addr>=40) || (pspace!=2 && raw_addr>=257))) ||
                        (opcode_q==5 && raw_addr>=40)) ? 12'd512 : raw_addr;
  assign raw_ready=active && !pending_q && (raw_feature ? !feature_ack_q : scratch_ready);
  assign raw_rsp=active && pending_q && (pending_feature_q ? feature_ack_q : scratch_valid);
  assign mem_rdata=pending_feature_q ? 64'd0 : scratch_data;
  assign mem_rtag=pending_feature_q ? feature_tag_q : scratch_tag;
  assign raw_error=(pending_feature_q ? feature_error_q : scratch_error) || mem_rtag!=pending_tag_q;
  assign wr=raw_ready && opcode_q==1;assign wv=raw_rsp && opcode_q==1;
  assign fr=raw_ready && opcode_q==2;assign fv=raw_rsp && opcode_q==2;
  assign pr=raw_ready && (opcode_q==3 || opcode_q==4);assign pv=raw_rsp && (opcode_q==3 || opcode_q==4);
  assign lr=raw_ready && opcode_q==5;assign lv=raw_rsp && opcode_q==5;
  kws_fe_sram_sp #(.ADDR_W(12),.DEPTH(512),.TAG_W(40)) scratch(
    .clk_i(clk_i),.rst_ni(rst_ni),.flush_i(local_flush),
    .req_valid_i(active && raw_q && !pending_q && !raw_feature),.req_ready_o(scratch_ready),
    .write_i(raw_write),.addr_i(physical_addr),.wdata_i(raw_data),.tag_i(raw_tag),
    .rsp_valid_o(scratch_valid),.rsp_ready_i(pending_q && !pending_feature_q && raw_accept),
    .rdata_o(scratch_data),.error_o(scratch_error),.tag_o(scratch_tag));
  // Unreset payload, exactly 40 acknowledged byte writes before publication.
  always_ff @(posedge clk_i) begin
    if(mem_fire && raw_feature && raw_addr<40)
      feature_buffer_q[8*raw_addr+:8]<=raw_data[7:0];
  end
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin pending_q<=0;pending_feature_q<=0;pending_tag_q<=0;feature_ack_q<=0;feature_error_q<=0;feature_tag_q<=0;end
    else if(local_flush) begin pending_q<=0;feature_ack_q<=0;feature_error_q<=0;end
    else begin
      if(raw_rsp && raw_accept) begin pending_q<=0;if(pending_feature_q) feature_ack_q<=0;end
      if(mem_fire) begin
        pending_q<=1;pending_feature_q<=raw_feature;pending_tag_q<=raw_tag;
        if(raw_feature) begin feature_ack_q<=1;feature_error_q<=raw_addr>=40;feature_tag_q<=raw_tag;end
      end
    end
  end
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin
      state_q<=IDLE;session_q<=0;frame_q<=0;center_q<=0;emitted_q<=0;
      opcode_q<=0;beat_q<=0;stop_q<=0;abort_q<=0;status_q<=0;
    end else if(flush_i) begin state_q<=IDLE;stop_q<=0;abort_q<=0;opcode_q<=0;status_q<=0;end
    else begin
      if(stop_fire) stop_q<=1;
      if(abort_fire) abort_q<=1;
      case(state_q)
        IDLE: if(begin_fire) begin
          session_q<=session_id_i;frame_q<=0;center_q<=0;emitted_q<=0;
          opcode_q<=0;beat_q<=0;stop_q<=0;abort_q<=0;status_q<=0;state_q<=WAIT_FRAME;
        end
        WAIT_FRAME: begin
          if(cancel) begin status_q<=fault ? 2'd2 : 2'd1;state_q<=RESULT;end
          else if(frame_q==32'hffffffff) begin status_q<=2;state_q<=RESULT;end
          else if(loaded_end>=required_end) begin opcode_q<=1;state_q<=OP_ISSUE;end
          else if(stop_q || stop_fire) begin status_q<=0;state_q<=RESULT;end
        end
        // Once a command is displayed, even ABORT must let the leaf accept it.
        OP_ISSUE: if(selected_ready) state_q<=OP_WAIT;
        OP_WAIT: if(op_retire) begin
          if(fault || !selected_identity || selected_status>=2) begin status_q<=2;state_q<=RESULT;end
          else if(abort_q || abort_fire || selected_status==1) begin status_q<=1;state_q<=RESULT;end
          else if(opcode_q==5) begin beat_q<=0;state_q<=OUTPUT_FRAME;end
          else begin opcode_q<=opcode_q+3'd1;state_q<=OP_ISSUE;end
        end
        OUTPUT_FRAME: if(feature_ready_i) begin
          if(beat_q==4) begin
            emitted_q<=emitted_q+32'd1;
            if(cancel) begin status_q<=fault ? 2'd2 : 2'd1;state_q<=RESULT;end
            else begin frame_q<=frame_q+32'd1;center_q<=center_q+40'd160;state_q<=WAIT_FRAME;end
          end else beat_q<=beat_q+3'd1;
        end
        RESULT: if(done_ready_i) state_q<=IDLE;
        default: begin status_q<=2;state_q<=RESULT;end
      endcase
    end
  end
endmodule
