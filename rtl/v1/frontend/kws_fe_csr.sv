`timescale 1ns/1ps
// Frozen-profile FE CSR endpoint. Neutral request channel pairs with the
// existing AXI-Lite adapter. Window 0x900..0x9cc; no NPU CSR changes.
// RESET/FLUSH must include the FE and the external AXI response domain.
module kws_fe_csr(
  input logic clk_i,rst_ni,flush_i,
  input logic req_valid_i,output logic req_ready_o,input logic req_write_i,
  input logic [11:0] req_addr_i,input logic [31:0] req_wdata_i,input logic [3:0] req_wstrb_i,
  output logic rsp_valid_o,input logic rsp_ready_i,
  output logic [31:0] rsp_rdata_o,output logic rsp_error_o,
  output logic cfg_valid_o,input logic cfg_ready_i,output logic [2:0] cfg_index_o,
  output logic [127:0] cfg_data_o,input logic cfg_error_i,
  output logic job_valid_o,input logic job_ready_i,
  output logic [63:0] pcm_base_o,feature_base_o,output logic [15:0] epoch_o,
  output logic abort_o,input logic fe_busy_i,done_valid_i,output logic done_ready_o,
  input logic [1:0] status_i,input logic [7:0] detail_i,
  input logic [63:0] error_address_i,input logic [15:0] done_epoch_i,
  input logic feature_valid_i,axi_outstanding_i,poisoned_i,
  output logic irq_o,busy_o,feature_valid_o,init_done_o
);
  logic [2:0] init_index_q;
  logic init_error_q,pending_q,active_q,cancel_q,result_valid_q,irq_enable_q,irq_pending_q;
  logic [63:0] pcm_q,feature_q,error_address_q;
  logic [15:0] epoch_q,result_epoch_q;
  logic [1:0] result_status_q;logic [7:0] result_detail_q;
  logic [31:0] read_c,write_bits_c;
  logic error_c,abort_cmd;
  logic [127:0] read_descriptor_c;
  wire enabled=rst_ni&&!flush_i;
  wire request_fire=req_valid_i&&req_ready_o;
  wire result_fire=done_valid_i&&done_ready_o;
  wire locked=busy_o||result_valid_q||irq_pending_q;
  function automatic [31:0] merge_bytes(input logic [31:0] old_value,data,input logic [3:0] strb);
    logic [31:0] v;
    begin v=old_value;for(integer k=0;k<4;k++) if(strb[k]) v[k*8+:8]=data[k*8+:8];merge_bytes=v;end
  endfunction
  function automatic [127:0] descriptor(input logic [2:0] i);
    logic [127:0] d;
    begin
      d=0;d[15:8]=1;
      case(i)
        0:begin d[7:0]=1;d[31:28]=1;d[79:64]=480;d[87:80]=1;end
        1:begin d[7:0]=2;d[27:24]=1;d[31:28]=1;d[79:64]=512;d[87:80]=2;end
        2:begin d[7:0]=3;d[27:24]=1;d[31:28]=2;d[79:64]=257;end
        3:begin d[7:0]=4;d[27:24]=2;d[31:28]=3;d[79:64]=493;d[87:80]=3;end
        4:begin d[7:0]=5;d[23:16]=1;d[27:24]=3;d[31:28]=4;d[79:64]=40;d[87:80]=4;d[95:88]=1;end
        default:d=0;
      endcase
      descriptor=d;
    end
  endfunction
  assign req_ready_o=enabled&&(!rsp_valid_o||rsp_ready_i);
  assign init_done_o=enabled&&init_index_q==6&&!init_error_q;
  assign cfg_valid_o=enabled&&init_index_q<5&&!init_error_q;
  assign cfg_index_o=init_index_q;
  assign cfg_data_o=descriptor(init_index_q);
  assign job_valid_o=enabled&&pending_q;
  assign done_ready_o=enabled&&active_q&&!pending_q&&!result_valid_q;
  assign busy_o=enabled&&(!init_done_o||pending_q||active_q||fe_busy_i);
  assign feature_valid_o=enabled&&result_valid_q&&result_status_q==0&&feature_valid_i&&!busy_o;
  assign irq_o=enabled&&irq_enable_q&&irq_pending_q;
  // Same-edge abort reaches FE before its terminal B decision; retain through
  // request backpressure until the accepted job returns a terminal result.
  // ABORT does not need the generic read/START/CLEAR error mux on its
  // same-edge path. Keep the exact-case and procedural-if shape below:
  // req_write=X skips write legality, and if(X) does not assert an error,
  // just as in the unchanged response decoder. A direct logical AND of
  // negated status inputs would change those four-state semantics.
  always_comb begin
    abort_cmd=1'b0;
    case(req_addr_i)
      12'h904: begin
        abort_cmd=request_fire&&req_write_i&&(write_bits_c==32'd2);
        if(req_write_i) begin
          case(write_bits_c)
            32'd2: if(!active_q||done_valid_i||poisoned_i) abort_cmd=1'b0;
            default: abort_cmd=1'b0;
          endcase
        end
      end
      default: begin end
    endcase
  end
  assign abort_o=enabled&&active_q&&(cancel_q||abort_cmd);
  always_comb begin
    write_bits_c=merge_bytes(32'd0,req_wdata_i,req_wstrb_i);
    read_descriptor_c=descriptor(req_addr_i[6:4]);
    read_c=0;error_c=0;
    case(req_addr_i)
      12'h900:read_c=32'h00010000;
      12'h904:read_c=0;
      12'h908:begin
        read_c[0]=busy_o;read_c[1]=result_valid_q;
        read_c[2]=result_valid_q&&(result_status_q==2||result_status_q==3);
        read_c[3]=result_valid_q&&result_status_q==1;
        read_c[4]=feature_valid_o;read_c[5]=poisoned_i;read_c[6]=axi_outstanding_i;
        read_c[7]=init_error_q;read_c[8]=init_done_o;
        read_c[9]=init_done_o&&!locked&&job_ready_i;read_c[10]=active_q&&cancel_q;
      end
      12'h90c:begin read_c[1:0]=result_status_q;read_c[15:8]=result_detail_q;end
      12'h910:read_c[0]=irq_enable_q;
      12'h914:read_c[0]=irq_pending_q;
      12'h918:read_c=pcm_q[31:0];
      12'h91c:read_c=pcm_q[63:32];
      12'h920:read_c=feature_q[31:0];
      12'h924:read_c=feature_q[63:32];
      12'h928:read_c={16'd0,epoch_q};
      12'h92c:read_c={16'd0,result_epoch_q};
      12'h930:read_c=error_address_q[31:0];
      12'h934:read_c=error_address_q[63:32];
      12'h938:read_c=32'd1233805362;
      12'h93c:read_c=32'd47;
      12'h940:read_c=32'd101;
      12'h944:read_c=32'd32000;
      12'h948:read_c=32'd4040;
      12'h94c:read_c=32'd5;
      12'h950:read_c=32'h4b574645;
      default:begin
        if(req_addr_i>=12'h980&&req_addr_i<=12'h9cc&&req_addr_i[1:0]==0)
          read_c=read_descriptor_c[32*req_addr_i[3:2]+:32];
        else error_c=1;
      end
    endcase
    if(req_write_i) begin
      error_c=0;
      case(req_addr_i)
        12'h904:begin
          case(write_bits_c)
            0:begin end
            1:if(locked||!init_done_o||!job_ready_i) error_c=1;
            2:if(!active_q||done_valid_i||poisoned_i) error_c=1;
            4:if(busy_o) error_c=1;
            default:error_c=1;
          endcase
        end
        12'h910,12'h914:if(|write_bits_c[31:1]) error_c=1;
        12'h918,12'h91c,12'h920,12'h924:if((|req_wstrb_i)&&locked) error_c=1;
        12'h928:if((|write_bits_c[31:16])||((|req_wstrb_i)&&locked)) error_c=1;
        default:error_c=1; // Read-only and unknown offsets reject even WSTRB=0.
      endcase
    end
    if(req_addr_i[1:0]!=0) error_c=1;
  end
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin
      init_index_q<=0;init_error_q<=0;pending_q<=0;active_q<=0;cancel_q<=0;
      result_valid_q<=0;irq_enable_q<=0;irq_pending_q<=0;
      pcm_q<=0;feature_q<=0;epoch_q<=0;
      pcm_base_o<=0;feature_base_o<=0;epoch_o<=0;
      result_status_q<=0;result_detail_q<=0;result_epoch_q<=0;error_address_q<=0;
      rsp_valid_o<=0;rsp_rdata_o<=0;rsp_error_o<=0;
    end else if(flush_i) begin
      // Staging addresses, epoch and IRQ mask survive common flush, not reset.
      init_index_q<=0;init_error_q<=0;pending_q<=0;active_q<=0;cancel_q<=0;
      result_valid_q<=0;irq_pending_q<=0;
      result_status_q<=0;result_detail_q<=0;result_epoch_q<=0;error_address_q<=0;
      rsp_valid_o<=0;rsp_rdata_o<=0;rsp_error_o<=0;
    end else begin
      if(cfg_valid_o&&cfg_ready_i) init_index_q<=init_index_q+1'b1;
      // One settle edge after descriptor 4 to observe registered cfg_error.
      if(init_index_q==5) init_index_q<=6;
      if(cfg_error_i) init_error_q<=1;
      if(job_valid_o&&job_ready_i) pending_q<=0;
      if(rsp_valid_o&&rsp_ready_i) rsp_valid_o<=0;
      if(request_fire) begin
        rsp_valid_o<=1;rsp_rdata_o<=req_write_i?32'd0:read_c;rsp_error_o<=error_c;
        if(req_write_i&&!error_c) begin
          case(req_addr_i)
            12'h904:case(write_bits_c)
              1:begin
                pcm_base_o<=pcm_q;feature_base_o<=feature_q;epoch_o<=epoch_q;
                pending_q<=1;active_q<=1;cancel_q<=0;
              end
              2:cancel_q<=1;
              4:begin result_valid_q<=0;result_status_q<=0;result_detail_q<=0;result_epoch_q<=0;error_address_q<=0;end
              default:begin end
            endcase
            12'h910:if(req_wstrb_i[0]) irq_enable_q<=req_wdata_i[0];
            12'h914:if(write_bits_c[0]) irq_pending_q<=0;
            12'h918:pcm_q[31:0]<=merge_bytes(pcm_q[31:0],req_wdata_i,req_wstrb_i);
            12'h91c:pcm_q[63:32]<=merge_bytes(pcm_q[63:32],req_wdata_i,req_wstrb_i);
            12'h920:feature_q[31:0]<=merge_bytes(feature_q[31:0],req_wdata_i,req_wstrb_i);
            12'h924:feature_q[63:32]<=merge_bytes(feature_q[63:32],req_wdata_i,req_wstrb_i);
            12'h928:begin
              if(req_wstrb_i[0]) epoch_q[7:0]<=req_wdata_i[7:0];
              if(req_wstrb_i[1]) epoch_q[15:8]<=req_wdata_i[15:8];
            end
            default:begin end
          endcase
        end
      end
      // Completion wins same-edge IRQ W1C. Payload remains until idle CLEAR.
      if(result_fire) begin
        result_valid_q<=1;irq_pending_q<=1;active_q<=0;cancel_q<=0;
        result_status_q<=status_i;result_detail_q<=detail_i;
        result_epoch_q<=done_epoch_i;error_address_q<=error_address_i;
      end
    end
  end
endmodule

