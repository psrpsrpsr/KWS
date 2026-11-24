`timescale 1ns/1ps
// STR1 result FIFO and L2 publication protocol. All offsets are schema-derived.
// The transaction interface connects to one kws_soc_axi_transfer. The caller
// retains this bus owner until done has been acknowledged and idle_o is true.
module kws_stream_result_writer #(parameter integer FIFO_BITS=5, POLL_CYCLES=25000) (
  input logic clk_i,rst_ni,
  input logic begin_valid_i,output logic begin_ready_o,
  input logic [63:0] ring_addr_i,control_addr_i,
  input logic [31:0] ring_slots_i,generation_i,task_seq_i,
  input logic finish_i,abort_i,
  input logic [31:0] terminal_error_i,i2s_seq_i,
  input logic [63:0] samples_i,retired_slots_i,
  output logic running_o,stop_o,idle_o,done_valid_o,terminal_sealed_o,input logic done_ready_i,
  output logic final_write_failed_o,
  // Pulse only on successful retirement of the producer publication write.
  output logic result_published_o,
  output logic result_pressure_o,
  output logic [31:0] error_o,producer_o,
  input logic logits_valid_i,output logic logits_ready_o,
  input logic [63:0] logits_data_i,input logic logits_last_i,
  input logic [31:0] window_end_i,input logic startup_i,
  output logic req_valid_o,input logic req_ready_i,output logic req_write_o,
  output logic [63:0] req_addr_o,output logic [4:0] req_beats_o,
  output logic [1023:0] req_data_o,output logic [127:0] req_strb_o,
  input logic rsp_valid_i,output logic rsp_ready_o,
  input logic [1023:0] rsp_data_i,input logic [1:0] rsp_resp_i
);
  import kws_soc_pkg::*;
  localparam integer DEPTH=1<<FIFO_BITS;
  localparam integer RECORD_BITS=RECORD_BYTES*8;
  localparam integer RECORD_BEATS=RECORD_BYTES/8;
  typedef enum logic [3:0] {IDLE,INIT_REQ,INIT_WAIT,INIT_PUB,INIT_ACK,RUN,
    POLL_REQ,POLL_WAIT,DATA_REQ,DATA_WAIT,PUBLISH_REQ,PUBLISH_WAIT,
    FINAL_REQ,FINAL_WAIT,DONE} state_t;
  state_t state_q;
  logic [63:0] ring_q,control_q,low_q;
  logic [31:0] slots_q,generation_q,seq_q,consumer_q,error_q,poll_q,window_q;
  logic half_q,startup_q,finish_q,stop_q,full_poll_q;
  logic [RECORD_BITS-1:0] fifo [0:DEPTH-1];
  logic [FIFO_BITS-1:0] wr_q,rd_q;
  logic [FIFO_BITS:0] count_q;
  logic push,pop,clear_queue,bad_packet;
  logic [31:0] distance;
  logic [31:0] incoming_error;
  logic [255:0] final_q;
  logic [RECORD_BITS-1:0] record;
  assign idle_o=state_q==IDLE;
  assign begin_ready_o=rst_ni&&idle_o;
  assign done_valid_o=rst_ni&&state_q==DONE;
  assign running_o=state_q>=RUN&&state_q<FINAL_REQ;
  assign terminal_sealed_o=state_q==FINAL_REQ||state_q==FINAL_WAIT||state_q==DONE;
  assign stop_o=stop_q||error_q!=0;
  assign error_o=error_q;
  assign logits_ready_o=rst_ni&&state_q!=IDLE&&!terminal_sealed_o;
  assign distance=producer_o-consumer_q;
  // ABI 1.2 stores startup in the metadata MSB. Reject an out-of-range
  // source frame before accepting it into the result FIFO; never truncate.
  assign bad_packet=window_end_i[31]||(!half_q&&logits_last_i)||(half_q&&
    (!logits_last_i||window_end_i!=window_q||startup_i!=startup_q||logits_data_i[63:32]!=0));
  always_comb begin
    // Final publication is the terminal snapshot point. Cancellation after
    // that point cannot rewrite a request already offered to the bus.
    incoming_error=terminal_sealed_o?32'd0:terminal_error_i;
    if(!terminal_sealed_o&&incoming_error==0&&abort_i)incoming_error=ERR_ABORTED;
    if(!terminal_sealed_o&&incoming_error==0&&logits_valid_i&&logits_ready_o) begin
      if(bad_packet)incoming_error=ERR_PROTOCOL;
      else if(count_q==DEPTH)incoming_error=ERR_RING_FULL;
    end
  end
  assign push=logits_valid_i&&logits_ready_o&&half_q&&!bad_packet&&
    error_q==0&&incoming_error==0&&count_q<DEPTH;
  assign pop=state_q==PUBLISH_WAIT&&rsp_valid_i&&rsp_resp_i==0;
  assign result_published_o=rst_ni&&pop;
  // Conservative occupancy based on the periodically refreshed consumer.
  assign result_pressure_o=result_published_o && (distance+32'd1 >= (slots_q>4 ? slots_q-4 : 1));
  assign clear_queue=state_q==RUN&&error_q!=0;
  assign record={startup_q,window_q[30:0],logits_data_i[31:0],low_q};
  always_comb begin
    req_valid_o=0;req_write_o=0;req_addr_o=0;req_beats_o=1;req_data_o=0;req_strb_o=0;
    rsp_ready_o=0;
    case(state_q)
      INIT_REQ: begin req_valid_o=1;req_addr_o=control_q;req_beats_o=2;end
      INIT_PUB: begin
        req_valid_o=1;req_write_o=1;req_addr_o=control_q+64'(CTRL_PRODUCER);req_beats_o=4;
        // Source START has not happened yet; do not publish a previous
        // session's retained I2S sequence as the new session's identity.
        req_data_o[31:0]=0;req_data_o[63:32]=STATUS_RUNNING;
        req_strb_o[31:0]=32'hffffffff;
      end
      POLL_REQ: begin req_valid_o=1;req_addr_o=control_q+64'(CTRL_CONSUMER);end
      DATA_REQ: begin
        req_valid_o=1;req_write_o=1;
        req_addr_o=ring_q+({32'b0,(producer_o&(slots_q-32'd1))}<<$clog2(RECORD_BYTES));
        req_beats_o=5'(RECORD_BEATS);req_data_o[RECORD_BITS-1:0]=fifo[rd_q];req_strb_o[RECORD_BYTES-1:0]='1;
      end
      PUBLISH_REQ: begin
        req_valid_o=1;req_write_o=1;req_addr_o=control_q+64'(CTRL_PRODUCER);
        req_data_o[31:0]=producer_o+32'd1;req_data_o[63:32]=STATUS_RUNNING;
        req_strb_o[7:0]=8'hff;
      end
      FINAL_REQ: begin
        req_valid_o=1;req_write_o=1;req_addr_o=control_q+64'(CTRL_PRODUCER);req_beats_o=4;
        req_data_o[255:0]=final_q;req_strb_o[31:0]=32'hffffffff;
      end
      INIT_WAIT,INIT_ACK,POLL_WAIT,DATA_WAIT,PUBLISH_WAIT,FINAL_WAIT:rsp_ready_o=1;
      default: begin end
    endcase
  end
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin
      state_q<=IDLE;ring_q<=0;control_q<=0;slots_q<=0;generation_q<=0;seq_q<=0;
      consumer_q<=0;producer_o<=0;error_q<=0;poll_q<=0;low_q<=0;window_q<=0;final_q<=0;
      half_q<=0;startup_q<=0;finish_q<=0;stop_q<=0;full_poll_q<=0;final_write_failed_o<=0;
      count_q<=0;wr_q<=0;rd_q<=0;
    end else begin
      if(state_q!=IDLE&&state_q!=DONE) begin
        if(poll_q<POLL_CYCLES-1) poll_q<=poll_q+32'd1;
        if(finish_i) finish_q<=1;
        if(incoming_error!=0&&error_q==0) error_q<=incoming_error;
        if(logits_valid_i&&logits_ready_o) begin
          half_q<=!logits_last_i;
          if(!half_q) begin low_q<=logits_data_i;window_q<=window_end_i;startup_q<=startup_i;end
        end
      end
      if(push) begin fifo[wr_q]<=record;wr_q<=wr_q+1'b1;end
      if(pop) rd_q<=rd_q+1'b1;
      if(clear_queue) begin count_q<=0;rd_q<=wr_q;end
      else case({push,pop})
        2'b10:count_q<=count_q+1'b1;
        2'b01:count_q<=count_q-1'b1;
        default:begin end
      endcase
      case(state_q)
        IDLE: if(begin_valid_i) begin
          ring_q<=ring_addr_i;control_q<=control_addr_i;slots_q<=ring_slots_i;
          generation_q<=generation_i;seq_q<=task_seq_i;consumer_q<=0;producer_o<=0;error_q<=0;
          count_q<=0;wr_q<=0;rd_q<=0;half_q<=0;finish_q<=0;stop_q<=0;poll_q<=0;full_poll_q<=0;
          final_write_failed_o<=0;
          state_q<=INIT_REQ;
        end
        INIT_REQ: if(req_ready_i) state_q<=INIT_WAIT;
        INIT_WAIT: if(rsp_valid_i) begin
          if(rsp_resp_i!=0) begin if(error_q==0&&incoming_error==0)error_q<=ERR_AXI;state_q<=DONE;end
          else if(rsp_data_i[31:0]!=generation_q||rsp_data_i[63:32]!=seq_q||rsp_data_i[127:64]!=0) begin
            if(error_q==0&&incoming_error==0)error_q<=ERR_IDENTITY;state_q<=DONE;
          end else state_q<=INIT_PUB;
        end
        INIT_PUB: if(req_ready_i) state_q<=INIT_ACK;
        INIT_ACK: if(rsp_valid_i) begin
          if(rsp_resp_i!=0) begin if(error_q==0&&incoming_error==0)error_q<=ERR_AXI;state_q<=DONE;end else state_q<=RUN;
        end
        RUN: begin
          // Freeze the complete publication before offering a request. Later
          // input changes or bus stalls cannot change an offered AXI payload.
          final_q[(CTRL_PRODUCER-CTRL_PRODUCER)*8+:32]<=producer_o;
          final_q[(CTRL_STATUS-CTRL_PRODUCER)*8+:32]<=(error_q==0&&incoming_error==0)?STATUS_STOPPED:
            (((error_q!=0?error_q:incoming_error)==ERR_ABORTED)?STATUS_ABORTED:STATUS_FAILED);
          final_q[(CTRL_SAMPLES-CTRL_PRODUCER)*8+:32]<=samples_i[31:0];final_q[(CTRL_I2S_SEQ-CTRL_PRODUCER)*8+:32]<=i2s_seq_i;
          final_q[(CTRL_SAMPLES_HI-CTRL_PRODUCER)*8+:32]<=samples_i[63:32];final_q[(CTRL_I2S_SLOTS_LO-CTRL_PRODUCER)*8+:32]<=retired_slots_i[31:0];
          final_q[(CTRL_I2S_SLOTS_HI-CTRL_PRODUCER)*8+:32]<=retired_slots_i[63:32];final_q[(CTRL_ERROR-CTRL_PRODUCER)*8+:32]<=error_q!=0?error_q:incoming_error;
          // finish means the producer has drained. A malformed or aborted
          // partial packet must not wait forever for a second beat.
          if(error_q!=0||incoming_error!=0) begin
            if(finish_q)begin half_q<=0;state_q<=FINAL_REQ;end
          end
          else if(poll_q==POLL_CYCLES-1) begin full_poll_q<=0;state_q<=POLL_REQ;poll_q<=0;end
          else if(count_q!=0) begin
            if(distance<slots_q) state_q<=DATA_REQ;
            else begin full_poll_q<=1;state_q<=POLL_REQ;end
          end else if(finish_q) begin
            if(half_q)begin error_q<=ERR_PROTOCOL;half_q<=0;end
            else state_q<=FINAL_REQ;
          end
        end
        POLL_REQ: if(req_ready_i) state_q<=POLL_WAIT;
        POLL_WAIT: if(rsp_valid_i) begin
          poll_q<=0;
          if(rsp_resp_i!=0) begin if(error_q==0&&incoming_error==0)error_q<=ERR_AXI;end
          else if((producer_o-rsp_data_i[31:0])>slots_q||rsp_data_i[63:32]>1||
                  (rsp_data_i[31:0]-consumer_q)>(producer_o-consumer_q)) begin
            if(error_q==0&&incoming_error==0)error_q<=ERR_PROTOCOL;
          end
          else begin
            consumer_q<=rsp_data_i[31:0];
            if(rsp_data_i[63:32]==1) stop_q<=1;
            if(full_poll_q&&(producer_o-rsp_data_i[31:0])==slots_q&&error_q==0&&incoming_error==0) error_q<=ERR_RING_FULL;
          end
          state_q<=RUN;
        end
        DATA_REQ: if(req_ready_i) state_q<=DATA_WAIT;
        DATA_WAIT: if(rsp_valid_i) begin
          if(rsp_resp_i!=0) begin if(error_q==0&&incoming_error==0)error_q<=ERR_AXI;state_q<=RUN;end
          else state_q<=PUBLISH_REQ;
        end
        PUBLISH_REQ: if(req_ready_i) state_q<=PUBLISH_WAIT;
        PUBLISH_WAIT: if(rsp_valid_i) begin
          if(rsp_resp_i!=0) begin if(error_q==0&&incoming_error==0)error_q<=ERR_AXI;end
          else producer_o<=producer_o+32'd1;
          state_q<=RUN;
        end
        FINAL_REQ: if(req_ready_i) state_q<=FINAL_WAIT;
        FINAL_WAIT: if(rsp_valid_i) begin
          // Publication failure is a transport failure of the result itself.
          // It must remain visible even if the sealed payload records an
          // earlier PCM/ABORT cause. That memory copy is no longer trusted.
          if(rsp_resp_i!=0)begin error_q<=ERR_AXI;final_write_failed_o<=1;end
          state_q<=DONE;
        end
        DONE: if(done_ready_i) state_q<=IDLE;
        default: state_q<=IDLE;
      endcase
    end
  end
endmodule
