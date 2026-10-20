`timescale 1ns/1ps
// Fixed FE-v0.1 program, validated in full before issuing any operator.
module kws_fe_sequencer(
  input logic clk_i,rst_ni,flush_i,abort_i,
  input logic cfg_valid_i,output logic cfg_ready_o,input logic [2:0] cfg_index_i,
  input logic [127:0] cfg_data_i,output logic cfg_error_o,
  input logic cmd_valid_i,output logic cmd_ready_o,input logic [15:0] epoch_i,
  input logic [3:0] descriptor_count_i,input logic [7:0] frame_count_i,
  input logic [31:0] multiplier_i,input logic [5:0] shift_i,input logic resources_ready_i,
  output logic busy_o,done_valid_o,input logic done_ready_i,
  output logic [1:0] status_o,output logic [15:0] epoch_o,output logic [8:0] retired_o,
  output logic op_valid_o,input logic op_ready_i,output logic op_abort_o,
  output logic [2:0] opcode_o,output logic [6:0] frame_o,
  input logic op_done_valid_i,output logic op_done_ready_o,input logic [1:0] op_status_i,
  input logic [15:0] op_epoch_i,input logic [6:0] op_frame_i,input logic [2:0] op_opcode_i
);
  typedef enum logic [2:0] {IDLE,FETCH,CHECK,ISSUE,WAIT_OP,ADVANCE,RESULT} state_t;
  state_t state_q;
  logic [127:0] program_q[0:4],descriptor_q;
  logic [4:0] loaded_q;
  logic [2:0] validate_q,pc_q,opcodes_q[0:4];
  logic cancel_q;
  wire active=rst_ni&&!flush_i;
  function automatic [127:0] canonical(input logic [2:0] index);
    logic [127:0] d;
    begin
      d=0;d[15:8]=1;
      case(index)
        0: begin d[7:0]=1;d[31:28]=1;d[79:64]=480;d[87:80]=1;end
        1: begin d[7:0]=2;d[27:24]=1;d[31:28]=1;d[79:64]=512;d[87:80]=2;end
        2: begin d[7:0]=3;d[27:24]=1;d[31:28]=2;d[79:64]=257;end
        3: begin d[7:0]=4;d[27:24]=2;d[31:28]=3;d[79:64]=493;d[87:80]=3;end
        4: begin d[7:0]=5;d[23:16]=1;d[27:24]=3;d[31:28]=4;d[79:64]=40;d[87:80]=4;d[95:88]=1;end
        default: d=0;
      endcase
      canonical=d;
    end
  endfunction
  assign cmd_ready_o=active&&state_q==IDLE;
  assign cfg_ready_o=active&&state_q==IDLE&&!cmd_valid_i;
  assign busy_o=state_q!=IDLE;assign done_valid_o=active&&state_q==RESULT;
  assign op_valid_o=active&&state_q==ISSUE;
  assign op_done_ready_o=active&&state_q==WAIT_OP;
  assign op_abort_o=active&&(state_q==ISSUE||state_q==WAIT_OP)&&(cancel_q||abort_i);
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin state_q<=IDLE;loaded_q<=0;cfg_error_o<=0;cancel_q<=0;status_o<=0;epoch_o<=0;retired_o<=0;opcode_o<=0;frame_o<=0;end
    else if(flush_i) begin state_q<=IDLE;cancel_q<=0;cfg_error_o<=0;status_o<=0;retired_o<=0;opcode_o<=0;end
    else begin
      cfg_error_o<=0;
      if(cfg_valid_i&&cfg_ready_o) begin
        if(cfg_index_i<5) begin program_q[cfg_index_i]<=cfg_data_i;loaded_q[cfg_index_i]<=1;end
        else cfg_error_o<=1;
      end
      if(abort_i&&state_q!=IDLE&&state_q!=RESULT) cancel_q<=1;
      case(state_q)
        IDLE: if(cmd_valid_i) begin
          epoch_o<=epoch_i;frame_o<=0;retired_o<=0;validate_q<=0;pc_q<=0;cancel_q<=0;opcode_o<=0;
          if(loaded_q!=5'b11111||descriptor_count_i!=5||frame_count_i!=101||multiplier_i!=32'd1233805362||shift_i!=47||!resources_ready_i) begin
            status_o<=3;state_q<=RESULT;
          end else begin status_o<=0;state_q<=FETCH;end
        end
        FETCH: begin
          if(cancel_q||abort_i) begin status_o<=1;state_q<=RESULT;end
          else begin descriptor_q<=program_q[validate_q];state_q<=CHECK;end
        end
        CHECK: begin
          if(descriptor_q!=canonical(validate_q)) begin status_o<=3;state_q<=RESULT;end
          else if(cancel_q||abort_i) begin status_o<=1;state_q<=RESULT;end
          else begin
            opcodes_q[validate_q]<=descriptor_q[2:0];
            if(validate_q==4) begin opcode_o<=opcodes_q[0];state_q<=ISSUE;end
            else begin validate_q<=validate_q+3'd1;state_q<=FETCH;end
          end
        end
        ISSUE: if(op_ready_i) state_q<=WAIT_OP;
        WAIT_OP: if(op_done_valid_i) begin
          if(op_epoch_i!=epoch_o||op_frame_i!=frame_o||op_opcode_i!=opcode_o||op_status_i>=2) begin status_o<=2;state_q<=RESULT;end
          else if(cancel_q||abort_i||op_status_i==1) begin status_o<=1;state_q<=RESULT;end
          else begin
            retired_o<=retired_o+9'd1;
            if(pc_q==4&&frame_o==100) state_q<=RESULT;
            else state_q<=ADVANCE;
          end
        end
        ADVANCE: begin
          if(cancel_q||abort_i) begin status_o<=1;state_q<=RESULT;end
          else begin
            if(pc_q==4) begin pc_q<=0;frame_o<=frame_o+7'd1;opcode_o<=opcodes_q[0];end
            else begin pc_q<=pc_q+3'd1;opcode_o<=opcodes_q[pc_q+3'd1];end
            state_q<=ISSUE;
          end
        end
        RESULT: if(done_ready_i) state_q<=IDLE;
        default: begin status_o<=2;state_q<=RESULT;end
      endcase
    end
  end
endmodule
