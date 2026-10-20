`timescale 1ns/1ps
// Optional ring-backed FE transport. The default kws_fe_axi_job is unchanged.
// DMA, core-command ownership, and result acknowledgement are independent.
// A core terminal is the local_top aggregate terminal: all sample, memory and
// multiply owners have drained before that terminal may be presented.
// No watchdog. Common reset/flush must also reset the external AXI fabric.
module kws_fe_axi_stream_job(
  input logic clk_i,rst_ni,flush_i,abort_i,invalidate_i,
  input logic job_valid_i,output logic job_ready_o,input logic preflight_ok_i,
  input logic [63:0] pcm_base_i,feature_base_i,input logic [15:0] epoch_i,
  output logic busy_o,done_valid_o,input logic done_ready_i,
  output logic [1:0] status_o,output logic [7:0] detail_o,
  output logic [63:0] error_address_o,output logic [15:0] epoch_o,
  output logic feature_valid_o,axi_outstanding_o,poisoned_o,
  output logic pcm_valid_o,input logic pcm_ready_i,
  output logic [13:0] pcm_addr_o,output logic [15:0] pcm_data_o,
  output logic core_valid_o,input logic core_ready_i,output logic core_abort_o,
  input logic core_done_i,output logic core_done_ready_o,
  input logic [1:0] core_status_i,input logic [15:0] core_epoch_i,
  input logic [8:0] core_retired_i,input logic core_feature_valid_i,
  output logic feature_req_o,input logic feature_ready_i,output logic [11:0] feature_addr_o,
  input logic feature_rsp_i,output logic feature_rsp_ready_o,input logic [7:0] feature_data_i,
  input logic feature_error_i,input logic [11:0] feature_tag_i,
  output logic stream_begin_valid_o,input logic stream_begin_ready_i,
  output logic [15:0] stream_begin_epoch_o,output logic stream_discard_o,
  input logic [10:0] pcm_raw_free_i,input logic stream_primed_i,stream_service_fault_i,
  output logic m_axi_arid,
  output logic [63:0] m_axi_araddr,
  output logic [7:0] m_axi_arlen,
  output logic [2:0] m_axi_arsize,
  output logic [1:0] m_axi_arburst,
  output logic m_axi_arlock,
  output logic [3:0] m_axi_arcache,
  output logic [2:0] m_axi_arprot,
  output logic [3:0] m_axi_arqos,
  output logic m_axi_arvalid,
  input logic m_axi_arready,
  input logic m_axi_rid,
  input logic [63:0] m_axi_rdata,
  input logic [1:0] m_axi_rresp,
  input logic m_axi_rlast,
  input logic m_axi_rvalid,
  output logic m_axi_rready,
  output logic m_axi_awid,
  output logic [63:0] m_axi_awaddr,
  output logic [7:0] m_axi_awlen,
  output logic [2:0] m_axi_awsize,
  output logic [1:0] m_axi_awburst,
  output logic m_axi_awlock,
  output logic [3:0] m_axi_awcache,
  output logic [2:0] m_axi_awprot,
  output logic [3:0] m_axi_awqos,
  output logic m_axi_awvalid,
  input logic m_axi_awready,
  output logic [63:0] m_axi_wdata,
  output logic [7:0] m_axi_wstrb,
  output logic m_axi_wlast,
  output logic m_axi_wvalid,
  input logic m_axi_wready,
  input logic m_axi_bid,
  input logic [1:0] m_axi_bresp,
  input logic m_axi_bvalid,
  output logic m_axi_bready
);
  typedef enum logic [4:0] {
    IDLE,CHECK,BEGIN_STREAM,READ_PREP,AR,R,PCM,READ_DONE,
    F_REQ,F_RSP,AW,W,B,DRAIN_R,POISON_R,POISON_B,CLEANUP
  } state_t;
  typedef enum logic [1:0] {C_NONE,C_OFFERED,C_RUNNING,C_TERMINAL} core_state_t;
  state_t state_q,state_d;
  core_state_t core_q,core_d;
  logic [63:0] input_base_q,input_base_d,output_base_q,output_base_d;
  logic [64:0] input_end_q,input_end_d,output_end_q,output_end_d;
  logic [63:0] read_addr_q,read_addr_d,write_addr_q,write_addr_d;
  logic [63:0] pcm_word_q,pcm_word_d,pack_q;
  logic [12:0] read_words_q,read_words_d;
  logic [9:0] write_remaining_q,write_remaining_d;
  logic [4:0] read_len_q,read_len_d,read_index_q,read_index_d;
  logic [4:0] write_len_q,write_len_d,write_index_q,write_index_d;
  logic [1:0] pcm_lane_q,pcm_lane_d;
  logic [13:0] pcm_addr_q,pcm_addr_d;
  logic [2:0] pack_lane_q,pack_lane_d;
  logic [11:0] byte_q,byte_d;
  logic [7:0] strobe_q,strobe_d;
  logic config_ok_q,config_ok_d,read_closed_q,read_closed_d,write_open_q,write_open_d;
  logic armed_q,armed_d,host_cancel_q,host_cancel_d,pre_cancel_q,pre_cancel_d;
  logic service_fault_q,service_fault_d,dma_fault_q,dma_fault_d,verified_q,verified_d;
  logic tentative_valid_q,tentative_valid_d;
  logic [1:0] tentative_status_q,tentative_status_d;
  logic fault_latched_q,fault_latched_d,published_q,published_d,acked_q,acked_d;
  logic write_complete_q,write_complete_d,feature_valid_q,feature_valid_d;
  logic [1:0] status_q,status_d;
  logic [7:0] detail_q,detail_d;
  logic [63:0] error_address_q,error_address_d;
  logic [15:0] epoch_q,epoch_d;
  logic [4:0] next_read_len;
  logic [4:0] read_plan_q,following_page_cap_q,read_left_cap_q;
  logic read_halt,discard_now,write_halt,core_clean_next,all_drained_next;
  logic post_core_fault,internal_fault,error_candidate,early_report;
  logic [7:0] candidate_detail;
  logic [63:0] candidate_address;

  wire active=rst_ni&&!flush_i;
  wire job_live=state_q!=IDLE;
  wire cancel_event=job_live&&!published_q&&abort_i;
  // The begin edge still sees armed=0. Its NBA clears the old ring diagnostic;
  // on the very next edge a persistent shared-mul diagnostic remains visible.
  // Never wait for a low diagnostic level to arm a new generation.
  wire service_event=job_live&&armed_q&&!published_q&&stream_service_fault_i;
  wire source_closed=host_cancel_q||cancel_event||dma_fault_q||service_fault_q||service_event;
  wire read_id_bad=m_axi_rid!=0;
  wire read_last_bad=m_axi_rlast!=(read_index_q==read_len_q-1'b1);
  wire read_bad=read_id_bad||read_last_bad||m_axi_rresp!=0;
  wire [7:0] read_detail=read_id_bad?8'h11:read_last_bad?8'h12:8'h13;
  wire r_fire=m_axi_rvalid&&m_axi_rready;
  wire b_fire=m_axi_bvalid&&m_axi_bready;
  wire read_fault_event=r_fire&&(state_q==R||state_q==DRAIN_R)&&read_bad;
  wire feature_fault_event=state_q==F_RSP&&feature_rsp_i&&
                           (feature_error_i||feature_tag_i!=byte_q);
  wire b_fault_event=state_q==B&&b_fire&&(m_axi_bid!=0||m_axi_bresp!=0);
  wire terminal_fire=core_done_i&&core_done_ready_o;
  wire core_bad=core_epoch_i!=epoch_q||core_status_i>=2||
                (core_status_i==0&&(core_retired_i!=505||!core_feature_valid_i));

  function automatic [4:0] burst(input logic [63:0] addr,input logic [12:0] left);
    logic [12:0] n,room;
    begin
      room=13'd512-{4'b0,addr[11:3]};
      n=left<16?left:13'd16;
      if(room<n) n=room;
      burst=n[4:0];
    end
  endfunction

  // Plan the following burst during cycles already spent unpacking the last
  // R beat. Keep the currently owned read_len separate: it still validates
  // RLAST until that burst closes. No credit is granted by this predictor.
  // These private words need no reset: CHECK replaces the first plan before
  // BEGIN/READ_PREP, and each last beat supplies lane0 then lane1 before the
  // lane3 edge can enter READ_PREP. Recompute from stable inputs while a lane
  // stalls: only the real PCM FSM needs ready qualification. Lane1 is reached
  // only after a lane0 edge has written left_cap. No early credit is consumed.
  // Canceled/errored predictions are unused.
  // Preserve the original arithmetic widths and procedural comparisons.
  always_ff @(posedge clk_i) begin
    if(!rst_ni) begin end
    else if(flush_i) begin end
    else begin
      case(state_q)
        CHECK: read_plan_q<=burst(input_base_q,13'd4000);
        AR: if(m_axi_arready)
          following_page_cap_q<=burst(read_addr_q+({59'b0,read_len_q}<<3),13'd16);
        PCM: begin
          if(read_closed_q) begin
            case(pcm_lane_q)
              0: read_left_cap_q<=burst(64'd0,13'd4000-read_words_q);
              1: begin
                read_plan_q<=read_left_cap_q;
                if(following_page_cap_q<read_left_cap_q) read_plan_q<=following_page_cap_q;
              end
              default: begin end
            endcase
          end
        end
        default: begin end
      endcase
    end
  end
  assign next_read_len=read_plan_q;

  // Private byte storage does not participate in stop/error classification.
  // Even a rejected response may contain X: its word is never published with
  // a nonzero strobe. Every normal beat overwrites all eight lanes first.
  // Keep capture independent of ABORT and use only registered strobe to mask
  // drain data below, so an already displayed stalled W cannot change.
  always_ff @(posedge clk_i) begin
    if(!rst_ni) begin end
    else if(flush_i) begin end
    else if(state_q==F_RSP && feature_rsp_i)
      pack_q[8*pack_lane_q+:8]<=feature_data_i;
  end

  assign job_ready_o=active&&state_q==IDLE;
  assign busy_o=active&&job_live;
  assign done_valid_o=active&&published_q&&!acked_q;
  assign status_o=status_q;assign detail_o=detail_q;
  assign error_address_o=error_address_q;assign epoch_o=epoch_q;
  assign feature_valid_o=active&&feature_valid_q;
  assign axi_outstanding_o=active&&(!read_closed_q||write_open_q);
  assign poisoned_o=active&&(state_q==POISON_R||state_q==POISON_B);
  assign stream_begin_valid_o=active&&state_q==BEGIN_STREAM;
  assign stream_begin_epoch_o=epoch_q;
  assign stream_discard_o=active&&job_live&&armed_q&&
      (source_closed||(tentative_valid_q&&tentative_status_q!=0));
  assign pcm_valid_o=active&&state_q==PCM;
  assign pcm_addr_o=pcm_addr_q;assign pcm_data_o=pcm_word_q[16*pcm_lane_q+:16];
  assign core_valid_o=active&&core_q==C_OFFERED;
  assign core_abort_o=active&&(core_q==C_OFFERED||core_q==C_RUNNING)&&source_closed;
  assign core_done_ready_o=active&&core_q==C_RUNNING;
  assign feature_req_o=active&&state_q==F_REQ;assign feature_addr_o=byte_q;
  assign feature_rsp_ready_o=active&&state_q==F_RSP;
  assign m_axi_arid=0;assign m_axi_araddr=read_addr_q;
  assign m_axi_arlen={3'b0,read_len_q}-8'd1;
  assign m_axi_arsize=3;assign m_axi_arburst=1;assign m_axi_arlock=0;
  assign m_axi_arcache=3;assign m_axi_arprot=0;assign m_axi_arqos=0;
  assign m_axi_arvalid=active&&state_q==AR;
  assign m_axi_rready=active&&(state_q==R||state_q==DRAIN_R||state_q==POISON_R);
  assign m_axi_awid=0;assign m_axi_awaddr=write_addr_q;
  assign m_axi_awlen={3'b0,write_len_q}-8'd1;
  assign m_axi_awsize=3;assign m_axi_awburst=1;assign m_axi_awlock=0;
  assign m_axi_awcache=3;assign m_axi_awprot=0;assign m_axi_awqos=0;
  assign m_axi_awvalid=active&&state_q==AW;
  assign m_axi_wvalid=active&&state_q==W;
  assign m_axi_wdata=(strobe_q==8'h00)?64'd0:pack_q;
  assign m_axi_wstrb=strobe_q;
  assign m_axi_wlast=write_index_q==write_len_q-1'b1;
  assign m_axi_bready=active&&(state_q==B||state_q==POISON_B);

  always_comb begin
    state_d=state_q;core_d=core_q;
    input_base_d=input_base_q;output_base_d=output_base_q;
    input_end_d=input_end_q;output_end_d=output_end_q;
    read_addr_d=read_addr_q;write_addr_d=write_addr_q;pcm_word_d=pcm_word_q;
    read_words_d=read_words_q;write_remaining_d=write_remaining_q;
    read_len_d=read_len_q;read_index_d=read_index_q;write_len_d=write_len_q;write_index_d=write_index_q;
    pcm_lane_d=pcm_lane_q;pcm_addr_d=pcm_addr_q;pack_lane_d=pack_lane_q;byte_d=byte_q;strobe_d=strobe_q;
    config_ok_d=config_ok_q;read_closed_d=read_closed_q;write_open_d=write_open_q;
    armed_d=armed_q;host_cancel_d=host_cancel_q;pre_cancel_d=pre_cancel_q;
    service_fault_d=service_fault_q;dma_fault_d=dma_fault_q;verified_d=verified_q;
    tentative_valid_d=tentative_valid_q;tentative_status_d=tentative_status_q;
    fault_latched_d=fault_latched_q;published_d=published_q;acked_d=acked_q;
    write_complete_d=write_complete_q;feature_valid_d=feature_valid_q;
    status_d=status_q;detail_d=detail_q;error_address_d=error_address_q;epoch_d=epoch_q;
    internal_fault=0;error_candidate=0;candidate_detail=0;candidate_address=0;
    early_report=0;core_clean_next=0;all_drained_next=0;

    if(invalidate_i) feature_valid_d=0;
    if(done_valid_o&&done_ready_i) acked_d=1;
    if(cancel_event) begin
      host_cancel_d=1;
      // This barrier uses OLD verified, including last PCM + ABORT.
      if(!verified_q) pre_cancel_d=1;
    end
    if(service_event) service_fault_d=1;
    if(read_fault_event) dma_fault_d=1;

    // Core offered/accepted ownership is never canceled by merely dropping
    // valid, by receiving a DMA result ACK, or by seeing a service diagnostic.
    if(core_q==C_OFFERED&&core_ready_i) core_d=C_RUNNING;
    if(terminal_fire) core_d=C_TERMINAL;
    if(job_live&&!published_q&&armed_q&&core_q==C_NONE&&stream_primed_i&&
       !host_cancel_d&&!dma_fault_d&&!service_fault_d&&
       (state_q==READ_PREP||state_q==AR||state_q==R||state_q==PCM||state_q==READ_DONE))
      core_d=C_OFFERED;

    if(job_live&&!published_q) begin
      if(pre_cancel_d||dma_fault_d) begin
        // Once canceled before the DMA frontier, later sticky diagnostics and
        // cleanup terminal classification cannot resurrect a speculative 0x30.
        tentative_valid_d=0;
      end else if(service_fault_d) begin
        tentative_valid_d=1;tentative_status_d=2;
      end else if(terminal_fire) begin
        tentative_valid_d=1;tentative_status_d=core_bad?2'd2:core_status_i;
      end
    end
    // A verified service/core failure is a committed first-fault candidate,
    // but its ordinary report still waits for outstanding feature/write/core
    // ownership. No speculative pre-frontier error reaches this path.
    post_core_fault=job_live&&!published_q&&verified_q&&!pre_cancel_d&&
                    tentative_valid_d&&tentative_status_d==2;
    read_halt=host_cancel_d||dma_fault_d;
    discard_now=read_halt||service_fault_d||(tentative_valid_d&&tentative_status_d!=0);
    write_halt=host_cancel_d||fault_latched_q||post_core_fault;

    case(state_q)
      IDLE: if(job_valid_i) begin
        input_base_d=pcm_base_i;output_base_d=feature_base_i;
        input_end_d={1'b0,pcm_base_i}+65'd32000;
        output_end_d={1'b0,feature_base_i}+65'd4040;
        read_addr_d=pcm_base_i;write_addr_d=feature_base_i;epoch_d=epoch_i;
        config_ok_d=preflight_ok_i;status_d=0;detail_d=0;error_address_d=0;
        armed_d=0;host_cancel_d=0;pre_cancel_d=0;service_fault_d=0;dma_fault_d=0;verified_d=0;
        core_d=C_NONE;tentative_valid_d=0;tentative_status_d=0;
        fault_latched_d=0;published_d=0;acked_d=0;write_complete_d=0;feature_valid_d=0;
        write_open_d=0;read_closed_d=1;read_words_d=0;write_remaining_d=505;
        pcm_addr_d=0;byte_d=0;state_d=CHECK;
      end
      CHECK: begin
        // Preserve legacy preflight range, alignment, wrap and overlap rules,
        // including BAD_CONFIG precedence over a coincident host cancellation.
        if(!config_ok_q||input_base_q==0||output_base_q==0||
           input_base_q[2:0]!=0||output_base_q[2:0]!=0||
           input_end_q[64]||output_end_q[64]||
           ({1'b0,input_base_q}<output_end_q&&{1'b0,output_base_q}<input_end_q)) begin
          status_d=3;detail_d=8'h01;state_d=CLEANUP;
        end else if(read_halt) state_d=CLEANUP;
        else begin write_len_d=burst(output_base_q,13'd505);state_d=BEGIN_STREAM;end
      end
      BEGIN_STREAM: if(stream_begin_ready_i) begin
        // Even canceled BEGIN, once displayed, must handshake. It cannot then
        // expose AR or core START. Old diagnostic isolation lasts this edge only.
        armed_d=1;state_d=read_halt?CLEANUP:READ_PREP;
      end
      READ_PREP: begin
        if(read_halt) state_d=CLEANUP;
        else if(discard_now||pcm_raw_free_i>={4'b0,next_read_len,2'b0}) begin
          // This single producer reserves the full burst before presenting AR.
          // No subsequent reservation is made until its final PCM lane drains.
          read_len_d=next_read_len;read_index_d=0;state_d=AR;
        end
      end
      AR: if(m_axi_arready) begin read_closed_d=0;state_d=R;end
      R,DRAIN_R: if(r_fire) begin
        if(read_bad) begin
          // A foreign RLAST cannot close the accepted AR, even if it is the
          // expected final beat. Poison drain never replaces the first fault.
          if(!read_id_bad&&m_axi_rlast) begin read_closed_d=1;state_d=CLEANUP;end
          else state_d=POISON_R;
        end else if(read_halt||state_q==DRAIN_R) begin
          if(m_axi_rlast) begin read_closed_d=1;state_d=CLEANUP;end
          else begin read_index_d=read_index_q+1'b1;state_d=DRAIN_R;end
        end else begin
          pcm_word_d=m_axi_rdata;pcm_lane_d=0;read_words_d=read_words_q+1'b1;
          read_closed_d=m_axi_rlast;read_index_d=read_index_q+1'b1;state_d=PCM;
        end
      end
      PCM: if(pcm_ready_i) begin
        pcm_addr_d=pcm_addr_q+1'b1;
        if(read_halt) begin
          // Finish the displayed lane, but do not offer another lane after
          // host/DMA stop. Service/core discard instead validates all 16000.
          state_d=read_closed_q?CLEANUP:DRAIN_R;
        end else if(pcm_lane_q==3) begin
          if(read_words_q==4000) begin
            if(pcm_addr_q==15999&&read_closed_q&&!dma_fault_d) verified_d=1;
            state_d=READ_DONE;
          end else if(read_closed_q) begin
            read_addr_d=read_addr_q+({59'b0,read_len_q}<<3);state_d=READ_PREP;
          end else state_d=R;
        end else pcm_lane_d=pcm_lane_q+1'b1;
      end
      READ_DONE: begin
        if(read_halt||fault_latched_q||post_core_fault) state_d=CLEANUP;
        else if(verified_q&&core_d==C_TERMINAL&&tentative_valid_d) begin
          if(tentative_status_d!=0) state_d=CLEANUP;
          else begin pack_lane_d=0;byte_d=0;state_d=F_REQ;end
        end
      end
      F_REQ: if(feature_ready_i) state_d=F_RSP;
      F_RSP: if(feature_rsp_i) begin
        if(write_halt||feature_fault_event) begin
          strobe_d=0;state_d=write_open_q?W:CLEANUP;
        end else begin
          byte_d=byte_q+1'b1;
          if(pack_lane_q==7) begin strobe_d=8'hff;state_d=write_open_q?W:AW;end
          else begin pack_lane_d=pack_lane_q+1'b1;state_d=F_REQ;end
        end
      end
      AW: if(m_axi_awready) begin
        write_open_d=1;write_index_d=0;state_d=W;
        if(write_halt) strobe_d=0;
      end
      W: if(m_axi_wready) begin
        // Never rewrite an already displayed stalled W. Only subsequent beats
        // become zero-strobe drain beats after cancellation/internal failure.
        if(write_index_q==write_len_q-1'b1) state_d=B;
        else begin
          write_index_d=write_index_q+1'b1;
          if(write_halt) strobe_d=0;
          else begin pack_lane_d=0;state_d=F_REQ;end
        end
      end
      B: if(b_fire) begin
        if(m_axi_bid!=0) state_d=POISON_B;
        else begin
          write_open_d=0;
          if(m_axi_bresp!=0||write_halt) state_d=CLEANUP;
          else if(write_remaining_q=={5'b0,write_len_q}) begin write_complete_d=1;state_d=CLEANUP;end
          else begin
            write_addr_d=write_addr_q+({59'b0,write_len_q}<<3);
            write_remaining_d=write_remaining_q-{5'b0,write_len_q};
            write_len_d=burst(write_addr_q+({59'b0,write_len_q}<<3),
                              {3'b0,write_remaining_q}-{8'b0,write_len_q});
            pack_lane_d=0;state_d=F_REQ;
          end
        end
      end
      POISON_R: if(r_fire&&m_axi_rid==0&&m_axi_rlast) begin read_closed_d=1;state_d=CLEANUP;end
      POISON_B: if(b_fire&&m_axi_bid==0) begin write_open_d=0;state_d=CLEANUP;end
      CLEANUP: begin end
      default: begin internal_fault=1;state_d=CLEANUP;end
    endcase

    // Exactly one central priority tree classifies a newly committed fault.
    // Existing payload always wins. For simultaneous FIRST faults, real
    // interface faults precede service/core 0x30, then cancellation/success.
    if(read_fault_event) begin
      error_candidate=1;candidate_detail=read_detail;
      candidate_address=read_addr_q+({59'b0,read_index_q}<<3);
    end else if(feature_fault_event) begin
      error_candidate=1;candidate_detail=8'h31;candidate_address={52'b0,byte_q};
    end else if(b_fault_event) begin
      error_candidate=1;candidate_detail=m_axi_bid!=0?8'h24:8'h25;candidate_address=write_addr_q;
    end else if(post_core_fault) begin
      error_candidate=1;candidate_detail=8'h30;candidate_address=0;
    end else if(internal_fault) begin
      error_candidate=1;candidate_detail=8'hff;candidate_address=0;
    end
    if(job_live&&!published_q&&error_candidate&&!fault_latched_q) begin
      fault_latched_d=1;status_d=2;detail_d=candidate_detail;error_address_d=candidate_address;
    end

    core_clean_next=core_d==C_NONE||core_d==C_TERMINAL;
    // CLEANUP is reached only after displayed BEGIN/AR/PCM/feature/W owners
    // finish. Core may still be running independently and must really retire.
    all_drained_next=state_d==CLEANUP&&read_closed_d&&!write_open_d&&core_clean_next;
    early_report=read_fault_event||(b_fault_event&&m_axi_bid!=0);
    if(job_live&&!published_q) begin
      if(early_report&&fault_latched_d) begin
        // A prior post-frontier service fault may already own payload 0x30.
        // A later foreign BID permits EARLY reporting of that SAME first fault
        // while POISON_B denotes the separate reason AXI ownership is retained.
        published_d=1;
      end else if(all_drained_next) begin
        if(fault_latched_d) published_d=1;
        else if(status_d==3) published_d=1;
        else if(host_cancel_d||(verified_q&&tentative_valid_d&&tentative_status_d==1)) begin
          status_d=1;published_d=1;
        end else if(write_complete_d) begin
          status_d=0;feature_valid_d=1;published_d=1;
        end
      end
    end
    // ACK never clears the locally sticky stop conditions before ownership is
    // gone. No new job/generation may overtake a held START or a poison tail.
    if(all_drained_next&&published_d&&acked_d) begin state_d=IDLE;armed_d=0;end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin
      state_q<=IDLE;core_q<=C_NONE;status_q<=0;detail_q<=0;error_address_q<=0;epoch_q<=0;
      feature_valid_q<=0;armed_q<=0;host_cancel_q<=0;pre_cancel_q<=0;
      service_fault_q<=0;dma_fault_q<=0;verified_q<=0;
      tentative_valid_q<=0;tentative_status_q<=0;
      fault_latched_q<=0;published_q<=0;acked_q<=0;write_complete_q<=0;
      read_closed_q<=1;write_open_q<=0;read_words_q<=0;pcm_addr_q<=0;byte_q<=0;
    end else if(flush_i) begin
      state_q<=IDLE;core_q<=C_NONE;status_q<=0;detail_q<=0;error_address_q<=0;
      feature_valid_q<=0;armed_q<=0;host_cancel_q<=0;pre_cancel_q<=0;
      service_fault_q<=0;dma_fault_q<=0;verified_q<=0;
      tentative_valid_q<=0;tentative_status_q<=0;
      fault_latched_q<=0;published_q<=0;acked_q<=0;write_complete_q<=0;
      read_closed_q<=1;write_open_q<=0;
    end else begin
      state_q<=state_d;core_q<=core_d;
      input_base_q<=input_base_d;output_base_q<=output_base_d;
      input_end_q<=input_end_d;output_end_q<=output_end_d;
      read_addr_q<=read_addr_d;write_addr_q<=write_addr_d;pcm_word_q<=pcm_word_d;
      read_words_q<=read_words_d;write_remaining_q<=write_remaining_d;
      read_len_q<=read_len_d;read_index_q<=read_index_d;write_len_q<=write_len_d;write_index_q<=write_index_d;
      pcm_lane_q<=pcm_lane_d;pcm_addr_q<=pcm_addr_d;pack_lane_q<=pack_lane_d;byte_q<=byte_d;strobe_q<=strobe_d;
      config_ok_q<=config_ok_d;read_closed_q<=read_closed_d;write_open_q<=write_open_d;
      armed_q<=armed_d;host_cancel_q<=host_cancel_d;pre_cancel_q<=pre_cancel_d;
      service_fault_q<=service_fault_d;dma_fault_q<=dma_fault_d;verified_q<=verified_d;
      tentative_valid_q<=tentative_valid_d;tentative_status_q<=tentative_status_d;
      fault_latched_q<=fault_latched_d;published_q<=published_d;acked_q<=acked_d;
      write_complete_q<=write_complete_d;feature_valid_q<=feature_valid_d;
      status_q<=status_d;detail_q<=detail_d;error_address_q<=error_address_d;epoch_q<=epoch_d;
    end
  end
endmodule
