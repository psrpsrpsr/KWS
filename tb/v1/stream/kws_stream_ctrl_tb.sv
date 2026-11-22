`timescale 1ns/1ps
// Lifecycle/address verification only. The fabric, preflight and memory below
// are transaction mocks; this bench does NOT prove arithmetic or SRAM data.
// The full-network bench remains mandatory for every numerical signoff.
module kws_stream_ctrl_tb;
  import kws_npu_abi2_pkg::*;
  import abi2_runtime_pkg::*;
  `include "rtl/kws/stream/kws_stream_profile.svh"
  localparam integer IDLE=0,PF_START=1,PF_WAIT=2,FRAME_WAIT=3,FRAME_RX=4,
    INPUT_WRITE=5,INPUT_ACK=6,NODE_PREP=7,NODE_CMD=8,NODE_WAIT=9,
    RESULT_READ=10,RESULT_WAIT=11,RESULT_LOW=12,RESULT_HIGH=13,
    FRAME_COMMIT=14,CANCEL_PULSE=15,DRAIN=16,DONE=17;
  logic clk_i=0,rst_ni=0,flush_i=0;
  logic start_valid_i=0,start_ready_o,model_ready_i=1;
  logic [31:0] session_id_i=0,session_id_o,frames_committed_o,decisions_o,max_frame_cycles_o;
  logic [255:0] model_image_sha256_i=STREAM_IMAGE_SHA256;
  logic stop_i=0,abort_i=0,busy_o,done_valid_o,done_ready_i=0;
  logic [5:0] phase_o;
  logic [7:0] status_o;
  logic input_valid_i=0,input_ready_o,input_last_i=0;
  logic [63:0] input_data_i=0;
  logic [31:0] input_frame_i=0;
  logic output_valid_o,output_ready_i=1,output_last_o,output_startup_context_o;
  logic [63:0] output_data_o;
  logic [31:0] output_window_end_o;
  logic preflight_valid_o,preflight_ready_i,preflight_result_valid_i;
  logic preflight_result_ready_o,preflight_approved_i,preflight_busy_i,cancel_o;
  logic cmd_valid_o,cmd_ready_i,retire_valid_i,retire_ready_o;
  abi2_op_command_t cmd_o;
  abi2_stream_context_t context_o;
  abi2_engine_completion_t retire_i;
  logic execute_busy_i,execute_quiescent_i;
  logic io_wr_valid_o,io_wr_ready_i,io_wr_commit_i=0,io_wr_error_i=0;
  logic [3:0] io_wr_lanes_o;
  logic [3:0][12:0] io_wr_addr_o,io_rd_addr_o;
  logic [3:0][7:0] io_wr_data_o,io_rd_data_i;
  logic io_rd_valid_o,io_rd_ready_i,io_rd_valid_i,io_rd_ready_o,io_rd_error_i;
  logic memory_pending_i;
  logic [31:0] trace_frame_o;
  logic [6:0] trace_node_o;
  logic trace_frame_commit_o;
  bit allow_pf_accept=1,allow_pf_result=1,approve_pf=1;
  bit allow_wr_accept=1,allow_wr_commit=1,allow_cmd_accept=1,allow_retire=1;
  bit allow_rd_accept=1,allow_rd_response=1;
  bit inject_wr_error=0,inject_rd_error=0;
  integer completion_fault=0;
  bit pf_pending=0,engine_pending=0,wr_pending=0,rd_pending=0;
  integer pf_delay=0,engine_delay=0,wr_delay=0,rd_delay=0,drain_delay=0;
  logic [3:0][12:0] saved_rd_addr;
  abi2_op_command_t saved_command;
  integer commands_checked=0,addresses_checked=0,output_checked=0;
  integer sessions_checked=0,terminals_checked=0,commits_checked=0;
  integer abort_cases=0,flush_cases=0,negative_cases=0,cycles=0;
  integer stop_drain_cases=0;
  integer active_case=-1;
  string tb_stage="initial";
  logic [31:0] expected_generation=0;
  integer input_write_index=0,session_output_beats=0,session_commits=0;
  integer covered_states[18];
  integer reached_cases[18];
  bit held_cmd=0,held_wr=0,held_rd=0,held_output=0,held_done=0;
  abi2_op_command_t held_cmd_value;
  abi2_stream_context_t held_context_value;
  logic [87:0] held_wr_value;
  logic [51:0] held_rd_value;
  logic [97:0] held_output_value;
  logic [103:0] held_done_value;
  kws_stream_ctrl u_dut(.quiet_restore_valid_i(1'b0),.quiet_restore_ready_o(),
    .quiet_restore_frame_i('0),.quiet_restore_next_base_i('0),.quiet_generation_o(),
    .quiet_fault_status_i(8'h00),.quiet_stop_partial_i(1'b0),.quiet_ingress_open_o(),.*);
  always #5 clk_i=~clk_i;

  assign preflight_ready_i=allow_pf_accept&&!pf_pending;
  assign preflight_result_valid_i=pf_pending&&pf_delay==0&&allow_pf_result;
  assign preflight_approved_i=approve_pf;
  assign preflight_busy_i=pf_pending;
  assign cmd_ready_i=allow_cmd_accept&&!engine_pending&&drain_delay==0;
  assign retire_valid_i=engine_pending&&engine_delay==0&&allow_retire;
  assign execute_busy_i=engine_pending||drain_delay!=0;
  assign execute_quiescent_i=!execute_busy_i;
  assign io_wr_ready_i=allow_wr_accept&&!wr_pending;
  assign io_rd_ready_i=allow_rd_accept&&!rd_pending;
  assign io_rd_valid_i=rd_pending&&rd_delay==0&&allow_rd_response;
  assign io_rd_error_i=inject_rd_error;
  assign memory_pending_i=wr_pending||io_wr_commit_i||io_wr_error_i||rd_pending;
  always_comb begin
    retire_i='0;
    retire_i.job_id=saved_command.job_id;
    retire_i.op_tag=saved_command.op_tag;
    retire_i.descriptor_index=saved_command.descriptor_index;
    retire_i.produced_count=saved_command.descriptor.expected_output_count;
    case(completion_fault)
      1:retire_i.error_class=ABI2_RUNTIME_ERROR_CIM;
      2:retire_i.job_id=saved_command.job_id^16'h1;
      3:retire_i.op_tag=saved_command.op_tag^7'h1;
      4:retire_i.descriptor_index=saved_command.descriptor_index^7'h1;
      5:retire_i.produced_count=saved_command.descriptor.expected_output_count+1;
      default:begin end
    endcase
    for(integer b=0;b<4;b=b+1)
      io_rd_data_i[b]=8'(128+4*(int'(saved_rd_addr[b])-
        stream_tensor_base(stream_output_tensor(STREAM_FC_STEP)))+b);
  end
  // All mock requests are accepted at posedge, responses have real latency,
  // and accepted reads/writes remain outstanding through soft cancellation.
  always @(posedge clk_i) begin
    if(!rst_ni||flush_i) begin
      pf_pending<=0;engine_pending<=0;wr_pending<=0;rd_pending<=0;
      io_wr_commit_i<=0;io_wr_error_i<=0;drain_delay<=0;
      pf_delay<=0;engine_delay<=0;wr_delay<=0;rd_delay<=0;
      saved_command<='0;saved_rd_addr<='0;
    end else begin
      io_wr_commit_i<=0;io_wr_error_i<=0;
      if(pf_delay>0)pf_delay<=pf_delay-1;
      if(engine_delay>0)engine_delay<=engine_delay-1;
      if(wr_delay>0)wr_delay<=wr_delay-1;
      if(rd_delay>0)rd_delay<=rd_delay-1;
      if(drain_delay>0)drain_delay<=drain_delay-1;
      if(preflight_valid_o&&preflight_ready_i)begin pf_pending<=1;pf_delay<=2;end
      if(preflight_result_valid_i&&preflight_result_ready_o)pf_pending<=0;
      if(cmd_valid_o&&cmd_ready_i)begin
        engine_pending<=1;engine_delay<=2;saved_command<=cmd_o;
      end
      if(retire_valid_i&&retire_ready_o)engine_pending<=0;
      if(io_wr_valid_o&&io_wr_ready_i)begin wr_pending<=1;wr_delay<=1;end
      if(wr_pending&&wr_delay==0&&allow_wr_commit)begin
        wr_pending<=0;io_wr_commit_i<=!inject_wr_error;io_wr_error_i<=inject_wr_error;
      end
      if(io_rd_valid_o&&io_rd_ready_i)begin
        rd_pending<=1;rd_delay<=2;saved_rd_addr<=io_rd_addr_o;
      end
      if(io_rd_valid_i&&io_rd_ready_o)rd_pending<=0;
      if(cancel_o)begin pf_pending<=0;engine_pending<=0;drain_delay<=3;end
    end
  end

  // Independent logical-frame addressing; no DUT pointer or private state is
  // read. Startup-zero bases have no observable meaning and are not compared.
  function automatic integer expected_base(input integer tensor,input integer q);
    expected_base=stream_tensor_base(tensor)+(q%stream_tensor_depth(tensor))*stream_tensor_stride(tensor);
  endfunction
  always @(posedge clk_i) begin : monitor
    integer n,d,tid,q,src,age,b,el,kw,dilation,pad_w,pad_mode,tap_offset,branches;
    logic [127:0] descriptor_raw;
    logic [97:0] ov;
    logic [103:0] dv;
    cycles=cycles+1;
    if(!rst_ni||flush_i)begin
      held_cmd=0;held_wr=0;held_rd=0;held_output=0;held_done=0;
      if(!rst_ni)expected_generation=0;
    end else begin
      if(int'(phase_o)>17)$fatal(1,"illegal controller phase %0d",phase_o);
      covered_states[phase_o]=covered_states[phase_o]+1;
      if(start_valid_i&&start_ready_o)begin
        input_write_index=0;session_output_beats=0;session_commits=0;sessions_checked++;
        expected_generation++;
      end
      if(held_cmd&&(!cmd_valid_o||cmd_o!==held_cmd_value||context_o!==held_context_value))
        $fatal(1,"command/context changed under stall");
      if(held_wr&&(!io_wr_valid_o||{io_wr_lanes_o,io_wr_addr_o,io_wr_data_o}!==held_wr_value))
        $fatal(1,"input write changed under stall");
      if(held_rd&&(!io_rd_valid_o||io_rd_addr_o!==held_rd_value))$fatal(1,"result request changed under stall");
      ov={output_data_o,output_last_o,output_window_end_o,output_startup_context_o};
      if(held_output&&(!output_valid_o||ov!==held_output_value))$fatal(1,"output changed under stall");
      dv={status_o,session_id_o,frames_committed_o,decisions_o};
      if(held_done&&(!done_valid_o||dv!==held_done_value))$fatal(1,"terminal changed under stall");
      held_cmd=cmd_valid_o&&!cmd_ready_i;held_cmd_value=cmd_o;held_context_value=context_o;
      held_wr=io_wr_valid_o&&!io_wr_ready_i;held_wr_value={io_wr_lanes_o,io_wr_addr_o,io_wr_data_o};
      held_rd=io_rd_valid_o&&!io_rd_ready_i;held_rd_value=io_rd_addr_o;
      held_output=output_valid_o&&!output_ready_i;held_output_value=ov;
      held_done=done_valid_o&&!done_ready_i;held_done_value=dv;
      if(io_wr_valid_o&&io_wr_ready_i)begin
        el=input_write_index%40;n=input_write_index/40;
        if(io_wr_lanes_o!==4'b0001||int'(io_wr_addr_o[0])!=expected_base(0,n)+el||
          io_wr_data_o[0]!==8'(n*13+el))$fatal(1,"input packing/address mismatch");
        input_write_index++;addresses_checked++;
      end
      if(cmd_valid_o&&cmd_ready_i)begin
        n=int'(trace_frame_o);d=int'(trace_node_o);tid=stream_output_tensor(d);q=n-stream_node_lag(d);
        descriptor_raw=stream_descriptor(d);
        if(q<0||int'(cmd_o.descriptor_index)!=d||int'(cmd_o.op_tag)!=d||cmd_o.job_id!==session_id_o[15:0])
          $fatal(1,"command identity/lag mismatch");
        if(d==STREAM_FC_STEP&&n<STREAM_FIRST_DECISION_INPUT_FRAME)$fatal(1,"early FC");
        if(cmd_o.descriptor.width!==((d==STREAM_POOL_STEP)?abi2_width_t'(STREAM_WINDOW):abi2_width_t'(1))||
          int'(cmd_o.descriptor.expected_output_count)!=stream_output_count(d)||
          int'(cmd_o.descriptor.dst_base)!=expected_base(tid,q)||
          cmd_o.descriptor.causal_w!==descriptor_raw[DESC_CAUSAL_W_WORD*32+DESC_CAUSAL_W_SHIFT]||
          cmd_o.descriptor.src_sel!=ABI2_BUFFER_ACT_SRC||cmd_o.descriptor.dst_sel!=ABI2_BUFFER_ACT_SRC||
          cmd_o.descriptor.last||cmd_o.descriptor.phase_barrier||cmd_o.descriptor.swap_on_done||!context_o.enable||
          context_o.generation!==expected_generation)
          $fatal(1,"column command shape/base/flags mismatch n=%0d d=%0d",n,d);
        src=stream_read_tensor(d,0);
        case((descriptor_raw>>(DESC_KERNEL_W_CODE_WORD*32+DESC_KERNEL_W_CODE_SHIFT))&3)
          0:kw=1;1:kw=3;2:kw=5;default:kw=0;
        endcase
        dilation=1<<((descriptor_raw>>(DESC_DILATION_LOG2_WORD*32+DESC_DILATION_LOG2_SHIFT))&3);
        pad_mode=(descriptor_raw>>(DESC_PAD_MODE_WORD*32+DESC_PAD_MODE_SHIFT))&3;
        pad_w=(pad_mode==1||pad_mode==2)?dilation*(kw-1)/2:0;
        if(descriptor_raw[DESC_CAUSAL_W_WORD*32+DESC_CAUSAL_W_SHIFT])pad_w=dilation*(kw-1);
        for(b=0;b<5;b=b+1)begin
          age=stream_read_age(d,0,b);q=n-stream_tensor_lag(src)-age;
          // Decode temporal taps independently from descriptor geometry, not
          // from the companion age ROM which also drives the controller.
          if((cmd_o.descriptor.opcode==ABI2_OPCODE_CONV2D||
              cmd_o.descriptor.opcode==ABI2_OPCODE_PWCONV||
              cmd_o.descriptor.opcode==ABI2_OPCODE_DWCONV||
              cmd_o.descriptor.opcode==ABI2_OPCODE_FC)&&b<kw)begin
            tap_offset=b*dilation-pad_w;
            if(age!=stream_node_lag(d)-stream_tensor_lag(src)-tap_offset||
               q!=n-stream_node_lag(d)+tap_offset)$fatal(1,"independent temporal age mismatch");
            if(cmd_o.descriptor.causal_w&&tap_offset>0)$fatal(1,"causal future read");
          end
          if(context_o.time_zero[b]!==(q<0))$fatal(1,"startup mask mismatch");
          if(q>=0&&(int'(context_o.time_base[b])<0||int'(context_o.time_base[b])>=STREAM_TOTAL_ENTRIES))
            $fatal(1,"temporal address outside allocation");
          if(q>=0&&int'(context_o.time_base[b])!=expected_base(src,q))$fatal(1,"temporal ring address mismatch");
          addresses_checked++;
        end
        for(b=0;b<3;b=b+1)begin
          src=stream_read_tensor(d,b);age=stream_read_age(d,b,0);q=n-stream_tensor_lag(src)-age;
          branches=2+int'(cmd_o.descriptor.has_shortcut);
          if(cmd_o.descriptor.opcode==ABI2_OPCODE_RESADD&&b<branches&&q!=n-stream_node_lag(d))
            $fatal(1,"residual branch logical frame mismatch");
          if(q>=0&&int'(context_o.branch_base[b])!=expected_base(src,q))$fatal(1,"branch ring address mismatch");
          addresses_checked++;
        end
        if(d==STREAM_POOL_STEP)begin
          q=n-STREAM_LAG;
          if(context_o.gap_old_zero!==(q<STREAM_WINDOW)||int'(context_o.gap_new_base)!=expected_base(STREAM_POOL_TENSOR,q))
            $fatal(1,"GAP new/old-zero mismatch");
          if(q>=STREAM_WINDOW&&int'(context_o.gap_old_base)!=expected_base(STREAM_POOL_TENSOR,q-STREAM_WINDOW))
            $fatal(1,"GAP expired frame address mismatch");
        end
        commands_checked++;
      end
      if(output_valid_o&&output_ready_i)begin
        n=session_output_beats/2;
        if(output_window_end_o!==32'(STREAM_WINDOW-1+n)||output_last_o!==(session_output_beats%2==1)||
          output_startup_context_o!==(n<STREAM_FIRST_FULL_CONTEXT_INPUT_FRAME-STREAM_FIRST_DECISION_INPUT_FRAME))$fatal(1,"window identity/startup mismatch");
        for(b=0;b<8;b=b+1)begin
          el=(session_output_beats%2)*8+b;
          if(output_data_o[b*8+:8]!==((el<12)?8'(128+el):8'h00))$fatal(1,"mock result packing mismatch");
        end
        session_output_beats++;output_checked++;
      end
      if(trace_frame_commit_o)begin session_commits++;commits_checked++;end
      if(done_valid_o)begin
        if(execute_busy_i||!execute_quiescent_i||preflight_busy_i||memory_pending_i)$fatal(1,"terminal before drain");
        if(decisions_o!=session_output_beats/2||session_output_beats%2!=0)$fatal(1,"partial/unaccounted published result");
        if(decisions_o>0&&frames_committed_o<STREAM_FIRST_DECISION_INPUT_FRAME+decisions_o)$fatal(1,"published result lacks committed frame");
      end
    end
  end

  task automatic defaults;
    begin
      allow_pf_accept=1;allow_pf_result=1;approve_pf=1;
      allow_wr_accept=1;allow_wr_commit=1;allow_cmd_accept=1;allow_retire=1;
      allow_rd_accept=1;allow_rd_response=1;output_ready_i=1;
      inject_wr_error=0;inject_rd_error=0;completion_fault=0;
      model_ready_i=1;model_image_sha256_i=STREAM_IMAGE_SHA256;
      start_valid_i=0;input_valid_i=0;stop_i=0;abort_i=0;done_ready_i=0;
    end
  endtask
  task automatic hard_reset;
    begin
      @(negedge clk_i);rst_ni=0;defaults();repeat(3)@(negedge clk_i);rst_ni=1;
    end
  endtask
  task automatic start_session;
    integer waited;
    begin
      @(negedge clk_i);session_id_i++;start_valid_i=1;
      // Decide acceptance from stable pre-edge ready. Do not reread ready
      // after the accepting edge, where the DUT may already have left IDLE.
      #1;waited=0;
      while(start_ready_o!==1'b1)begin
        @(negedge clk_i);#1;waited++;
        if(waited>64)$fatal(1,"START wait case=%0d stage=%s phase=%0d",active_case,tb_stage,phase_o);
      end
      @(posedge clk_i);
      @(negedge clk_i);start_valid_i=0;
    end
  endtask
  task automatic send_beats(input integer frame,input integer first,input integer count);
    integer waited;
    begin
      for(integer beat=first;beat<first+count;beat++)begin
        @(negedge clk_i);input_valid_i=1;input_frame_i=frame;input_last_i=beat==4;
        for(integer b=0;b<8;b++)input_data_i[b*8+:8]=frame*13+beat*8+b;
        #1;waited=0;
        while(input_ready_o!==1'b1)begin
          @(negedge clk_i);#1;waited++;
          if(waited>4096)$fatal(1,"input wait case=%0d stage=%s phase=%0d pf_allow=%b pf_ready=%b pf_pending=%b pf_delay=%0d",
            active_case,tb_stage,phase_o,allow_pf_accept,preflight_ready_i,pf_pending,pf_delay);
        end
        @(posedge clk_i);
        @(negedge clk_i);input_valid_i=0;
      end
    end
  endtask
  task automatic run_frames(input integer count);
    integer waited;
    begin
      for(integer f=0;f<count;f++)begin
        send_beats(f,0,5);waited=0;
        while(frames_committed_o!==f+1)begin
          @(negedge clk_i);waited++;
          if(waited>4096)$fatal(1,"frame wait case=%0d stage=%s phase=%0d frame=%0d node=%0d",active_case,tb_stage,phase_o,trace_frame_o,trace_node_o);
        end
        @(negedge clk_i);
      end
    end
  endtask
  task automatic wait_phase(input integer target);
    integer waited;
    begin
      waited=0;
      if(target<0||target>17)$fatal(1,"invalid target phase %0d",target);
      // XSim 2021.1 can retain a stale int'(phase_o) expression across this
      // automatic task's event-controlled while loop. Compare live vectors
      // directly; case inequality also keeps an unknown phase in the wait.
      while(phase_o!==target)begin
        @(negedge clk_i);waited++;
        if(waited>4096)$fatal(1,"phase wait case=%0d stage=%s target=%0d actual=%0d pf_allow=%b pf_ready=%b pf_pending=%b",
          active_case,tb_stage,target,phase_o,allow_pf_accept,preflight_ready_i,pf_pending);
      end
      if(phase_o!==target)$fatal(1,"phase arrival mismatch target=%0d actual=%0d",target,phase_o);
    end
  endtask
  task automatic release_downstream;
    begin
      allow_pf_accept=1;allow_pf_result=1;allow_wr_accept=1;allow_wr_commit=1;
      allow_cmd_accept=1;allow_retire=1;allow_rd_accept=1;allow_rd_response=1;output_ready_i=1;
      #1;
      if(!pf_pending&&preflight_ready_i!==1'b1)$fatal(1,"preflight gate failed to reopen");
      if(!engine_pending&&drain_delay==0&&cmd_ready_i!==1'b1)$fatal(1,"command gate failed to reopen");
      if(!wr_pending&&io_wr_ready_i!==1'b1)$fatal(1,"write gate failed to reopen");
      if(!rd_pending&&io_rd_ready_i!==1'b1)$fatal(1,"read gate failed to reopen");
    end
  endtask
  task automatic pulse_abort;
    begin abort_i=1;@(negedge clk_i);abort_i=0;end
  endtask
  task automatic consume_done(input integer expected_status);
    integer waited;
    begin
      waited=0;
      while(done_valid_o!==1'b1)begin
        @(negedge clk_i);waited++;
        if(waited>4096)$fatal(1,"terminal wait case=%0d stage=%s phase=%0d pf_allow=%b pf_ready=%b pf_pending=%b engine_pending=%b wr_pending=%b rd_pending=%b",
          active_case,tb_stage,phase_o,allow_pf_accept,preflight_ready_i,pf_pending,engine_pending,wr_pending,rd_pending);
      end
      @(negedge clk_i);
      if(expected_status<0||expected_status>255)$fatal(1,"invalid expected terminal status");
      if(status_o!==expected_status||session_id_o!==session_id_i)$fatal(1,"terminal status/identity got=%0d expected=%0d",status_o,expected_status);
      repeat(5)@(negedge clk_i);
      if(frames_committed_o!=session_commits)$fatal(1,"frame commit event/count mismatch");
      done_ready_i=1;@(negedge clk_i);done_ready_i=0;
      if(busy_o||!start_ready_o)$fatal(1,"terminal did not release session");
      terminals_checked++;
    end
  endtask
  // Reach every phase using accepted transactions, never force DUT registers.
  // Gates are restored after the interruption to supply downstream fairness.
  task automatic enter_phase(input integer target);
    begin
      tb_stage="reach_phase";
      hard_reset();
      case(target)
        IDLE:begin end
        PF_START:begin allow_pf_accept=0;start_session();end
        PF_WAIT:begin allow_pf_result=0;start_session();end
        FRAME_WAIT:begin start_session();end
        FRAME_RX:begin start_session();send_beats(0,0,1);end
        INPUT_WRITE:begin start_session();allow_wr_accept=0;send_beats(0,0,5);end
        INPUT_ACK:begin start_session();allow_wr_commit=0;send_beats(0,0,5);end
        NODE_PREP,FRAME_COMMIT:begin start_session();send_beats(0,0,5);end
        NODE_CMD,NODE_WAIT,CANCEL_PULSE,DRAIN:begin
          start_session();run_frames(2);
          if(target==NODE_CMD)allow_cmd_accept=0;else allow_retire=0;
          send_beats(2,0,5);
          if(target==CANCEL_PULSE||target==DRAIN)begin wait_phase(NODE_WAIT);pulse_abort();end
        end
        RESULT_READ,RESULT_WAIT,RESULT_LOW,RESULT_HIGH:begin
          start_session();run_frames(STREAM_FIRST_DECISION_INPUT_FRAME);
          if(target==RESULT_READ)allow_rd_accept=0;
          if(target==RESULT_WAIT)allow_rd_response=0;
          if(target==RESULT_LOW)output_ready_i=0;
          send_beats(STREAM_FIRST_DECISION_INPUT_FRAME,0,5);
        end
        DONE:begin start_session();wait_phase(FRAME_WAIT);stop_i=1;@(negedge clk_i);stop_i=0;end
        default:$fatal(1,"bad requested phase");
      endcase
      wait_phase(target);
      if(phase_o!==target)$fatal(1,"scenario did not reach requested phase %0d",target);
      reached_cases[target]++;
      if(target==RESULT_HIGH)output_ready_i=0;
    end
  endtask

  initial begin : scenarios
    for(integer s=0;s<18;s++)begin covered_states[s]=0;reached_cases[s]=0;end
    // Abort at all live phases, plus its specified no-op at IDLE and DONE.
    for(integer s=0;s<18;s++)begin
      active_case=s;
      enter_phase(s);tb_stage="abort_hold";pulse_abort();repeat(6)@(negedge clk_i);
      // Preserve the offered transaction until downstream eventually accepts.
      tb_stage="abort_drain";release_downstream();
      if(s==IDLE)begin if(busy_o)$fatal(1,"idle abort started work");end
      else consume_done((s==DONE)?0:2);
      abort_cases++;
      $display("CTRL_ABORT phase=%0d frames=%0d decisions=%0d",s,frames_committed_o,decisions_o);
      // Recovery is a new generation with no reset or hard flush in between.
      tb_stage="abort_recovery";release_downstream();
      start_session();run_frames(3);stop_i=1;@(negedge clk_i);stop_i=0;consume_done(0);
      if(frames_committed_o!=3||decisions_o!=0)$fatal(1,"abort recovery retained old frontier");
      $display("CTRL_RECOVERY phase=%0d complete",s);
    end
    // Hard flush is a separate cancellation domain and suppresses held valid.
    for(integer s=0;s<18;s++)begin
      active_case=s;enter_phase(s);tb_stage="hard_flush";flush_i=1;#1;
      if(start_ready_o||input_ready_o||output_valid_o||cmd_valid_o||io_wr_valid_o||io_rd_valid_o||done_valid_o)
        $fatal(1,"flush did not mask request/output valid");
      @(negedge clk_i);flush_i=0;defaults();@(negedge clk_i);
      if(busy_o||!start_ready_o||memory_pending_i||execute_busy_i||preflight_busy_i)$fatal(1,"hard flush did not clear transaction state");
      // Start immediately after flush, with no reset, then cleanly terminate.
      start_session();wait_phase(FRAME_WAIT);stop_i=1;@(negedge clk_i);stop_i=0;consume_done(0);
      flush_cases++;
    end
    // STOP with 1..4 accepted beats is a malformed partial frame, no writes.
    for(integer partial=1;partial<=4;partial++)begin
      hard_reset();start_session();send_beats(0,0,partial);
      stop_i=1;@(negedge clk_i);stop_i=0;consume_done(4);
      if(input_write_index!=0||frames_committed_o!=0)$fatal(1,"partial STOP wrote/committed input");
      negative_cases++;
    end
    // Every field that identifies a retirement must be checked independently.
    for(integer fault=1;fault<=5;fault++)begin
      hard_reset();start_session();run_frames(2);completion_fault=fault;
      send_beats(2,0,5);consume_done(7);
      if(frames_committed_o!=2)$fatal(1,"bad retirement committed frame");negative_cases++;
    end
    hard_reset();approve_pf=0;start_session();consume_done(3);negative_cases++;
    hard_reset();model_ready_i=0;start_session();consume_done(1);negative_cases++;
    hard_reset();model_image_sha256_i=0;start_session();consume_done(1);negative_cases++;
    hard_reset();start_session();wait_phase(FRAME_WAIT);
    input_valid_i=1;input_frame_i=1;input_last_i=0;@(negedge clk_i);input_valid_i=0;consume_done(4);negative_cases++;
    hard_reset();start_session();wait_phase(FRAME_WAIT);
    input_valid_i=1;input_frame_i=0;input_last_i=1;@(negedge clk_i);input_valid_i=0;consume_done(4);negative_cases++;
    hard_reset();start_session();inject_wr_error=1;send_beats(0,0,5);consume_done(5);negative_cases++;
    hard_reset();start_session();run_frames(STREAM_FIRST_DECISION_INPUT_FRAME);inject_rd_error=1;send_beats(STREAM_FIRST_DECISION_INPUT_FRAME,0,5);consume_done(5);negative_cases++;
    // STOP after a complete accepted frame finishes it, including held output.
    enter_phase(NODE_WAIT);stop_i=1;@(negedge clk_i);stop_i=0;
    repeat(6)@(negedge clk_i);allow_retire=1;consume_done(0);
    if(frames_committed_o!=3)$fatal(1,"STOP discarded complete pending frame");stop_drain_cases++;
    enter_phase(RESULT_LOW);stop_i=1;@(negedge clk_i);stop_i=0;
    repeat(6)@(negedge clk_i);output_ready_i=1;consume_done(0);
    if(frames_committed_o!=STREAM_FIRST_DECISION_INPUT_FRAME+1||decisions_o!=1)$fatal(1,"STOP discarded published frame");stop_drain_cases++;
    // Normal run crosses all rings, q=100/101 GAP transition and startup end.
    hard_reset();start_session();run_frames(STREAM_FIRST_FULL_CONTEXT_INPUT_FRAME+2);
    stop_i=1;@(negedge clk_i);stop_i=0;consume_done(0);
    if(frames_committed_o!=STREAM_FIRST_FULL_CONTEXT_INPUT_FRAME+2||
       decisions_o!=STREAM_FIRST_FULL_CONTEXT_INPUT_FRAME+2-STREAM_FIRST_DECISION_INPUT_FRAME)$fatal(1,"normal stream frontier mismatch");
    for(integer s=0;s<18;s++)begin
      if(covered_states[s]==0||reached_cases[s]<2)$fatal(1,"unvisited/unreached phase %0d",s);
      $display("CTRL_PHASE phase=%0d cycles=%0d arrivals=%0d",s,covered_states[s],reached_cases[s]);
    end
    if(abort_cases!=18||flush_cases!=18||negative_cases!=16||stop_drain_cases!=2||commands_checked==0||output_checked==0)
      $fatal(1,"lifecycle coverage gate");
    $display("kws_stream_ctrl_tb PASS abort=%0d flush=%0d negative=%0d stop_drain=%0d sessions=%0d terminals=%0d commands=%0d addresses=%0d output_beats=%0d commits=%0d cycles=%0d",
      abort_cases,flush_cases,negative_cases,stop_drain_cases,sessions_checked,terminals_checked,commands_checked,addresses_checked,output_checked,commits_checked,cycles);
    $finish;
  end
  initial begin #100000000;$fatal(1,"watchdog phase=%0d frame=%0d node=%0d",phase_o,trace_frame_o,trace_node_o);end
endmodule
