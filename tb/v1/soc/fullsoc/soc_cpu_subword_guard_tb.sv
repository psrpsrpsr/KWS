`timescale 1ns/1ps
// Guard-level OBI beat test, not a complete CPU/LSU simulation. The byte enables
// and lane rotation below follow cv32e40p_load_store_unit.sv:118-177. A separate
// full-CPU UART run must exercise the actual compiler/LSU/fabric path.
module soc_cpu_subword_guard_tb;
  logic clk=0, rst_n=0, req=0, read_op=1, grant=0, target_error=0;
  logic task_active=0;
  logic [15:0] cpu_owned=16'hffff, npu_owned=0, reserved=0, freeze=0;
  logic [31:0] addr=0, write_data=0;
  logic [3:0] byte_enable=0;
  wire [4:0] gnt, valid, error, mreq, mread, fault;
  wire [31:0] maddr[5], mdata[5], data[5], fault_addr[5];
  wire [3:0] mbe[5], fault_reason[5];
  logic [4:0] target_valid=0, return_error=0;
  logic [31:0] return_data[5], memory_word[5];
  integer target_accepts[5], expected_accepts[5];
  integer checks=0, operations=0, lane_reads[4], lane_writes[4];
  logic [31:0] last_cpu_read=0;
  always #5 clk=~clk;

  task automatic check(input logic condition, input string why);
    if (condition !== 1'b1)
      $fatal(1,"CPU_SUBWORD_GUARD_FAIL %s op=%0d addr=%h be=%b",why,operations,addr,byte_enable);
    checks++;
  endtask

  for (genvar source=0; source<5; source++) begin : g_source
    soc_access_guard #(.SOURCE_ID(source)) dut (
      .clk_i(clk),.rst_ni(rst_n),.task_active_i(task_active),
      .s_req_i(req),.s_add_i(addr),.s_wen_i(read_op),
      .s_wdata_i(write_data),.s_be_i(byte_enable),
      .s_gnt_o(gnt[source]),.s_r_valid_o(valid[source]),
      .s_r_rdata_o(data[source]),.s_r_opc_o(error[source]),
      .m_req_o(mreq[source]),.m_add_o(maddr[source]),
      .m_wen_o(mread[source]),.m_wdata_o(mdata[source]),.m_be_o(mbe[source]),
      .m_gnt_i(grant),.m_r_valid_i(target_valid[source]),
      .m_r_rdata_i(return_data[source]),.m_r_opc_i(return_error[source]),
      .cpu_owned_i(cpu_owned),.npu_owned_i(npu_owned),
      .reserved_i(reserved),.freeze_i(freeze),.supported_i(16'hffff),
      .resource_busy_o(),.idle_o(),.fault_o(fault[source]),
      .fault_addr_o(fault_addr[source]),.fault_reason_o(fault_reason[source])
    );

    // Independent word memory applies byte enables; the guard must supply the
    // original LSU lane data and a normalized address, never a second rotation.
    always @(posedge clk) begin
      if (!rst_n) target_valid[source] <= 0;
      else begin
        target_valid[source] <= mreq[source] && grant;
        if (mreq[source] && grant) begin
          check(maddr[source][1:0] == 0,"accepted target address is word aligned");
          return_data[source] <= memory_word[source];
          return_error[source] <= target_error;
          target_accepts[source]++;
          if (!mread[source])
            for (integer lane=0; lane<4; lane++)
              if (mbe[source][lane])
                memory_word[source][8*lane+:8] <= mdata[source][8*lane+:8];
        end
      end
    end
  end

  function automatic logic [31:0] lsu_lane_data(input logic [31:0] value,
                                               input integer lane);
    case (lane)
      0: lsu_lane_data=value;
      1: lsu_lane_data={value[23:0],value[31:24]};
      2: lsu_lane_data={value[15:0],value[31:16]};
      3: lsu_lane_data={value[7:0],value[31:8]};
    endcase
  endfunction

  task automatic access(input logic [31:0] a,input logic rd,input logic [3:0] be,
                         input logic [31:0] value,input logic [4:0] allow,
                         input logic downstream_error=0);
    logic [4:0] seen;
    logic [31:0] before_word[5], expected_word, expected_address;
    integer before_accepts[5];
    // Reset only guards between independent fault-address checks; memory and
    // acceptance counters deliberately persist across the complete campaign.
    @(negedge clk);rst_n=0;req=0;grant=0;
    repeat(2)@(negedge clk);
    rst_n=1;task_active=0;cpu_owned='1;npu_owned=0;reserved=0;freeze=0;
    @(negedge clk);
    for(integer s=0;s<5;s++) begin
      before_word[s]=memory_word[s];before_accepts[s]=target_accepts[s];
      if(allow[s])expected_accepts[s]++;
    end
    addr=a;read_op=rd;byte_enable=be;write_data=value;req=1;seen=0;
    target_error=downstream_error;
    #0.001;check(gnt===5'b11111,"all sources accept one local request");
    @(negedge clk);req=0;
    check(mreq===allow,"source/BE permissions match expected mask");
    for(integer s=0;s<5;s++)if(!allow[s])begin
      check(valid[s]&&error[s]&&data[s]===0,"denied request has one zero/error response");
      check(fault[s]&&fault_addr[s]===a,"fault reports original byte address");
      if(a[1:0]!=0)check(fault_reason[s]===4'd2,"unaligned rejection reason preserved");
      seen[s]=1;
    end
    // Changes after acceptance cannot retarget, relane, or revoke the retained
    // request. This also checks permission latching on an owned UART read.
    addr=32'hdead0003;read_op=!rd;byte_enable=0;write_data=~value;
    task_active=1;cpu_owned=0;npu_owned='1;reserved='1;freeze='1;
    repeat(3)begin
      @(negedge clk);check(mreq===allow,"request survives grant backpressure");
      for(integer s=0;s<5;s++)if(allow[s])begin
        expected_address=(s==0 && a>=32'h1c000000 && a<32'h1c090000)?{a[31:2],2'b00}:a;
        check(maddr[s]===expected_address,"forwarded address latched and normalized");
        check(mbe[s]===be&&mdata[s]===value&&mread[s]===rd,"BE/data/op never rotated or changed");
      end
    end
    grant=1;
    repeat(4)begin
      @(negedge clk);
      for(integer s=0;s<5;s++)if(valid[s]&&!seen[s])begin
        check(allow[s]&&error[s]===downstream_error&&data[s]===before_word[s],
              "accepted response preserves full word and target error");
        if(s==0)last_cpu_read=data[s];
        seen[s]=1;
      end
    end
    grant=0;
    check(seen===5'b11111,"all five requests retire exactly once");
    for(integer s=0;s<5;s++)begin
      check(target_accepts[s]==before_accepts[s]+integer'(allow[s]),"one target accept or zero for reject");
      expected_word=before_word[s];
      if(allow[s]&&!rd)
        for(integer lane=0;lane<4;lane++)if(be[lane])expected_word[8*lane+:8]=value[8*lane+:8];
      check(memory_word[s]===expected_word,"memory side effects obey original byte enables");
    end
    if(allow[0] && a>=32'h1c000000 && a<32'h1c090000)begin
      if(rd)lane_reads[a[1:0]]++;else lane_writes[a[1:0]]++;
    end
    operations++;
  endtask

  initial begin : campaign
    logic [4:0] allow;
    for(integer s=0;s<5;s++)begin
      memory_word[s]=32'h11223344;return_data[s]=0;
      target_accepts[s]=0;expected_accepts[s]=0;
    end
    for(integer lane=0;lane<4;lane++)begin lane_reads[lane]=0;lane_writes[lane]=0;end
    // Exhaust the 4 offsets x 16 BEs x read/write, for all five SOURCE_IDs.
    // Offset zero preserves the old RAM policy, including existing partial BEs.
    for(integer lane=0;lane<4;lane++)
      for(integer be=0;be<16;be++)
        for(integer rd=0;rd<2;rd++)begin
          allow=0;
          if(lane==0)allow=rd?5'b11111:5'b10111;
          else if(be==(1<<lane)||(lane==2&&be==12))allow=5'b00001;
          access(32'h1c018000+lane,1'(rd),be[3:0],lsu_lane_data(32'h89abcdef,lane),allow);
        end
    @(negedge clk);for(integer s=0;s<5;s++)memory_word[s]=32'h11223344;
    // Canonical compiler SB/LBU lane vectors and natural SH/LHU halfwords.
    for(integer lane=0;lane<4;lane++)begin
      access(32'h1c018000+lane,0,4'(1<<lane),lsu_lane_data(32'h80+lane,lane),
             lane==0?5'b10111:5'b00001);
      access(32'h1c018000+lane,1,4'(1<<lane),0,lane==0?5'b11111:5'b00001);
      check(((last_cpu_read>>(8*lane))&255)==32'h80+lane,"LSU byte extraction sees correct signed-byte bits");
    end
    check(memory_word[0]===32'h83828180,"all four byte stores land in their own lanes");
    access(32'h1c018000,0,4'b0011,32'h0000fedc,5'b10111);
    access(32'h1c018002,0,4'b1100,32'hba980000,5'b00001);
    access(32'h1c018002,1,4'b1100,0,5'b00001);
    check(last_cpu_read===32'hba98fedc,"halfword lane and full read response preserved");
    // Private CPU stack and last implemented RAM word obey the same contract.
    access(32'h1c00ff81,0,4'b0010,32'h00005a00,5'b00001);
    access(32'h1c08ffff,1,4'b1000,0,5'b00001);
    access(32'h1c090001,1,4'b0010,0,5'b00000);
    access(32'h1c090000,1,4'b1111,0,5'b00000);
    // Neither UART/manager/ROM/debug nor arbitrary non-RAM addresses inherit
    // CPU RAM subword permission. Keep full-word owner admission unchanged.
    access(32'h1a102081,0,4'b0010,32'h00005500,5'b00000);
    access(32'h1a102080,0,4'b0001,32'h55,5'b00000);
    access(32'h1a1020a4,1,4'b1111,0,5'b00101);
    access(32'h1a107401,0,4'b0010,32'h00000100,5'b00000);
    access(32'h1a000081,1,4'b0010,0,5'b00000);
    access(32'h1a110801,1,4'b0010,0,5'b00000);
    access(32'h10000011,0,4'b0010,0,5'b00000);
    access(32'h20000001,1,4'b0010,0,5'b00000);
    access(32'h1c018003,1,4'b1000,0,5'b00001,1);
    for(integer lane=0;lane<4;lane++)
      check(lane_reads[lane]>0&&lane_writes[lane]>0,"accepted read/write coverage for every lane");
    for(integer s=0;s<5;s++)check(target_accepts[s]==expected_accepts[s],"all-source acceptance scoreboard");
    $display("SOC_CPU_SUBWORD_GUARD_PASS checks=%0d operations=%0d sources=5 offsets=4 be_values=16 read_write=2 backpressure=3 cpu_accepts=%0d",
             checks,operations,target_accepts[0]);
    $finish;
  end
  initial begin #500us;$fatal(1,"CPU subword guard watchdog");end
endmodule
