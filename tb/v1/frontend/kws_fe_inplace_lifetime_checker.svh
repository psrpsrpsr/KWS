`ifndef KWS_FE_INPLACE_LIFETIME_CHECKER_SVH
`define KWS_FE_INPLACE_LIFETIME_CHECKER_SVH
// Passive canonical FE memory-lifetime monitor. This is a memory-coherence and
// ordering oracle, NOT a numerical frontend oracle; the enclosing TB retains
// its separately frozen PCM/features golden. No DUT hierarchy or state is read.
module kws_fe_inplace_lifetime_checker(
  input logic clk_i,rst_ni,flush_i,
  input logic start_valid_i,start_ready_i,input logic [15:0] epoch_i,
  input logic done_valid_i,done_ready_i,input logic [1:0] status_i,
  input logic [15:0] done_epoch_i,input logic [8:0] retired_i,
  input logic req_valid_i,req_ready_i,write_i,
  input logic [2:0] bank_i,input logic [11:0] addr_i,
  input logic [63:0] wdata_i,input logic [47:0] tag_i,
  input logic rsp_valid_i,rsp_ready_i,error_i,
  input logic [63:0] rdata_i,input logic [47:0] rsp_tag_i
);
  localparam integer FRAME=1,FFT=2,POWER=3,MEL=4,LOG=5,COMPLETE=6;
  bit active=0,pending=0,pending_write=0;
  logic [15:0] epoch;
  integer phase=FRAME,frame_index=0,index=0,stage=1,pair_index=0,action=0;
  integer pending_addr=0,accepted=0,responses=0,starts=0,successes=0,aborted=0;
  integer job_stages=0,job_pairs=0,job_frames=0;
  integer full_stages=0,full_pairs=0,full_frames=0;
  // Counts: FRAME write, FFT read/write, POWER read/write, Mel read/write,
  // LOG read, feature write. Successful jobs alone accumulate into full_count.
  integer job_count[0:8],full_count[0:8];
  logic [47:0] pending_tag;
  logic [63:0] expected_read,scratch_shadow[0:511];
  bit [511:0] shadow_known='0,frame_written='0,fft_consumed='0,fft_written='0;
  bit [256:0] power_consumed='0,power_written='0;
  bit [39:0] mel_written='0,log_consumed='0;
  integer generation[0:511];
  integer bad_lifetime=0;
  bit negative_fired=0;

  // Insert a zero at the selected bit in the independently counted pair id.
  // The odd address differs only at that bit. No base/k/half RTL recurrence.
  function automatic integer pair_even(input integer p,input integer s);
    integer answer,input_bit;
    begin
      answer=0;input_bit=0;
      for(integer output_bit=0;output_bit<9;output_bit++)if(output_bit!=s-1)begin
        answer|=((p>>input_bit)&1)<<output_bit;input_bit++;
      end
      pair_even=answer;
    end
  endfunction
  function automatic integer reverse9(input integer value);
    integer answer;
    begin answer=0;for(integer b=0;b<9;b++)answer|=((value>>b)&1)<<(8-b);reverse9=answer;end
  endfunction
  task automatic new_frame;
    begin
      phase=FRAME;index=0;stage=1;pair_index=0;action=0;
      frame_written='0;fft_consumed='0;fft_written='0;
      power_consumed='0;power_written='0;mel_written='0;log_consumed='0;
      // Deliberately do NOT clear scratch_shadow, shadow_known or generation.
    end
  endtask
  initial begin
    if($value$plusargs("BAD_LIFETIME=%d",bad_lifetime))begin end
    for(integer c=0;c<9;c++)begin job_count[c]=0;full_count[c]=0;end
    for(integer a=0;a<512;a++)generation[a]=-1;
  end

  always @(posedge clk_i)begin: observe
    integer expected_bank,expected_addr,even_addr,odd_addr,count_slot;
    bit expected_write;
    logic [39:0] raw_tag;
    logic [47:0] expected_tag;
    if(!rst_ni)begin
      if(starts!=0)$fatal(1,"FE_INPLACE unexpected reset after first job");
    end else if(flush_i)$fatal(1,"FE_INPLACE unexpected flush");
    else begin
      if(start_valid_i&&start_ready_i)begin
        if(active||pending)$fatal(1,"FE_INPLACE overlapping job");
        active=1;starts++;epoch=epoch_i;frame_index=0;
        job_stages=0;job_pairs=0;job_frames=0;
        for(integer c=0;c<9;c++)job_count[c]=0;
        new_frame();
      end
      // One outstanding, without same-edge replacement. Capture the read value
      // at acceptance; only a consumed RESPONSE makes that old word disposable.
      if(req_valid_i&&req_ready_i&&rsp_valid_i&&rsp_ready_i)
        $fatal(1,"FE_INPLACE same-edge request/response replacement");
      if(req_valid_i&&req_ready_i)begin
        if(!active||pending||phase==COMPLETE)$fatal(1,"FE_INPLACE unexpected request");
        expected_bank=-1;expected_addr=-1;expected_write=0;raw_tag=0;count_slot=-1;
        even_addr=pair_even(pair_index,stage);odd_addr=even_addr^(1<<(stage-1));
        case(phase)
          FRAME:begin
            expected_bank=0;expected_addr=reverse9(index);expected_write=1;count_slot=0;
            raw_tag={8'd0,epoch,7'(frame_index),9'(index)};
            if(frame_written[expected_addr])$fatal(1,"FE_INPLACE duplicate FRAME initialization");
          end
          FFT:begin
            expected_write=action>=2;expected_bank=expected_write?stage%2:(stage-1)%2;
            expected_addr=action%2?odd_addr:even_addr;count_slot=expected_write?2:1;
            raw_tag={epoch,7'(frame_index),4'(stage),8'(pair_index),1'(action%2),expected_write,3'd0};
            if(!(&frame_written)||generation[expected_addr]!=stage-1)
              $fatal(1,"FE_INPLACE FFT old-generation dependency");
            if(expected_write)begin
              // Negative test corrupts observer metadata ONLY, not DUT state,
              // requests, data, timing or the frozen numerical golden.
              if(bad_lifetime!=0&&!negative_fired)begin
                fft_consumed[even_addr]=0;negative_fired=1;
              end
              if(!fft_consumed[even_addr]||!fft_consumed[odd_addr])
                $fatal(1,"FE_INPLACE lifetime oracle mismatch");
              if(fft_written[expected_addr])$fatal(1,"FE_INPLACE duplicate FFT overwrite");
            end else if(fft_consumed[expected_addr]||fft_written[expected_addr])
              $fatal(1,"FE_INPLACE FFT reused overwritten input");
          end
          POWER:begin
            expected_write=action!=0;expected_bank=expected_write?2:1;
            expected_addr=index;count_slot=expected_write?4:3;
            raw_tag={epoch,7'(frame_index),1'b0,9'(index),expected_write,6'd0};
            if(generation[index]!=9||fft_written!='1||fft_consumed!='1)
              $fatal(1,"FE_INPLACE POWER before final FFT stage");
            if(expected_write&&(!power_consumed[index]||power_written[index]))
              $fatal(1,"FE_INPLACE POWER overwrite before consumed input");
          end
          MEL:begin
            expected_write=action!=0;expected_bank=expected_write?3:2;
            expected_addr=expected_write?index:integer'(addr_i);count_slot=expected_write?6:5;
            raw_tag={epoch,7'(frame_index),1'b1,9'(index),expected_write,6'd0};
            if(power_written!='1||power_consumed!='1)
              $fatal(1,"FE_INPLACE Mel before all POWER outputs");
            if(expected_write)begin
              if(job_count[5]!=(frame_index+1)*493||mel_written[index])
                $fatal(1,"FE_INPLACE Mel overwrite before 493 consumed inputs");
            end else if(addr_i>=257||generation[addr_i]!=10)
              $fatal(1,"FE_INPLACE Mel input not current POWER generation");
          end
          LOG:begin
            expected_write=action!=0;expected_bank=expected_write?4:3;
            expected_addr=expected_write?40*frame_index+index:index;count_slot=expected_write?8:7;
            raw_tag={epoch,7'(frame_index),6'(index),expected_write,10'd0};
            if(mel_written!='1||generation[index]!=11)
              $fatal(1,"FE_INPLACE LOG before all Mel outputs");
            if(expected_write&&!log_consumed[index])$fatal(1,"FE_INPLACE feature write before LOG input");
          end
          default:$fatal(1,"FE_INPLACE invalid expected phase");
        endcase
        expected_tag={5'd0,3'(phase),raw_tag};
        if(bank_i!==3'(expected_bank)||addr_i!==12'(expected_addr)||write_i!==expected_write||tag_i!==expected_tag)
          $fatal(1,"FE_INPLACE request identity phase=%0d frame=%0d stage=%0d pair=%0d action=%0d index=%0d bank=%0d/%0d addr=%0d/%0d tag=%h/%h",
            phase,frame_index,stage,pair_index,action,index,bank_i,expected_bank,addr_i,expected_addr,tag_i,expected_tag);
        pending=1;pending_write=write_i;pending_addr=expected_addr;pending_tag=tag_i;
        expected_read=0;
        if(!write_i)begin
          if(addr_i>=512||!shadow_known[addr_i])$fatal(1,"FE_INPLACE read before scratch initialization");
          expected_read=scratch_shadow[addr_i];
        end else if(bank_i<4)begin
          scratch_shadow[addr_i]=wdata_i;shadow_known[addr_i]=1;
          case(phase)
            FRAME:generation[addr_i]=0;
            FFT:generation[addr_i]=stage;
            POWER:generation[addr_i]=10;
            MEL:generation[addr_i]=11;
            default:$fatal(1,"FE_INPLACE unexpected scratch writer");
          endcase
        end
        accepted++;job_count[count_slot]++;
      end
      if(rsp_valid_i&&rsp_ready_i)begin
        if(!active||!pending||error_i!==0||rsp_tag_i!==pending_tag||rdata_i!==expected_read)
          $fatal(1,"FE_INPLACE response identity/coherence");
        pending=0;responses++;
        case(phase)
          FRAME:begin
            frame_written[pending_addr]=1;
            if(index==511)begin
              if(frame_written!='1)$fatal(1,"FE_INPLACE incomplete FRAME barrier");
              phase=FFT;index=0;action=0;stage=1;pair_index=0;
            end else index++;
          end
          FFT:begin
            if(pending_write)fft_written[pending_addr]=1;else fft_consumed[pending_addr]=1;
            if(action==3)begin
              job_pairs++;action=0;
              if(pair_index==255)begin
                if(fft_consumed!='1||fft_written!='1)$fatal(1,"FE_INPLACE incomplete FFT stage barrier");
                job_stages++;
                if(stage==9)begin phase=POWER;index=0;end
                else begin stage++;pair_index=0;fft_consumed='0;fft_written='0;end
              end else pair_index++;
            end else action++;
          end
          POWER:begin
            if(pending_write)begin
              power_written[index]=1;action=0;
              if(index==256)begin phase=MEL;index=0;end else index++;
            end else begin power_consumed[index]=1;action=1;end
          end
          MEL:begin
            if(pending_write)begin
              mel_written[index]=1;
              if(index==39)begin phase=LOG;index=0;action=0;end else index++;
            end else if(index==492)begin index=0;action=1;end else index++;
          end
          LOG:begin
            if(pending_write)begin
              action=0;
              if(index==39)begin
                if(log_consumed!='1)$fatal(1,"FE_INPLACE next FRAME before all LOG inputs");
                job_frames++;frame_index++;
                if(frame_index==101)phase=COMPLETE;else new_frame();
              end else index++;
            end else begin log_consumed[index]=1;action=1;end
          end
          default:$fatal(1,"FE_INPLACE unexpected response phase");
        endcase
      end
      if(done_valid_i&&done_ready_i)begin
        if(!active||pending||done_epoch_i!==epoch)$fatal(1,"FE_INPLACE result before drain");
        if(status_i==0)begin
          if(phase!=COMPLETE||retired_i!==505||job_frames!=101||job_stages!=909||job_pairs!=232704||
             job_count[0]!=51712||job_count[1]!=465408||job_count[2]!=465408||
             job_count[3]!=25957||job_count[4]!=25957||job_count[5]!=49793||
             job_count[6]!=4040||job_count[7]!=4040||job_count[8]!=4040)
            $fatal(1,"FE_INPLACE incomplete successful lifecycle");
          successes++;full_frames+=job_frames;full_stages+=job_stages;full_pairs+=job_pairs;
          for(integer c=0;c<9;c++)full_count[c]+=job_count[c];
        end else if(status_i==1)aborted++;
        else $fatal(1,"FE_INPLACE unexpected failed job status");
        active=0;
      end
      if(accepted-responses!=(pending?1:0))$fatal(1,"FE_INPLACE response conservation");
    end
  end

  task automatic finish(input integer expected_jobs,input integer expected_transactions);
    begin
      if(active||pending||starts!=2*expected_jobs||successes!=expected_jobs||aborted!=expected_jobs||
         accepted!=expected_transactions||responses!=expected_transactions||
         full_frames!=101*expected_jobs||full_stages!=909*expected_jobs||full_pairs!=232704*expected_jobs||
         full_count[0]!=51712*expected_jobs||full_count[1]!=465408*expected_jobs||full_count[2]!=465408*expected_jobs||
         full_count[3]!=25957*expected_jobs||full_count[4]!=25957*expected_jobs||full_count[5]!=49793*expected_jobs||
         full_count[6]!=4040*expected_jobs||full_count[7]!=4040*expected_jobs||full_count[8]!=4040*expected_jobs||bad_lifetime!=0)
        $fatal(1,"FE_INPLACE final lifecycle conservation");
      $display("FE_INPLACE_LIFETIME jobs=%0d successes=%0d aborted=%0d frames=%0d fft_stages=%0d fft_pairs=%0d frame_writes=%0d fft_reads=%0d fft_writes=%0d power_reads=%0d power_writes=%0d mel_reads=%0d mel_writes=%0d log_reads=%0d feature_writes=%0d accepted=%0d responses=%0d pending=0",
        starts,successes,aborted,full_frames,full_stages,full_pairs,full_count[0],full_count[1],full_count[2],
        full_count[3],full_count[4],full_count[5],full_count[6],full_count[7],full_count[8],accepted,responses);
    end
  endtask
endmodule
`endif
