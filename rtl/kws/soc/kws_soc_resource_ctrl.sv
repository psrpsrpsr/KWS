`timescale 1ns/1ps
// Direct-I2S resource lifecycle. Peripheral addresses are build parameters,
// independent of the resource bitmap. AXI commands are never retried on error.
module kws_soc_resource_ctrl #(
  parameter logic [31:0] MANAGER_BASE=32'h1a107000,
  parameter integer I2S_PER_ID=3
) (
  input logic clk_i,rst_ni,
  input logic begin_i,run_i,stop_i,release_i,quiesce_i,reclaim_i,
  input logic [31:0] clkcfg_i,
  output logic configured_o,started_o,stopped_o,done_o,idle_o,
  output logic [31:0] source_seq_o,error_o,
  output logic [63:0] source_count_o,
  output logic req_valid_o,input logic req_ready_i,output logic req_write_o,
  output logic [31:0] req_addr_o,req_data_o,
  input logic rsp_valid_i,output logic rsp_ready_o,
  input logic [31:0] rsp_data_i,input logic [1:0] rsp_resp_i
);
  import kws_soc_pkg::*;
  localparam logic [31:0] I2S_BASE=32'h1a102080+32'(I2S_PER_ID*128);
  logic [5:0] step_q;
  logic waiting_q,active_q,claimed_q,stop_q,reclaim_q,offered_q;
  logic unclaimed_reclaim_q;
  logic [1:0] event_q;
  logic event_supported_q;
  logic [31:0] claim_seq_q,clkcfg_q;
  logic [31:0] event_recover_op_q;
  logic issue,write_cmd;
  logic [31:0] address,data;
  assign idle_o=!active_q;
  assign req_valid_o=rst_ni&&active_q&&!waiting_q&&issue;
  assign req_write_o=write_cmd;assign req_addr_o=address;assign req_data_o=data;
  assign rsp_ready_o=rst_ni&&waiting_q;
  always_comb begin
    issue=1;write_cmd=0;address=0;data=0;
    case(step_q)
      0:address=MANAGER_BASE+32'h90;
      1:begin issue=offered_q||!(reclaim_q||reclaim_i);write_cmd=1;address=MANAGER_BASE+32'h80;data=I2S_RESOURCE_MASK;end
      2:address=MANAGER_BASE+32'h90;
      3:address=MANAGER_BASE+32'h8c;
      4:address=MANAGER_BASE+32'h88;
      5:begin write_cmd=1;address=I2S_BASE+32'h28;data=32'h00001f00;end
      6:begin write_cmd=1;address=I2S_BASE+32'h2c;end
      7:begin write_cmd=1;address=I2S_BASE+32'h30;end
      8:begin write_cmd=1;address=I2S_BASE+32'h34;end
      9:begin write_cmd=1;address=I2S_BASE+32'h20;data=clkcfg_q;end
      10:begin write_cmd=1;address=I2S_BASE+32'h24;data=32'h80001f00;end
      11,21:begin write_cmd=1;address=MANAGER_BASE+32'h200;data=32'(I2S_PER_ID*4)+{30'b0,event_q};end
      12,22:address=MANAGER_BASE+32'h204;
      13:begin issue=offered_q||!(stop_q||stop_i||quiesce_i);write_cmd=1;address=MANAGER_BASE+32'h208;data=1;end
      14,24,32:address=MANAGER_BASE+32'h20c;
      31:begin write_cmd=1;address=MANAGER_BASE+32'h208;data=event_recover_op_q;end
      15:begin issue=offered_q||(run_i&&!stop_q&&!stop_i&&!quiesce_i);write_cmd=1;address=I2S_BASE+32'h50;data=1;end
      16:address=I2S_BASE+32'h5c;
      17,20,28,29:issue=0;
      18:begin write_cmd=1;address=I2S_BASE+32'h48;data=1;end
      19:address=I2S_BASE+32'h54;
      30:address=I2S_BASE+I2S_COUNT_LO;
      33:address=I2S_BASE+I2S_COUNT_HI;
      23:begin write_cmd=1;address=MANAGER_BASE+32'h208;data=2;end
      25:begin issue=offered_q||!(reclaim_q||reclaim_i);write_cmd=1;address=MANAGER_BASE+32'h84;data=I2S_RESOURCE_MASK;end
      26:address=MANAGER_BASE+32'h8c;
      27:address=MANAGER_BASE+32'h88;
      default:issue=0;
    endcase
  end
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin
      step_q<=0;waiting_q<=0;active_q<=0;claimed_q<=0;stop_q<=0;reclaim_q<=0;offered_q<=0;unclaimed_reclaim_q<=0;
      event_q<=0;event_supported_q<=0;claim_seq_q<=0;clkcfg_q<=0;source_seq_o<=0;event_recover_op_q<=0;
      configured_o<=0;started_o<=0;stopped_o<=0;done_o<=0;error_o<=0;source_count_o<=0;
    end else begin
      if(!active_q&&begin_i) begin
        active_q<=1;step_q<=0;waiting_q<=0;claimed_q<=0;stop_q<=0;reclaim_q<=0;unclaimed_reclaim_q<=0;
        event_q<=0;claim_seq_q<=0;clkcfg_q<=clkcfg_i;source_seq_o<=0;
        configured_o<=0;started_o<=0;stopped_o<=0;done_o<=0;error_o<=0;source_count_o<=0;
      end
      if(active_q) begin
        if(stop_i||quiesce_i)stop_q<=1;
        if(reclaim_i)reclaim_q<=1;
        if(req_valid_o&&!req_ready_i)offered_q<=1;
        if(req_valid_o&&req_ready_i)begin waiting_q<=1;offered_q<=0;end
        // Only change the command step after the accepted operation retires.
        if(waiting_q&&rsp_valid_i) begin
          waiting_q<=0;
          if(rsp_resp_i!=0) begin
            error_o<=ERR_RESOURCE;
            // Ownership after a failed side-effect command is not inferred.
            // Stay isolated until system reset instead of fabricating idle/ACK.
            step_q<=29;
          end else case(step_q)
            0:begin
              claim_seq_q<=rsp_data_i;
              if(reclaim_q||reclaim_i)begin stopped_o<=1;step_q<=28;end
              else step_q<=1;
            end
            1:step_q<=2;
            2:if(rsp_data_i==claim_seq_q+32'd1)step_q<=3;
              else if((reclaim_q||reclaim_i)&&rsp_data_i==claim_seq_q)begin
                // SoC may retire an already offered CLAIM as a no-op when
                // CPU reclaim won while the resource was still reserved.
                // Confirm absence of ownership; do not infer it from ACK.
                unclaimed_reclaim_q<=1;step_q<=4;
              end else begin error_o<=ERR_RESOURCE;step_q<=29;end
            3:if(rsp_data_i!=0)begin error_o<=ERR_RESOURCE;stopped_o<=1;step_q<=28;end else begin claimed_q<=1;step_q<=4;end
            4:if(unclaimed_reclaim_q)begin
                if((rsp_data_i&I2S_RESOURCE_MASK)==0)begin stopped_o<=1;step_q<=28;end
                else begin error_o<=ERR_RESOURCE;step_q<=29;end
              end else if((rsp_data_i&I2S_RESOURCE_MASK)==0)begin error_o<=ERR_RESOURCE;step_q<=29;end
              else step_q<=5;
            5,6,7,8,9:step_q<=step_q+1'b1;
            10:begin event_q<=0;step_q<=11;end
            11:step_q<=12;
            12:begin
              event_supported_q<=rsp_data_i[10];
              if(rsp_data_i[10])step_q<=13;
              else if(event_q==3)begin configured_o<=1;step_q<=15;end
              else begin event_q<=event_q+1'b1;step_q<=11;end
            end
            13:step_q<=14;
            14:if(rsp_data_i!=0)begin
                if(reclaim_q||reclaim_i)step_q<=18;
                else begin error_o<=ERR_RESOURCE;step_q<=29;end
              end
              else if(event_q==3)begin configured_o<=1;step_q<=15;end
              else begin event_q<=event_q+1'b1;step_q<=11;end
            15:step_q<=16;
            16:begin source_seq_o<=rsp_data_i;started_o<=1;step_q<=17;end
            18:step_q<=19;
            19:if(!rsp_data_i[0])step_q<=30;
            // Both words belong to the stopped source snapshot. Do not expose
            // stopped_o until the high word has retired successfully.
            30:begin source_count_o[31:0]<=started_o?rsp_data_i:32'd0;step_q<=33;end
            33:begin source_count_o[63:32]<=started_o?rsp_data_i:32'd0;stopped_o<=1;step_q<=20;end
            21:step_q<=22;
            22:begin
              event_supported_q<=rsp_data_i[10];
              if(rsp_data_i[8])begin error_o<=ERR_RESOURCE;step_q<=29;end
              // An early cancellation can leave an owned event unsubscribed.
              // Under CPU freeze, SUBSCRIBE is forbidden; after source retirement
              // the collector permits FLUSH instead. Never wait on an event that
              // cannot be delivered to event_ready.
              else if(rsp_data_i[10]&&!rsp_data_i[9]&&rsp_data_i[7:0]!=0)begin
                event_recover_op_q<=(reclaim_q||reclaim_i)?32'd4:32'd1;step_q<=31;
              end
              if(rsp_data_i[7:0]==0&&!rsp_data_i[8]) begin
                if(rsp_data_i[10])step_q<=23;
                else if(event_q==3)step_q<=25;
                else begin event_q<=event_q+1'b1;step_q<=21;end
              end
            end
            23:step_q<=24;
            24:if(rsp_data_i!=0)begin error_o<=ERR_RESOURCE;step_q<=29;end
              else if(event_q==3)step_q<=25;
              else begin event_q<=event_q+1'b1;step_q<=21;end
            // CPU RECLAIM can race a RELEASE already offered to the control
            // bus. Retire that response, then stop polling ownership: the
            // manager cannot clear it until this backend acknowledges drain.
            25:step_q<=(reclaim_q||reclaim_i)?6'd28:6'd26;
            26:if(reclaim_q||reclaim_i)step_q<=28;
              else if(rsp_data_i==0)step_q<=27;
              else if(rsp_data_i!=1)begin error_o<=ERR_RESOURCE;step_q<=29;end
            27:if(reclaim_q||reclaim_i)step_q<=28;
              else if((rsp_data_i&I2S_RESOURCE_MASK)==0)begin claimed_q<=0;step_q<=28;end
            31:step_q<=32;
            32:if(rsp_data_i==0)step_q<=22;
              else if((reclaim_q||reclaim_i)&&event_recover_op_q==1)begin event_recover_op_q<=4;step_q<=31;end
              else begin error_o<=ERR_RESOURCE;step_q<=29;end
            default:begin end
          endcase
          // Finish the current command before switching to source shutdown.
          if(rsp_resp_i==0 && step_q>=4 && step_q<=14 &&
             (stop_q||stop_i||quiesce_i) &&
             !(step_q==4&&(unclaimed_reclaim_q||(rsp_data_i&I2S_RESOURCE_MASK)==0)) &&
             !(step_q==14&&rsp_data_i!=0)) step_q<=18;
        end
        if(!waiting_q&&!offered_q&&!(req_valid_o&&req_ready_i)) begin
          if(step_q==1&&(reclaim_q||reclaim_i))begin stopped_o<=1;step_q<=28;end
          if(step_q==15&&(stop_q||stop_i||quiesce_i))step_q<=18;
          if(step_q==13&&(stop_q||stop_i||quiesce_i))step_q<=18;
          if(step_q==17&&(stop_q||stop_i||quiesce_i))step_q<=18;
          if(step_q==20&&release_i)begin event_q<=0;step_q<=21;end
          if(step_q==25&&(reclaim_q||reclaim_i))step_q<=28;
          if(step_q==28)begin done_o<=1;active_q<=0;end
        end
      end
    end
  end
endmodule
