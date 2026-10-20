`timescale 1ns/1ps
// Streaming candidate: real AXI-Lite adapter + CSR + ring-backed transport.
// Derived early-exit interface matrix; original preload test remains unchanged.
// Directed early exits only;
// no claim of running the numeric frontend in this fast suite.
module kws_fe_stream_control_tb;
  logic clk=0;always #5 clk=~clk;logic rst_n=0,flush=0;
  logic [11:0] f_awaddr=0;
  logic [2:0] f_awprot=0;
  logic  f_awvalid=0;
  logic  f_awready;
  logic [31:0] f_wdata=0;
  logic [3:0] f_wstrb=0;
  logic  f_wvalid=0;
  logic  f_wready;
  logic [1:0] f_bresp;
  logic  f_bvalid;
  logic  f_bready=0;
  logic [11:0] f_araddr=0;
  logic [2:0] f_arprot=0;
  logic  f_arvalid=0;
  logic  f_arready;
  logic [31:0] f_rdata;
  logic [1:0] f_rresp;
  logic  f_rvalid;
  logic  f_rready=0;
  logic  m_axi_arid;
  logic [63:0] m_axi_araddr;
  logic [7:0] m_axi_arlen;
  logic [2:0] m_axi_arsize;
  logic [1:0] m_axi_arburst;
  logic  m_axi_arlock;
  logic [3:0] m_axi_arcache;
  logic [2:0] m_axi_arprot;
  logic [3:0] m_axi_arqos;
  logic  m_axi_arvalid;
  logic  m_axi_arready=0;
  logic  m_axi_rid=0;
  logic [63:0] m_axi_rdata=0;
  logic [1:0] m_axi_rresp=0;
  logic  m_axi_rlast=0;
  logic  m_axi_rvalid;
  logic  m_axi_rready;
  logic  m_axi_awid;
  logic [63:0] m_axi_awaddr;
  logic [7:0] m_axi_awlen;
  logic [2:0] m_axi_awsize;
  logic [1:0] m_axi_awburst;
  logic  m_axi_awlock;
  logic [3:0] m_axi_awcache;
  logic [2:0] m_axi_awprot;
  logic [3:0] m_axi_awqos;
  logic  m_axi_awvalid;
  logic  m_axi_awready=0;
  logic [63:0] m_axi_wdata;
  logic [7:0] m_axi_wstrb;
  logic  m_axi_wlast;
  logic  m_axi_wvalid;
  logic  m_axi_wready=0;
  logic  m_axi_bid=0;
  logic [1:0] m_axi_bresp=0;
  logic  m_axi_bvalid=0;
  logic  m_axi_bready;
  logic fe_irq,fe_busy,published,poison,outstanding;
  logic manual_rvalid=0;bit aligned_abort=0;
  integer fe_reads=0,fe_writes=0,fe_b_seen=0,fe_r_seen=0,ar_count=0,r_count=0,results=0,checks=0,aborts=0,preflights=0,flushes=0;
  integer seed=1,arg_found,bad_expect=0,begin_count=0;
  bit ar_open=0,ar_held=0,fbheld=0,frheld=0;
  logic [89:0] ar_saved;logic [1:0] fb_saved;logic [33:0] fr_saved;logic [31:0] value;
  localparam logic [63:0] PCM=64'h100000ff8,FEATURE=64'h100010ff8;
  wire abort_request=aligned_abort&&dut.qv&&dut.qr&&dut.qw&&dut.qa==12'h904&&dut.qd==2;
  assign m_axi_rvalid=manual_rvalid||abort_request;
  kws_fe_axil_stream_top dut(.clk_i(clk),.rst_ni(rst_n),.flush_i(flush),
    .s_axil_awaddr(f_awaddr),
    .s_axil_awprot(f_awprot),
    .s_axil_awvalid(f_awvalid),
    .s_axil_awready(f_awready),
    .s_axil_wdata(f_wdata),
    .s_axil_wstrb(f_wstrb),
    .s_axil_wvalid(f_wvalid),
    .s_axil_wready(f_wready),
    .s_axil_bresp(f_bresp),
    .s_axil_bvalid(f_bvalid),
    .s_axil_bready(f_bready),
    .s_axil_araddr(f_araddr),
    .s_axil_arprot(f_arprot),
    .s_axil_arvalid(f_arvalid),
    .s_axil_arready(f_arready),
    .s_axil_rdata(f_rdata),
    .s_axil_rresp(f_rresp),
    .s_axil_rvalid(f_rvalid),
    .s_axil_rready(f_rready),
    .irq_o(fe_irq),.busy_o(fe_busy),.feature_valid_o(published),.poisoned_o(poison),.axi_outstanding_o(outstanding),
    .m_axi_arid(m_axi_arid),
    .m_axi_araddr(m_axi_araddr),
    .m_axi_arlen(m_axi_arlen),
    .m_axi_arsize(m_axi_arsize),
    .m_axi_arburst(m_axi_arburst),
    .m_axi_arlock(m_axi_arlock),
    .m_axi_arcache(m_axi_arcache),
    .m_axi_arprot(m_axi_arprot),
    .m_axi_arqos(m_axi_arqos),
    .m_axi_arvalid(m_axi_arvalid),
    .m_axi_arready(m_axi_arready),
    .m_axi_rid(m_axi_rid),
    .m_axi_rdata(m_axi_rdata),
    .m_axi_rresp(m_axi_rresp),
    .m_axi_rlast(m_axi_rlast),
    .m_axi_rvalid(m_axi_rvalid),
    .m_axi_rready(m_axi_rready),
    .m_axi_awid(m_axi_awid),
    .m_axi_awaddr(m_axi_awaddr),
    .m_axi_awlen(m_axi_awlen),
    .m_axi_awsize(m_axi_awsize),
    .m_axi_awburst(m_axi_awburst),
    .m_axi_awlock(m_axi_awlock),
    .m_axi_awcache(m_axi_awcache),
    .m_axi_awprot(m_axi_awprot),
    .m_axi_awqos(m_axi_awqos),
    .m_axi_awvalid(m_axi_awvalid),
    .m_axi_awready(m_axi_awready),
    .m_axi_wdata(m_axi_wdata),
    .m_axi_wstrb(m_axi_wstrb),
    .m_axi_wlast(m_axi_wlast),
    .m_axi_wvalid(m_axi_wvalid),
    .m_axi_wready(m_axi_wready),
    .m_axi_bid(m_axi_bid),
    .m_axi_bresp(m_axi_bresp),
    .m_axi_bvalid(m_axi_bvalid),
    .m_axi_bready(m_axi_bready));
  always @(posedge clk) begin
    if(!rst_n||flush) begin ar_open=0;ar_held=0;fbheld=0;frheld=0;end
    else begin
      if(ar_held&&(!m_axi_arvalid||{m_axi_arid,m_axi_araddr,m_axi_arlen,m_axi_arsize,m_axi_arburst,m_axi_arlock,m_axi_arcache,m_axi_arprot,m_axi_arqos}!==ar_saved))
        $fatal(1,"cancel withdrew/stomped stalled AR");
      ar_held=m_axi_arvalid&&!m_axi_arready;
      ar_saved={m_axi_arid,m_axi_araddr,m_axi_arlen,m_axi_arsize,m_axi_arburst,m_axi_arlock,m_axi_arcache,m_axi_arprot,m_axi_arqos};
      if(m_axi_awvalid||m_axi_wvalid) $fatal(1,"early-exit suite unexpectedly wrote features");
      if(dut.core.stream_begin_valid&&dut.core.stream_begin_ready) begin_count++;
      if(dut.core.cv||dut.core.pv||dut.core.stream_service_fault)
        $fatal(1,"stream control early exit issued core/PCM or raised service fault");
      if(m_axi_arvalid&&m_axi_arready) begin
        if(ar_open||m_axi_araddr!==PCM||m_axi_arlen!==0||m_axi_arid!==0||m_axi_arsize!==3||m_axi_arburst!==1)
          $fatal(1,"early AR geometry");
        ar_open=1;ar_count++;
      end
      if(m_axi_rvalid&&m_axi_rready) begin
        if(!ar_open) $fatal(1,"R without AR");
        r_count++;if(m_axi_rid==0&&m_axi_rlast) ar_open=0;
      end
      if(abort_request&&(!dut.abort_job||!m_axi_rready)) $fatal(1,"abort did not reach same-edge R/error decision");
      if(dut.dv&&dut.dr) results++;
    end
  end
  // AXI-Lite control is the only FE stimulus. AW/W may arrive separately.
  always @(posedge clk) if(rst_n&&!flush) begin
    if(fbheld&&(!f_bvalid||f_bresp!==fb_saved)) $fatal(1,"FE B unstable");
    if(frheld&&(!f_rvalid||{f_rdata,f_rresp}!==fr_saved)) $fatal(1,"FE R unstable");
    fbheld=f_bvalid&&!f_bready;frheld=f_rvalid&&!f_rready;
    fb_saved=f_bresp;fr_saved={f_rdata,f_rresp};
    if(f_bvalid&&f_bready) fe_b_seen++;
    if(f_rvalid&&f_rready) fe_r_seen++;
  end
  task automatic fe_write(input logic [11:0] a,input logic [31:0] d,
                           input logic [3:0] strb=15,input logic [1:0] response=0,input integer skew=0);
    bit ad,wd;integer age,aw_delay,w_delay;
    aw_delay=skew<0?-skew:0;w_delay=skew>0?skew:0;ad=0;wd=0;age=0;
    @(negedge clk);f_awaddr=a;f_wdata=d;f_wstrb=strb;f_awvalid=aw_delay==0;f_wvalid=w_delay==0;
    while(!ad||!wd) begin
      @(posedge clk);if(f_awvalid&&f_awready) ad=1;if(f_wvalid&&f_wready) wd=1;
      @(negedge clk);age++;f_awvalid=!ad&&age>=aw_delay;f_wvalid=!wd&&age>=w_delay;
    end
    wait(f_bvalid===1);repeat(3) @(negedge clk);f_bready=1;
    @(posedge clk);if(f_bresp!==response) $fatal(1,"FE AXIL write %h rsp=%b expected=%b",a,f_bresp,response);
    @(negedge clk);f_bready=0;fe_writes++;
  endtask
  task automatic fe_read(input logic [11:0] a,output logic [31:0] value);
    @(negedge clk);f_araddr=a;f_arvalid=1;
    do @(posedge clk);while(!f_arready);
    @(negedge clk);f_arvalid=0;
    wait(f_rvalid===1);repeat(3) @(negedge clk);f_rready=1;
    @(posedge clk);if(f_rresp!==0) $fatal(1,"FE AXIL read rejected %h",a);
    value=f_rdata;@(negedge clk);f_rready=0;fe_reads++;
  endtask
  task automatic fe_expect(input logic [11:0] a,input logic [31:0] value);
    logic [31:0] actual,expected;fe_read(a,actual);
    expected=value;
    if(bad_expect&&a==12'h900) expected=value^32'h1;
    if(actual!==expected) begin
      if(bad_expect&&a==12'h900&&value===32'h10000&&actual===32'h10000&&expected===32'h10001)
        $fatal(1,"FE_STREAM_CONTROL_CHECKER_FAIL BAD_EXPECT address=900");
      $fatal(1,"FE CSR %h value=%h expected=%h",a,actual,expected);
    end
  endtask


  task automatic setup(input logic [63:0] p,input logic [63:0] f,input integer e);
    fe_write('h918,p[31:0],15,0,seed%2==1?3:-3);fe_write('h91c,p[63:32],15,0,-3);
    fe_write('h920,f[31:0]);fe_write('h924,f[63:32]);fe_write('h928,32'(e));fe_write('h910,1);
  endtask
  task automatic clear_result();
    fe_write('h904,4);fe_write('h914,1);fe_expect('h908,'h300);
    if(fe_irq||fe_busy||published||outstanding||poison) $fatal(1,"FE not idle after clear");
  endtask
  task automatic take_ar();
    wait(m_axi_arvalid);@(negedge clk);m_axi_arready=1;
    @(posedge clk);if(!m_axi_arvalid) $fatal(1,"AR disappeared");
    @(negedge clk);m_axi_arready=0;
  endtask
  task automatic send_r(input bit id,input bit last,input logic [1:0] response);
    @(negedge clk);m_axi_rid=id;m_axi_rlast=last;m_axi_rresp=response;manual_rvalid=1;
    do @(posedge clk);while(!m_axi_rready);
    @(negedge clk);manual_rvalid=0;
  endtask
  task automatic cancel_before_read();
    fe_write('h904,1);wait(m_axi_arvalid);fe_write('h904,2);aborts++;
    if(!m_axi_arvalid||!fe_busy) $fatal(1,"abort prematurely released AR");
    take_ar();send_r(0,1,0);wait(fe_irq);fe_expect('h908,'h10a);fe_expect('h90c,1);
    clear_result();
  endtask
  task automatic common_flush();
    @(negedge clk);flush=1;manual_rvalid=0;m_axi_arready=0;m_axi_rid=0;m_axi_rresp=0;m_axi_rlast=0;
    @(negedge clk);flush=0;flushes++;
    wait(dut.init_done);@(negedge clk);fe_expect('h908,'h300);fe_expect('h914,0);
    if(fe_irq||outstanding||poison||published||ar_open) $fatal(1,"common flush left stale state");
  endtask
  initial begin
    arg_found=$value$plusargs("SEED=%d",seed);
    arg_found=$value$plusargs("BAD_EXPECT=%d",bad_expect);
    repeat(4) @(negedge clk);rst_n=1;wait(dut.init_done);@(negedge clk);
    fe_expect('h900,'h10000);fe_expect('h908,'h300);
    // Four asynchronous preflight failures must not issue any AR/AW.
    setup(0,FEATURE,1);fe_write('h904,1);wait(fe_irq);fe_expect('h908,'h106);fe_expect('h90c,'h103);preflights++;clear_result();
    setup(PCM+1,FEATURE,2);fe_write('h904,1);wait(fe_irq);fe_expect('h90c,'h103);preflights++;clear_result();
    setup(PCM,PCM,3);fe_write('h904,1);wait(fe_irq);fe_expect('h90c,'h103);preflights++;clear_result();
    setup(64'hfffffffffffffff8,FEATURE,4);fe_write('h904,1);wait(fe_irq);fe_expect('h90c,'h103);preflights++;clear_result();
    if(ar_count!=0) $fatal(1,"preflight emitted AXI");
    setup(PCM,FEATURE,5);cancel_before_read();
    // New abort and missing RLAST coincide before terminal publication:
    // FE protocol error takes precedence over cancellation.
    setup(PCM,FEATURE,6);fe_write('h904,1);take_ar();
    m_axi_rid=0;m_axi_rlast=0;m_axi_rresp=0;aligned_abort=1;
    fe_write('h904,2);aligned_abort=0;wait(fe_irq);
    fe_expect('h908,'h167);fe_expect('h90c,'h1202);fe_expect('h92c,6);fe_expect('h930,PCM[31:0]);fe_expect('h934,1);
    fe_write('h904,1,15,2);fe_write('h904,4,15,2);fe_write('h904,2,15,2);
    fe_write('h918,0,15,2);fe_write('h918,0,0,0);fe_expect('h918,PCM[31:0]);
    fe_write('h914,1);if(fe_irq) $fatal(1,"poison IRQ W1C");
    send_r(1,1,2);fe_expect('h908,'h167);fe_expect('h90c,'h1202);
    if(!ar_open||!fe_busy||!poison) $fatal(1,"foreign LAST released owner");
    send_r(0,1,2);wait(!fe_busy);fe_expect('h908,'h106);fe_expect('h90c,'h1202);
    if(fe_irq||ar_open) $fatal(1,"drain reasserted IRQ or kept owner");clear_result();
    // Flush before and after AR acceptance; response model is flushed too.
    setup(PCM,FEATURE,7);fe_write('h904,1);wait(m_axi_arvalid);common_flush();fe_expect('h928,7);
    setup(PCM,FEATURE,8);fe_write('h904,1);take_ar();common_flush();fe_expect('h928,8);
    cancel_before_read();
    // Reset restores configuration defaults, not merely job state.
    @(negedge clk);rst_n=0;
    repeat(3) @(negedge clk);rst_n=1;wait(dut.init_done);@(negedge clk);
    fe_expect('h918,0);fe_expect('h920,0);fe_expect('h928,0);fe_expect('h910,0);fe_expect('h908,'h300);
    if(bad_expect) $fatal(1,"stream control negative escaped designated checker");
    if(preflights!=4||aborts!=2||flushes!=2||ar_count!=4||r_count!=5||results!=7||begin_count!=5||
       ar_open||m_axi_arvalid||fe_irq||fe_busy||fe_reads!=fe_r_seen||fe_writes!=fe_b_seen)
      $fatal(1,"transport conservation pre=%0d abort=%0d flush=%0d ar=%0d r=%0d result=%0d",preflights,aborts,flushes,ar_count,r_count,results);
    $display("FE_STREAM_CONTROL_COVER seed=%0d scope=axil_early_exit",seed);
    $display("FE_STREAM_CONTROL_PASS preflights=4 aborts=2 poison=1 flushes=2 AR=4 R=5 results=7 begins=5 core=0 pcm=0 pending=0");
    $finish;
  end
  initial begin repeat(100000) @(posedge clk);$fatal(1,"FE control transport timeout");end
endmodule
