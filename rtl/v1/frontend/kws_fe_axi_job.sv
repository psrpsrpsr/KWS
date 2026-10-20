`timescale 1ns/1ps
// Fixed FE transport: 4000 AXI64 PCM words -> local core -> 505 feature words.
// No vendor IP, no watchdog. Flush/reset must include the external AXI fabric.
module kws_fe_axi_job(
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
    IDLE,CHECK,READ_PREP,AR,R,PCM,CORE_START,CORE_WAIT,F_REQ,F_RSP,
    AW,W,B,DRAIN_R,POISON_R,POISON_B,RESULT
  } state_t;
  state_t state_q;
  logic [63:0] input_base_q,output_base_q,read_addr_q,write_addr_q,pcm_word_q,pack_q;
  logic [64:0] input_end_q,output_end_q;
  logic [12:0] read_words_q;
  logic [9:0] write_remaining_q;
  logic [4:0] read_len_q,read_index_q,write_len_q,write_index_q;
  logic [1:0] pcm_lane_q;
  logic [2:0] pack_lane_q;
  logic [11:0] byte_q;
  logic [7:0] strobe_q;
  logic config_ok_q,cancel_q,read_closed_q,write_open_q,reported_q;
  wire active=rst_ni&&!flush_i;
  wire stop_now=cancel_q||abort_i;
  wire read_id_bad=m_axi_rid!=0;
  wire read_last_bad=m_axi_rlast!=(read_index_q==read_len_q-1'b1);
  wire read_bad=read_id_bad||read_last_bad||m_axi_rresp!=0;
  wire [7:0] read_detail=read_id_bad?8'h11:read_last_bad?8'h12:8'h13;
  wire r_fire=m_axi_rvalid&&m_axi_rready;
  wire b_fire=m_axi_bvalid&&m_axi_bready;
  function automatic [4:0] burst(input logic [63:0] addr,input logic [12:0] left);
    logic [12:0] n,room;
    begin
      room=13'd512-{4'b0,addr[11:3]};
      n=left<16?left:13'd16;
      if(room<n) n=room;
      burst=n[4:0];
    end
  endfunction
  // Nonblocking assignments make status/detail/address an atomic first fault.
  task automatic fault(input logic [7:0] detail,input logic [63:0] address);
    begin
      if(status_o!=2) begin status_o<=2;detail_o<=detail;error_address_o<=address;end
      cancel_q<=1;
    end
  endtask
  assign job_ready_o=active&&state_q==IDLE;
  assign busy_o=active&&state_q!=IDLE;
  assign poisoned_o=active&&(state_q==POISON_R||state_q==POISON_B);
  assign done_valid_o=active&&(state_q==RESULT||(poisoned_o&&!reported_q));
  assign axi_outstanding_o=active&&((state_q==R)||(state_q==PCM&&!read_closed_q)||
      state_q==DRAIN_R||state_q==POISON_R||write_open_q);
  assign pcm_valid_o=active&&state_q==PCM;
  assign pcm_data_o=pcm_word_q[16*pcm_lane_q+:16];
  assign core_valid_o=active&&state_q==CORE_START;
  assign core_abort_o=active&&(state_q==CORE_START||state_q==CORE_WAIT)&&stop_now;
  assign core_done_ready_o=active&&state_q==CORE_WAIT;
  assign feature_req_o=active&&state_q==F_REQ;
  assign feature_addr_o=byte_q;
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
  assign m_axi_wdata=pack_q;assign m_axi_wstrb=strobe_q;
  assign m_axi_wlast=write_index_q==write_len_q-1'b1;
  assign m_axi_bready=active&&(state_q==B||state_q==POISON_B);
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin
      state_q<=IDLE;status_o<=0;detail_o<=0;error_address_o<=0;epoch_o<=0;
      feature_valid_o<=0;cancel_q<=0;reported_q<=0;write_open_q<=0;
      pcm_addr_o<=0;byte_q<=0;read_words_q<=0;read_closed_q<=1;
    end else if(flush_i) begin
      state_q<=IDLE;status_o<=0;detail_o<=0;error_address_o<=0;
      feature_valid_o<=0;cancel_q<=0;reported_q<=0;write_open_q<=0;read_closed_q<=1;
    end else begin
      if(invalidate_i) feature_valid_o<=0;
      if(abort_i&&state_q!=IDLE&&state_q!=RESULT&&!poisoned_o) cancel_q<=1;
      case(state_q)
        IDLE: if(job_valid_i) begin
          input_base_q<=pcm_base_i;output_base_q<=feature_base_i;
          input_end_q<={1'b0,pcm_base_i}+65'd32000;
          output_end_q<={1'b0,feature_base_i}+65'd4040;
          read_addr_q<=pcm_base_i;write_addr_q<=feature_base_i;epoch_o<=epoch_i;
          config_ok_q<=preflight_ok_i;status_o<=0;detail_o<=0;error_address_o<=0;
          cancel_q<=0;reported_q<=0;feature_valid_o<=0;write_open_q<=0;
          read_words_q<=0;write_remaining_q<=505;pcm_addr_o<=0;byte_q<=0;
          read_closed_q<=1;state_q<=CHECK;
        end
        CHECK: begin
          if(!config_ok_q||input_base_q==0||output_base_q==0||
             input_base_q[2:0]!=0||output_base_q[2:0]!=0||
             input_end_q[64]||output_end_q[64]||
             ({1'b0,input_base_q}<output_end_q&&{1'b0,output_base_q}<input_end_q)) begin
            status_o<=3;detail_o<=8'h01;state_q<=RESULT;
          end else if(stop_now) begin status_o<=1;state_q<=RESULT;end
          else begin write_len_q<=burst(output_base_q,13'd505);state_q<=READ_PREP;end
        end
        READ_PREP: begin
          if(stop_now) begin status_o<=1;state_q<=RESULT;end
          else begin read_len_q<=burst(read_addr_q,13'd4000-read_words_q);read_index_q<=0;state_q<=AR;end
        end
        AR: if(m_axi_arready) begin read_closed_q<=0;state_q<=R;end
        R,DRAIN_R: if(r_fire) begin
          if(read_bad) begin
            fault(read_detail,read_addr_q+({59'b0,read_index_q}<<3));
            // Foreign RLAST never retires our AR.
            state_q<=(!read_id_bad&&m_axi_rlast)?RESULT:POISON_R;
            if(!read_id_bad&&m_axi_rlast) read_closed_q<=1;
          end else if(stop_now||state_q==DRAIN_R) begin
            status_o<=1;
            if(m_axi_rlast) begin read_closed_q<=1;state_q<=RESULT;end
            else begin read_index_q<=read_index_q+1'b1;state_q<=DRAIN_R;end
          end else begin
            pcm_word_q<=m_axi_rdata;pcm_lane_q<=0;read_words_q<=read_words_q+1'b1;
            read_closed_q<=m_axi_rlast;read_index_q<=read_index_q+1'b1;state_q<=PCM;
          end
        end
        PCM: if(pcm_ready_i) begin
          pcm_addr_o<=pcm_addr_o+1'b1;
          if(stop_now) begin status_o<=1;state_q<=read_closed_q?RESULT:DRAIN_R;end
          else if(pcm_lane_q==3) begin
            if(read_words_q==4000) state_q<=CORE_START;
            else if(read_closed_q) begin
              read_addr_q<=read_addr_q+({59'b0,read_len_q}<<3);state_q<=READ_PREP;
            end else state_q<=R;
          end else pcm_lane_q<=pcm_lane_q+1'b1;
        end
        CORE_START: if(core_ready_i) state_q<=CORE_WAIT;
        CORE_WAIT: if(core_done_i) begin
          if(core_epoch_i!=epoch_o||core_status_i>=2||
             (core_status_i==0&&(core_retired_i!=505||!core_feature_valid_i))) begin
            fault(8'h30,0);state_q<=RESULT;
          end else if(stop_now||core_status_i==1) begin status_o<=1;state_q<=RESULT;end
          else begin pack_q<=0;pack_lane_q<=0;byte_q<=0;state_q<=F_REQ;end
        end
        F_REQ: if(feature_ready_i) state_q<=F_RSP;
        F_RSP: if(feature_rsp_i) begin
          if(feature_error_i||feature_tag_i!=byte_q) fault(8'h31,{52'b0,byte_q});
          if(stop_now||feature_error_i||feature_tag_i!=byte_q) begin
            if(!(feature_error_i||feature_tag_i!=byte_q)) status_o<=1;
            pack_q<=0;strobe_q<=0;state_q<=write_open_q?W:RESULT;
          end else begin
            pack_q[8*pack_lane_q+:8]<=feature_data_i;byte_q<=byte_q+1'b1;
            if(pack_lane_q==7) begin strobe_q<=8'hff;state_q<=write_open_q?W:AW;end
            else begin pack_lane_q<=pack_lane_q+1'b1;state_q<=F_REQ;end
          end
        end
        AW: if(m_axi_awready) begin
          write_open_q<=1;write_index_q<=0;state_q<=W;
          if(stop_now) begin pack_q<=0;strobe_q<=0;end
        end
        W: if(m_axi_wready) begin
          if(write_index_q==write_len_q-1'b1) state_q<=B;
          else begin
            write_index_q<=write_index_q+1'b1;
            if(stop_now||status_o==2) begin pack_q<=0;strobe_q<=0;end
            else begin pack_q<=0;pack_lane_q<=0;state_q<=F_REQ;end
          end
        end
        B: if(b_fire) begin
          if(m_axi_bid!=0) begin fault(8'h24,write_addr_q);state_q<=POISON_B;end
          else begin
            write_open_q<=0;
            if(m_axi_bresp!=0) begin fault(8'h25,write_addr_q);state_q<=RESULT;end
            else if(status_o==2) state_q<=RESULT;
            else if(stop_now) begin status_o<=1;state_q<=RESULT;end
            else if(write_remaining_q=={5'b0,write_len_q}) begin
              feature_valid_o<=1;state_q<=RESULT;
            end else begin
              write_addr_q<=write_addr_q+({59'b0,write_len_q}<<3);
              write_remaining_q<=write_remaining_q-{5'b0,write_len_q};
              write_len_q<=burst(write_addr_q+({59'b0,write_len_q}<<3),
                                  {3'b0,write_remaining_q}-{8'b0,write_len_q});
              pack_q<=0;pack_lane_q<=0;state_q<=F_REQ;
            end
          end
        end
        POISON_R,POISON_B: begin
          if(done_ready_i) reported_q<=1;
          if((state_q==POISON_R&&r_fire&&m_axi_rid==0&&m_axi_rlast)||
             (state_q==POISON_B&&b_fire&&m_axi_bid==0)) begin
            read_closed_q<=1;write_open_q<=0;
            state_q<=(reported_q||done_ready_i)?IDLE:RESULT;
          end
        end
        RESULT: if(done_ready_i) state_q<=IDLE;
        default: begin fault(8'hff,0);state_q<=RESULT;end
      endcase
    end
  end
endmodule
