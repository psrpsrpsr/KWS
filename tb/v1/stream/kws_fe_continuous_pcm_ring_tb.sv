`timescale 1ns/1ps
// Direct transition/ownership test for the registered occupancy implementation.
// Independent absolute-frontier model; no hierarchical writes or forced RAM.
module kws_fe_continuous_pcm_ring_tb;
  logic clk=0;always #5 clk=~clk;
  logic rst_n=0,flush=0,begin_v=0;
  logic [15:0] epoch=16'h12ab;
  logic pv=0,pr;logic [15:0] pcm=0;
  logic release_v=0;logic [39:0] release_floor=0;
  logic [39:0] loaded,floor;logic [10:0] level;logic fault;
  logic qv=0,qr,rv,rr=0,error;
  logic [39:0] addr=0;logic [8:0] coeff_addr=0;
  logic [31:0] tag=0,rtag;logic [15:0] rdata,coeff;
  integer ref_loaded=0,ref_floor=0;
  bit ref_active=0,ref_fault=0,ref_valid=0,ref_error=0;
  logic [15:0] ref_mem[0:1023],ref_data;
  logic [31:0] ref_tag;
  integer simultaneous=0,full_release=0,invalid_release=0,wrap_writes=0;
  integer response_stalls=0,begins=0,flushes=0,checks=0;
  bit held=0;logic [64:0] held_response;

  kws_fe_continuous_pcm_ring dut(
    .clk_i(clk),.rst_ni(rst_n),.flush_i(flush),.begin_i(begin_v),.epoch_i(epoch),
    .pcm_valid_i(pv),.pcm_ready_o(pr),.pcm_i(pcm),.release_i(release_v),.release_floor_i(release_floor),
    .loaded_end_o(loaded),.retain_floor_o(floor),.level_o(level),.fault_o(fault),
    .req_valid_i(qv),.req_ready_o(qr),.addr_i(addr),.coeff_addr_i(coeff_addr),.tag_i(tag),
    .rsp_valid_o(rv),.rsp_ready_i(rr),.pcm_o(rdata),.coeff_o(coeff),.tag_o(rtag),.error_o(error));

  always @(posedge clk) begin : reference_monitor
    bit legal_release,bad_read,load_fire,read_fire;
    if(!rst_n||flush||begin_v)begin
      ref_loaded=0;ref_floor=0;ref_active=rst_n&&!flush&&begin_v;
      ref_fault=0;ref_valid=0;held=0;
      if(rst_n&&begin_v&&!flush)begins++;
      if(rst_n&&flush)flushes++;
    end else begin
      checks++;
      if(loaded!==40'(ref_loaded)||floor!==40'(ref_floor)||level!==11'(ref_loaded-ref_floor)||fault!==ref_fault)
        $fatal(1,"continuous ring absolute/count mismatch loaded=%0d/%0d floor=%0d/%0d level=%0d fault=%0b/%0b",loaded,ref_loaded,floor,ref_floor,level,fault,ref_fault);
      if(ref_loaded-ref_floor<0||ref_loaded-ref_floor>1024) $fatal(1,"reference capacity violated");
      if(level==1024&&pr)$fatal(1,"FULL bypassed the registered capacity boundary");
      if(rv!==ref_valid)$fatal(1,"continuous ring response ownership");
      if(rv&&(rtag!==ref_tag||error!==ref_error||rdata!==ref_data))$fatal(1,"continuous ring response data/tag/error");
      if(held&&(!rv||{error,rtag,rdata,coeff}!==held_response))$fatal(1,"held PCM response changed");
      held=rv&&!rr;
      if(held)begin held_response={error,rtag,rdata,coeff};response_stalls++;end
      load_fire=pv&&pr;read_fire=qv&&qr;
      legal_release=ref_active&&release_floor>=ref_floor&&release_floor<=ref_loaded&&!ref_valid&&!qv;
      if(load_fire&&read_fire)$fatal(1,"single-port read/write collision");
      if(release_v&&legal_release&&load_fire)simultaneous++;
      if(release_v&&legal_release&&level==1024)full_release++;
      if(release_v&&!legal_release)begin invalid_release++;ref_fault=1;end
      if(rv&&rr)ref_valid=0;
      if(read_fire)begin
        bad_read=addr<ref_floor||addr>=ref_loaded||coeff_addr>=480||tag[31:16]!=epoch;
        ref_valid=1;ref_tag=tag;ref_error=bad_read;
        ref_data=bad_read?16'd0:ref_mem[addr[9:0]];
        if(bad_read)ref_fault=1;
      end
      if(load_fire)begin
        ref_mem[ref_loaded%1024]=pcm;
        if(ref_loaded>=1024)wrap_writes++;
        ref_loaded++;
      end
      // Legality above used the pre-edge frontier, even with an accepted load.
      if(release_v&&legal_release)ref_floor=int'(release_floor);
    end
  end

  task automatic start_session;
    begin
      @(negedge clk);begin_v=1;
      @(negedge clk);begin_v=0;
      if(level!==0||loaded!==0||floor!==0||fault||rv)$fatal(1,"begin did not reset ring ownership");
    end
  endtask
  task automatic put_one;
    begin
      @(negedge clk);pv=1;pcm=16'(ref_loaded^16'h59ac);
      do @(posedge clk);while(!pr);
      @(negedge clk);pv=0;
    end
  endtask
  task automatic advance_floor(input integer target,input bit add_pcm);
    begin
      @(negedge clk);release_v=1;release_floor=40'(target);
      pv=add_pcm;pcm=16'(ref_loaded^16'h59ac);
      @(posedge clk);if(add_pcm&&!pr)$fatal(1,"directed nonfull load was not accepted");
      @(negedge clk);release_v=0;pv=0;
    end
  endtask
  task automatic read_held(input integer target);
    begin
      @(negedge clk);qv=1;addr=40'(target);coeff_addr=9'd7;tag={epoch,7'd0,9'd7};rr=0;
      do @(posedge clk);while(!qr);
      @(negedge clk);qv=0;
      // Captured response owns its payload while the single RAM port accepts
      // later PCM samples; the oldest requested sample cannot change.
      put_one();put_one();
      repeat(3)@(negedge clk);
      rr=1;@(negedge clk);rr=0;
    end
  endtask

  initial begin
    repeat(4)@(negedge clk);rst_n=1;start_session();
    repeat(600)put_one();
    advance_floor(400,1); // load + nonzero release on exactly the same edge.
    while(ref_loaded-ref_floor<1024)put_one();
    @(negedge clk);pv=1;pcm=16'(ref_loaded^16'h59ac);release_v=1;release_floor=1200;
    @(posedge clk);if(pr)$fatal(1,"FULL must not accept release-edge PCM");
    @(negedge clk);release_v=0;
    @(posedge clk);if(!pr)$fatal(1,"released capacity did not appear next cycle");
    @(negedge clk);pv=0;
    read_held(1200);
    advance_floor(ref_loaded,0);
    repeat(900)put_one();
    // Absolute release crosses 2048, exercising the eleven-bit modular delta.
    advance_floor(2200,1);
    advance_floor(2200,1); // zero release delta still includes the load.
    advance_floor(ref_loaded,0);
    // Release may not consume the sample that is only accepted on this edge.
    advance_floor(ref_loaded+1,1);
    if(!fault||level!==1||pr)$fatal(1,"invalid future release lost accepted PCM or failed to fault");
    start_session();repeat(32)put_one();advance_floor(16,0);advance_floor(15,0);
    if(!fault||level!==16)$fatal(1,"backwards release changed ownership");
    start_session();put_one();
    @(negedge clk);qv=1;addr=0;coeff_addr=0;tag={epoch,16'd0};
    do @(posedge clk);while(!qr);
    @(negedge clk);qv=0;flush=1;
    @(negedge clk);flush=0;
    if(level!==0||rv||pr)$fatal(1,"flush retained ownership");
    start_session();repeat(3)put_one();read_held(0);
    repeat(3)@(negedge clk);
    if(simultaneous<3||full_release!=1||invalid_release!=2||wrap_writes==0||response_stalls<3||begins!=4||flushes!=1)
      $fatal(1,"continuous ring coverage missing same=%0d full=%0d invalid=%0d wrap=%0d stalls=%0d begins=%0d flush=%0d",simultaneous,full_release,invalid_release,wrap_writes,response_stalls,begins,flushes);
    $display("kws_fe_continuous_pcm_ring_tb PASS checks=%0d simultaneous=%0d full_release=%0d invalid_release=%0d wrap_writes=%0d held_response_cycles=%0d begins=%0d flushes=%0d",checks,simultaneous,full_release,invalid_release,wrap_writes,response_stalls,begins,flushes);
    $finish;
  end
  initial begin repeat(20000)@(posedge clk);$fatal(1,"continuous ring TB watchdog");end
endmodule
