`timescale 1ns/1ps
// One outstanding AXI-Lite operation. No timeout fabricates retirement.
module kws_soc_ctrl_master #(
  parameter bit PER_CLK_GATING_ENABLE = 1'b0,
  parameter bit PER_ATTR_CONFIG_VALID = 1'b0,
  parameter logic [31:0] PER_CG_MASK = 32'hffff_ffff,
  parameter logic [15:0] PER_RESOURCE_MASK = 16'hffff,
  parameter logic [31:0] UDMA_ACTIVE_SLOT_MASK = 32'hffff_ffff,
  parameter integer N_UDMA_PERIPHS = 32
) (
  input logic clk_i,rst_ni,
  input logic req_valid_i,output logic req_ready_o,input logic req_write_i,
  input logic [31:0] req_addr_i,req_data_i,
  output logic rsp_valid_o,input logic rsp_ready_i,
  output logic [31:0] rsp_data_o,output logic [1:0] rsp_resp_o,
  output logic idle_o,
  input logic per_clk_ready_i,
  output logic per_wake_req_o,
  output logic [31:0] awaddr_o,wdata_o,araddr_o,
  output logic [3:0] wstrb_o,
  output logic awvalid_o,wvalid_o,arvalid_o,bready_o,rready_o,
  input logic awready_i,wready_i,arready_i,bvalid_i,rvalid_i,
  input logic [1:0] bresp_i,rresp_i,input logic [31:0] rdata_i
);
  typedef enum logic [2:0] {IDLE,WRITE,WRITE_RESP,READ,READ_RESP,DONE,WAIT_PER} state_t;
  state_t state_q;
  logic [31:0] addr_q,data_q;
  logic aw_done_q,w_done_q;
  logic write_q,per_wake_q,req_needs_per;
  integer udma_slot;

  // Classify only the request accepted in IDLE; the retained wake bit belongs
  // to that operation through its AXI response and internal response retirement.
  // Resource bits and physical uDMA leaf clock slots are different namespaces.
  always_comb begin
    req_needs_per = 1'b0;
    udma_slot = int'(req_addr_i[11:7]);
    if (PER_CLK_GATING_ENABLE) begin
      if (req_addr_i[31:12] == 20'h1a102) begin
        if (!PER_ATTR_CONFIG_VALID) req_needs_per = 1'b1;
        else if (udma_slot == 0) begin
          // This replaces the entire CG vector. Without old CG state, a zero
          // new PER mask may still be clearing an enabled PER leaf.
          req_needs_per = req_write_i && req_addr_i[11:0] == 12'h000 && (|PER_CG_MASK);
        end else if (udma_slot <= N_UDMA_PERIPHS &&
                     UDMA_ACTIVE_SLOT_MASK[udma_slot-1]) begin
          req_needs_per = PER_CG_MASK[udma_slot-1];
        end
        // Inactive/out-of-range slots still reach the target's error decoder.
      end else if (req_write_i && req_addr_i[31:12] == 20'h1a107) begin
        case (req_addr_i[11:0])
          12'h044, 12'h048, 12'h080, 12'h084:
            req_needs_per = !PER_ATTR_CONFIG_VALID ||
                ((req_data_i[31:16] == 0) && (|(req_data_i[15:0] & PER_RESOURCE_MASK)));
          12'h400, 12'h404, 12'h420, 12'h424:
            req_needs_per = !PER_ATTR_CONFIG_VALID || (|(req_data_i & PER_CG_MASK));
          default: req_needs_per = 1'b0;
        endcase
      end
    end
  end
  assign per_wake_req_o = rst_ni && per_wake_q;
  assign idle_o=state_q==IDLE;
  assign req_ready_o=rst_ni&&idle_o;
  assign rsp_valid_o=rst_ni&&state_q==DONE;
  assign awaddr_o=addr_q;assign araddr_o=addr_q;assign wdata_o=data_q;
  assign wstrb_o=4'hf;
  assign awvalid_o=rst_ni&&state_q==WRITE&&!aw_done_q;
  assign wvalid_o=rst_ni&&state_q==WRITE&&!w_done_q;
  assign arvalid_o=rst_ni&&state_q==READ;
  assign bready_o=rst_ni&&state_q==WRITE_RESP;
  assign rready_o=rst_ni&&state_q==READ_RESP;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin
      state_q<=IDLE;addr_q<=0;data_q<=0;aw_done_q<=0;w_done_q<=0;rsp_data_o<=0;rsp_resp_o<=0;
      write_q<=0;per_wake_q<=0;
    end else case(state_q)
      IDLE: if(req_valid_i) begin
        addr_q<=req_addr_i;data_q<=req_data_i;aw_done_q<=0;w_done_q<=0;
        rsp_data_o<=0;rsp_resp_o<=0;
        if(req_addr_i[1:0]!=0) begin rsp_resp_o<=2'b10;state_q<=DONE;end
        else if(req_needs_per) begin
          write_q<=req_write_i;per_wake_q<=1'b1;state_q<=WAIT_PER;
        end else state_q<=req_write_i?WRITE:READ;
      end
      // Always issue wake for a full SYS request cycle before sampling ready.
      WAIT_PER: if(per_clk_ready_i) state_q<=write_q?WRITE:READ;
      WRITE: begin
        if(awvalid_o&&awready_i) aw_done_q<=1;
        if(wvalid_o&&wready_i) w_done_q<=1;
        if((aw_done_q||awready_i)&&(w_done_q||wready_i)) state_q<=WRITE_RESP;
      end
      WRITE_RESP: if(bvalid_i) begin rsp_resp_o<=bresp_i;state_q<=DONE;end
      READ: if(arready_i) state_q<=READ_RESP;
      READ_RESP: if(rvalid_i) begin rsp_data_o<=rdata_i;rsp_resp_o<=rresp_i;state_q<=DONE;end
      DONE: if(rsp_ready_i) begin per_wake_q<=1'b0;state_q<=IDLE;end
      default: state_q<=IDLE;
    endcase
  end
endmodule
