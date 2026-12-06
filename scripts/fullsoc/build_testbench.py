"""Adapt the upstream boot TB, keeping actual padframe, CPU and SoC fabric."""
from pathlib import Path
import re,argparse
R=Path(__file__).resolve().parents[2]
p=argparse.ArgumentParser();p.add_argument('--out',required=True);p.add_argument('--samples',type=int,default=20000);p.add_argument('--sessions',type=int,default=1);p.add_argument('--require-irq',action='store_true');p.add_argument('--dynamic-clock',action='store_true');p.add_argument('--disable-per-gating',action='store_true');p.add_argument('--per-i2s',action='store_true')
p.add_argument('--uart-csv',action='store_true');p.add_argument('--coverage',action='store_true');p.add_argument('--boots',type=int,default=1)
p.add_argument('--flash-bytes',type=int,default=0);p.add_argument('--flash-payload',type=int,default=0)
p.add_argument('--wake-pattern',type=int,default=0)
p.add_argument('--vq03', choices=('live','acceptance'))
p.add_argument('--jtag-poll',action='store_true',help='Inject async JTAG TCK IDCODE/BYPASS polling during active KWS inference')
p.add_argument('--midboot-por',action='store_true',help='Inject async hard reset mid-way through SPI Flash ROM transfer, then verify clean second cold boot')
p.add_argument('--corrupt-flash',action='store_true',help='Boot from intentionally corrupted Flash image header and verify Boot ROM fails safely without jumping to 0x1c008000')
a=p.parse_args();out=Path(a.out);out.mkdir(parents=True,exist_ok=True)
if a.boots not in (1,2) or (a.boots>1 and a.dynamic_clock):
 raise ValueError('Use one or two boots, with a fixed clock for reboot tests')
tb=(R/'soc/pulp_npu_v2/rtl/pulpissimo/target/sim/tb/tb_pulp_simple.sv').read_text(encoding='utf-8').replace('module tb_pulp_simple;','module tb_kws_fullsoc_stream;')
def replace_once(text, before, after):
 if text.count(before)!=1:raise RuntimeError('TB template anchor count: '+repr(before))
 return text.replace(before,after,1)

gate_enabled=not a.disable_per_gating and not a.per_i2s
tb=replace_once(tb,'  pulpissimo #(\n',"  pulpissimo #(\n    .I2S_USE_SOC_CLK(1'b%d),\n    .PER_CLK_GATING_ENABLE(1'b%d),\n"%(not a.per_i2s,not a.disable_per_gating))

tb=tb.replace('`timescale 1ns/100ps','`timescale 1ns/1ps')
tb=tb.replace('localparam time REF_CLK_PERIOD = 30517ns;','localparam realtime REF_CLK_PERIOD = 81.380208333ns; // simulation 12.288 MHz')
tb=tb.replace("assign w_pad_clk_byp_en = 1'b0;", "assign w_pad_clk_byp_en = 1'b1;")
if a.uart_csv:
 # The passive byte receiver owns UART logging. The stock VIP prints partial
 # lines into the shared transcript, where it can interleave CPU progress.
 tb=replace_once(tb,"s_uart_rx_en = 1'b1;","s_uart_rx_en = 1'b0;")

if a.dynamic_clock and not a.flash_bytes:
 # Reference bypass feeds SYS and peripheral generation together. Preserve the
 # actual internal BCLK/WS divider; this is variable-rate functional testing.
 pattern=r"  tb_clk_gen #\(.*?\) i_ref_clk_gen \(.*?\);"
 clock="""  realtime dynamic_half=40.690104166;
  integer clock_changes=0;
  initial begin
    s_clk_ref=0;
    forever begin #(dynamic_half);s_clk_ref=~s_clk_ref;end
  end
  initial begin
    wait(cpu_stage>=3);
    repeat(6)begin
      #70ms;@(negedge s_clk_ref);#0.001;
      case(clock_changes%3)
        0:dynamic_half=33.333333333;
        1:dynamic_half=50.0;
        2:dynamic_half=40.690104166;
      endcase
      clock_changes++;
      $display("FULLSOC_CLOCK_CHANGE index=%0d half_ns=%f t=%t",clock_changes,dynamic_half,$realtime);
    end
  end
"""
 tb,n=re.subn(pattern,lambda _:clock,tb,count=1,flags=re.S)
 if n!=1:raise RuntimeError('reference clock instance not found')

ports=[];decl=[]
for line in (R/'soc/pulp_npu_v2/rtl/pulpissimo/hw/pulpissimo.sv').read_text(encoding='utf-8').splitlines():
 m=re.match(r'\s*(input|output)\s+(.*?)\s+(npu_\w+)\s*,?\s*$',line)
 if m:ports.append(m[3]);decl.append('  '+m[2]+' '+m[3]+';')
tb=tb.replace('  // DUT Connection Signals','\n'.join(decl)+'\n  assign npu_quiesce_req_i=0;\n  // DUT Connection Signals')
tb=tb.replace('.pad_io            ( w_pad_io            )','.pad_io            ( w_pad_io            ),\n'+',\n'.join('    .'+n+'('+n+')' for n in ports))
mp={'clk_i':'npu_soc_clk_o','rst_ni':'npu_soc_rst_no'}
for n in ['cim_en','cim_row_addr','xin','wsignd_cfg','reuse_count_cfg','global_rw_en','global_rw_mode','global_row_addr','global_wdata','global_bwen']:mp[n+'_i']='npu_macro_'+n+'_o'
for n in ['compute_ready','acc_out','acc_valid','global_ready','global_done','err_valid','err_code']:mp[n+'_o']='npu_macro_'+n+'_i'
model='\nabi2_cim_macro_model macro_model(\n'+',\n'.join('.'+k+'('+v+')' for k,v in mp.items())+'\n);\n'
tb=replace_once(tb,'    // Assert hard reset','''    for (int boot=1;boot<=%d;boot++) begin
    $display("FULLSOC_BOOT %%0d",boot);
    boot_started_at=$realtime;
    cpu_stage=0;cpu_records=0;cpu_error=0;cpu_sessions=0;cpu_slots=0;cpu_samples=0;
    per_closed_sys_cycles=0;per_closed_words=0;per_closed_irq_acks=0;
%s
    // Assert hard reset'''%(a.boots,'    irq_ack_count=0;sleep_cycles=0;irq_count=0;wfi_count=0;result_irq_count=0;terminal_irq_count=0;' if a.require_irq else ''))
tb=replace_once(tb,'    $stop;','''    if(exit_code != 0 || cpu_stage != 5 || cpu_records < 1 || cpu_error != 0)
      $fatal(1,"FULLSOC_STREAM_CPU_FAIL stage=%0d records=%0d error=%0d",cpu_stage,cpu_records,cpu_error);
    if(i_dut.i_soc_domain.i_pulp_soc.i_soc_interconnect_wrap.task_active || npu_busy_o || !i_dut.i_soc_domain.i_pulp_soc.i_soc_interconnect_wrap.dma_idle || !i_dut.i_soc_domain.i_pulp_soc.i_soc_interconnect_wrap.control_idle)
      $fatal(1,"FULLSOC_STREAM_NOT_IDLE");
    if(cpu_slots != serial_slots || cpu_samples < 16000)$fatal(1,"CPU final count mismatch");
    $display("FULLSOC_STREAM_CPU_PASS stage=%0d records=%0d samples=%0d serial_slots=%0d",cpu_stage,cpu_records,cpu_samples,serial_slots);
    end
    $finish;''')
tb=tb.replace('    $display("FULLSOC_STREAM_CPU_PASS', '    check_per_gate();\n    $display("FULLSOC_STREAM_CPU_PASS')
if a.uart_csv:
 tb=tb.replace('    check_per_gate();', '    check_per_gate();\n    check_uart_capture();')
if a.coverage:
 tb=replace_once(tb,'    $finish;', '    report_coverage();\n    $finish;')
if a.dynamic_clock:
 tb=tb.replace('    $display("FULLSOC_STREAM_CPU_PASS', '    if(clock_changes!=6)$fatal(1,"clock changes not exercised");\n    $display("FULLSOC_STREAM_CPU_PASS')
# Upstream preload indexes past the queue and treats an X as a sentinel.
# Explicit queue bound avoids a simulator-dependent out-of-range read.
tb=tb.replace('stimuli_start_offset > $size(stimuli) || stimuli[stimuli_start_offset] === 96\'bx','stimuli_start_offset >= stimuli.size()')
extra=(R/'tb/v1/soc/fullsoc/stream_monitors.svh').read_text(encoding='utf-8')
if a.vq03:
 if a.samples!=55360:raise ValueError('VQ03/VQ04 trace requires the frozen PCM sample count')
 extra=replace_once(extra,'{fixture,"/pcm_fixture/pcm.mem"}','{fixture,"/quiet_pcm_samples.mem"}')
 extra=replace_once(extra,'pcm[0:47999]','pcm[0:55359]')
 extra=replace_once(extra,'microphone_index>=48000','microphone_index>=55360')
 extra=replace_once(extra,'      serial_slots++;',"""      if(!serial_slots[0] && ((serial_slots/2+1)%160)==0)
        $display("SEG SAMPLE %0d %0d",serial_slots/2+1,longint'($realtime*1000.0));
      serial_slots++;""")
 extra=replace_once(extra,'  `undef SOC',(R/'tb/v1/soc/fullsoc/vq03_cpu_trace.svh').read_text()+'\n  `undef SOC')
 extra=replace_once(extra,'if(microphone_index>=55360)$fatal(1,"microphone exhausted");','')
 extra=replace_once(extra,"{16'd0,pcm[microphone_index]}","{16'd0,(microphone_index<55360?pcm[microphone_index]:16'd0)}")
 extra=replace_once(extra,"{16'd0,pcm[serial_slots/2]}","{16'd0,(serial_slots/2<55360?pcm[serial_slots/2]:16'd0)}")
 extra=replace_once(extra,'cpu_error=`SOC.s_lint_fc_data_bus.wdata;', 'cpu_error=`SOC.s_lint_fc_data_bus.wdata;if(cpu_error!=0)$fatal(1,"VQ03 firmware error %0d",cpu_error);')
 if a.vq03=='live':
  extra=replace_once(extra,'  `undef SOC',"""  always @(negedge npu_soc_clk_o) begin
    if(serial_slots>=110720 && cpu_records>=229) begin
      if(cpu_error!=0 || cpu_stage!=3 || irq_ack_count==0 || sleep_cycles==0 || result_irq_count==0)
        $fatal(1,"live IRQ/CPU failed");
      check_per_gate();
      $display("VQ03_LIVE_PASS records=%0d slots=%0d acks=%0d sleeping=%0d",cpu_records,serial_slots,irq_ack_count,sleep_cycles);
      $finish;
    end
  end
  `undef SOC""")
per_mon=(R/'tb/v1/soc/fullsoc/per_gate_monitors.svh').read_text(encoding='utf-8')
per_mon=per_mon.replace('EXPECT_GATE=1', 'EXPECT_GATE=%d'%gate_enabled).replace('EXPECT_IRQ=1', 'EXPECT_IRQ=%d'%a.require_irq)
uart_mon=(R/'tb/v1/soc/fullsoc/uart_csv_monitor.svh').read_text(encoding='utf-8') if a.uart_csv else '  wire uart_receiving=0;\n  wire [31:0] uart_bytes=0;\n'
coverage_mon=(R/'tb/v1/soc/fullsoc/functional_coverage.svh').read_text(encoding='utf-8') if a.coverage else ''
# Serial input is 16 kHz; retain 1.5 s startup/drain margin beyond the audio.
watchdog_ms=((a.samples*a.sessions*1000+15999)//16000+1500)*a.boots
extra=extra.replace('#2s;', '#%dms;'%watchdog_ms)
extra=replace_once(extra,'if($realtime>=100ms','if($realtime-boot_started_at>=100ms')
extra=extra.replace('integer cpu_stage=0', 'integer cpu_sessions=0;\n  realtime boot_started_at=0;\n  integer cpu_stage=0')
extra=extra.replace("32'h1c010100:begin","32'h1c010120:begin cpu_sessions=`SOC.s_lint_fc_data_bus.wdata;$display(\"CPU_SESSION_DONE %0d\",cpu_sessions);end\n        32'h1c010100:begin")
extra=extra.replace("32'h1c010100:begin","32'h1c010128:$display(\"CPU_DELAY_BACKLOG %0d\",`SOC.s_lint_fc_data_bus.wdata-8);\n        32'h1c010100:begin")
extra=extra.replace("32'h1c010100:begin","32'h1c010124:$display(\"CPU_EXPECTED_RECOVERY_ERROR %h\",`SOC.s_lint_fc_data_bus.wdata);\n        32'h1c010100:begin")
tb=tb.replace('cpu_stage != 5 ||', 'cpu_sessions != %d || cpu_stage != 5 ||'%a.sessions)
if a.uart_csv:
 if a.wake_pattern == 5:
  extra=extra.replace("32'h1c010100:begin", """32'h1c010148:uart_queue_peak=`SOC.s_lint_fc_data_bus.wdata;
        32'h1c010150:uart_dma_bytes=`SOC.s_lint_fc_data_bus.wdata;
        32'h1c01014c:uart_actual_baud=`SOC.s_lint_fc_data_bus.wdata;
        32'h1c010100:begin""")
 else:
  extra=extra.replace("32'h1c010100:begin", """32'h1c01013c:uart_queue_peak=`SOC.s_lint_fc_data_bus.wdata;
        32'h1c010140:uart_dma_bytes=`SOC.s_lint_fc_data_bus.wdata;
        32'h1c010144:uart_actual_baud=`SOC.s_lint_fc_data_bus.wdata;
        32'h1c010100:begin""")
if a.require_irq:
 extra=extra.replace('integer cpu_stage=0','longint irq_ack_count=0,sleep_cycles=0; integer irq_count=0,wfi_count=0,result_irq_count=0,terminal_irq_count=0;\n  integer cpu_stage=0')
 extra=extra.replace('if(npu_soc_rst_no && w_pad_clk_byp_en', 'if(npu_soc_rst_no)begin\n      if(`SOC.fc_subsystem_i.core_irq_ack)irq_ack_count++;\n      if(`SOC.fc_subsystem_i.FC_CORE.FC_CORE_i.core_sleep_o)sleep_cycles++;\n    end\n    if(npu_soc_rst_no && w_pad_clk_byp_en')
 extra=extra.replace("32'h1c010100:begin", "32'h1c01012c:irq_count=`SOC.s_lint_fc_data_bus.wdata;\n        32'h1c010130:wfi_count=`SOC.s_lint_fc_data_bus.wdata;\n        32'h1c010134:result_irq_count=`SOC.s_lint_fc_data_bus.wdata;\n        32'h1c010138:terminal_irq_count=`SOC.s_lint_fc_data_bus.wdata;\n        32'h1c010100:begin")
 tb=tb.replace('    $display("FULLSOC_STREAM_CPU_PASS', '    if(irq_ack_count==0 || sleep_cycles==0 || irq_count==0 || wfi_count==0 || result_irq_count==0 || terminal_irq_count==0)$fatal(1,"FULLSOC_IRQ_NOT_EXERCISED");\n    $display("FULLSOC_IRQ_PASS ack=%0d handlers=%0d wfi=%0d sleeping_cycles=%0d result_irqs=%0d terminal_irqs=%0d",irq_ack_count,irq_count,wfi_count,sleep_cycles,result_irq_count,terminal_irq_count);\n    $display("FULLSOC_STREAM_CPU_PASS')

decls, body = extra.split('  assign w_pad_io[4]=pad_sd;', 1)
tb=replace_once(tb,'  // DUT Connection Signals',decls+'\n  // DUT Connection Signals')
tb=replace_once(tb,'  initial begin: load_and_run_binary',
                '\n'.join((per_mon,uart_mon,coverage_mon,'  initial begin: load_and_run_binary')))
tb=tb.replace('endmodule',model+'  assign w_pad_io[4]=pad_sd;'+body+'\nendmodule')
if a.wake_pattern:
 monitor=(R/'tb/v1/soc/fullsoc/uart_wake_mon.svh').read_text()
 tb=replace_once(tb,'  // Passive checks:','  localparam int WAKE_PATTERN=%d;\n  // Passive checks:'%a.wake_pattern)
 tb=replace_once(tb,'  initial begin: load_and_run_binary',monitor+'\n  initial begin: load_and_run_binary')
 tb=replace_once(tb,'    check_per_gate();','    check_per_gate();\n    check_uart_wake();')
else:
 tb=replace_once(tb,'  // Passive checks:','  localparam int WAKE_PATTERN=0;\n  // Passive checks:')
if a.flash_bytes:
 # Boot ROM uses IRQ14 generated by sampling the slow clock in SYS.
 # Start from the characterized M1 crystal/FLL configuration. Once the ROM
 # has transferred control, use the fixed pad bypass for I2S/UART timing.
 tb=replace_once(tb,"assign w_pad_clk_byp_en = 1'b1;","bit entry_seen; logic audio_bypass=0; assign w_pad_clk_byp_en=audio_bypass;")
 clock_pattern=r"  tb_clk_gen #\(.*?\) i_ref_clk_gen \(.*?\);"
 if a.dynamic_clock:
  flash_clk_blk="""  realtime dynamic_half=40.690104166;
  integer clock_changes=0;
  initial begin
    s_clk_ref=0;
    forever begin
      if(audio_bypass) #(dynamic_half); else #15258.789;
      s_clk_ref=~s_clk_ref;
    end
  end
  always @(negedge s_hard_reset_n) begin audio_bypass=0; dynamic_half=40.690104166; end
  always @(posedge entry_seen) begin
    @(negedge s_clk_ref); audio_bypass=1;
  end
  initial begin
    // Dynamic active-inference frequency sweep AFTER Flash boot, strictly avoiding UART TX windows!
    // Sweep runs across records 1..55 (between n=100 and the first VQ04 keyword at frame 166)
    // and restores exact 12.288 MHz nominal clock before either keyword UART burst (166 & 311).
    wait(cpu_stage>=3 && cpu_records>=1);
    repeat(6) begin
      #45ms;
      wait(i_dut.s_per_debug_state==2'd3);
      @(negedge s_clk_ref); #0.001;
      case(clock_changes%3)
        0: dynamic_half=33.333333333; // 15.0 MHz
        1: dynamic_half=46.0;         // 10.87 MHz
        2: dynamic_half=40.690104166; // 12.288 MHz nominal
      endcase
      clock_changes++;
      $display("FULLSOC_CLOCK_CHANGE index=%0d half_ns=%f t=%t",clock_changes,dynamic_half,$realtime);
    end
    // Ensure clock returns to exact 12.288 MHz nominal for subsequent UART command bursts
    @(negedge s_clk_ref); #0.001; dynamic_half=40.690104166;
  end"""
 else:
  flash_clk_blk="""  initial begin
    s_clk_ref=0;
    forever begin
      if(audio_bypass) #40.690104166; else #15258.789;
      s_clk_ref=~s_clk_ref;
    end
  end
  always @(negedge s_hard_reset_n) audio_bypass=0;
  always @(posedge entry_seen) begin
    @(negedge s_clk_ref); audio_bypass=1;
  end"""
 tb,n=re.subn(clock_pattern, lambda _: flash_clk_blk, tb, count=1, flags=re.S)
 if n!=1: raise ValueError("Flash reference clock instance missing")
 tb=tb.replace("#(REF_CLK_PERIOD*5);","repeat(8) @(negedge s_clk_ref);")
 tb=tb.replace("npu_soc_rst_no && w_pad_clk_byp_en !== 1'b1","npu_soc_rst_no && cpu_stage>=3 && w_pad_clk_byp_en !== 1'b1")
 # Keep the Flash wired to the ROM pinout throughout audio capture.
 for old,new in ((2,6),(3,7),(4,8)):
  tb=tb.replace("w_pad_io[%d]"%old,"w_pad_io[%d]"%new)
 start=tb.index("    // Load Stimuli");end=tb.index("    for (int boot",start)
 tb=tb[:start]+"    s_bootsel=2'b10;\n"+tb[end:]
 start=tb.index('    $display("[TB] %t: Hard reset released')
 end=tb.index('    if(exit_code',start)
 if a.corrupt_flash:
  # SCN-SOC-04B: Boot from corrupted Flash header (invalid segment count/offset) -> Boot ROM must never jump to 0x1c008000!
  tb=tb[:start]+"""    #40ms;
    if(entry_seen) $fatal(1,"CORRUPT_FLASH_UNEXPECTED_ENTRY");
    if(!rom_seen || !strap_seen || !boot_flash.transactions)
      $fatal(1,"CORRUPT_FLASH_ROM_NOT_EXERCISED rom=%0b strap=%0b txns=%0d",rom_seen,strap_seen,boot_flash.transactions);
    $display("CORRUPT_FLASH_SAFE_PASS rom=%0b strap=%0b spi_reads=%0d entry_seen=%0b pc=%h",
             rom_seen,strap_seen,boot_flash.transactions,entry_seen,`SOC.s_lint_fc_instr_bus.add);
    $finish;
"""+tb[end:]
 else:
  midboot_por_blk=""
  if a.midboot_por:
   midboot_por_blk="""    if(boot==1) begin
      // SCN-SOC-04A: Wait until SPI Flash has actively read >= 6 transactions (~24 KB into 99.4 KB transfer)
      // then assert an asynchronous hard reset (Mid-boot POR / Brown-out) and verify clean 2nd cold boot!
      wait(boot_flash.transactions >= 6 && !entry_seen);
      $display("MIDBOOT_POR_INJECT spi_reads=%0d t=%t",boot_flash.transactions,$realtime);
      s_hard_reset_n = 1'b0;
      repeat(8) @(negedge s_clk_ref);
      if(entry_seen) $fatal(1,"MIDBOOT_POR_LATE_ENTRY");
      $display("MIDBOOT_POR_RECOVER_START t=%t",$realtime);
      continue;
    end
"""
  tb=tb[:start]+midboot_por_blk+"""    wait(cpu_stage==5 || cpu_error!=0);
    repeat(10) @(posedge npu_soc_clk_o);
    exit_code=cpu_error;
    $display("FLASH_FE_FRAMES maximum=%0d",max_fe_frames);
    if(max_fe_frames<(cpu_records+100)) $fatal(1,"missing emitted features");
    if(!entry_seen) $fatal(1,"missing Flash application entry");
"""+tb[end:]
 monitor=(R/'tb/v1/soc/fullsoc/flash_kws_mon.svh').read_text()
 if a.corrupt_flash:
  monitor=monitor.replace('if(flash_expected.num()!=FLASH_PAYLOAD_BYTES) $fatal(1,"incomplete Flash segment oracle");','')
  monitor=monitor.replace('if(data[8*lane+:8]!==flash_expected[base+lane])\n          $fatal(1,"Flash SRAM port mismatch addr=%h",base+lane);','')
  monitor=monitor.replace('if(boot_dma_data[8*lane+:8]!==flash_expected[addr]) $fatal(1,"boot load mismatch %h",addr);','')
 tb=tb.replace('  initial begin: load_and_run_binary', '  localparam int FLASH_IMAGE_BYTES=%d,FLASH_PAYLOAD_BYTES=%d;\n'%(a.flash_bytes,a.flash_payload)+monitor+'\n  initial begin: load_and_run_binary')
 tb=tb.replace('boot_started_at>=100ms','boot_started_at>=900ms')
if a.jtag_poll:
 jtag_poll_blk="""  // SCN-SOC-03: Concurrent asynchronous JTAG TCK IDCODE + BYPASS polling during active KWS inference
  integer jtag_async_polls = 0;
  initial begin
    wait(cpu_stage>=3);
    #2ms;
    jtag_pkg::jtag_reset(s_jtag_tck, s_jtag_tms, s_jtag_trstn, s_jtag_tdi);
    jtag_pkg::jtag_softreset(s_jtag_tck, s_jtag_tms, s_jtag_trstn, s_jtag_tdi);
    repeat(4) begin
      jtag_pkg::jtag_bypass_test(s_jtag_tck, s_jtag_tms, s_jtag_trstn, s_jtag_tdi, s_jtag_tdo);
      jtag_pkg::jtag_get_idcode(s_jtag_tck, s_jtag_tms, s_jtag_trstn, s_jtag_tdi, s_jtag_tdo);
      jtag_async_polls++;
      #30ms;
    end
    $display("FULLSOC_ASYNC_JTAG_POLL_PASS polls=%0d t=%t", jtag_async_polls, $realtime);
  end
"""
 tb=replace_once(tb,'  initial begin: load_and_run_binary',jtag_poll_blk+'\n  initial begin: load_and_run_binary')
 tb=tb.replace('    $display("FULLSOC_STREAM_CPU_PASS', '    if(jtag_async_polls<4)$fatal(1,"ASYNC_JTAG_POLL_INCOMPLETE polls=%0d",jtag_async_polls);\n    $display("FULLSOC_STREAM_CPU_PASS')
if a.coverage and (a.wake_pattern or a.flash_bytes):
 # Each hit follows a sampled protocol witness. The software audit separately
 # verifies the scores in every completed UART line against the PCM oracle.
 events=["flash_uart", "cpu_closed", "manager_closed", "stop_reclose", "second_wake", "closing_ack"]
 cond=["entry_seen && uart_lines>=3 && cpu_records>0" if a.flash_bytes and a.uart_csv else "0"]
 cond+=(["saw_closed_read", "burst_wakes>0", "verified_recloses>0",
         "verified_recloses>=2", "completed_collisions>0"] if a.wake_pattern else ["0"]*5)
 bins=" ".join("bins %s={%d};"%(name,i) for i,name in enumerate(events))
 cg="  covergroup flash_per_cg with function sample(int event_id); option.per_instance=1; observed: coverpoint event_id {"+bins+"} endgroup\n"
 cg+='  flash_per_cg flash_per_observed=new(); initial flash_per_observed.set_inst_name("flash_per_observed");\n'
 cg+='  bit [5:0] flash_per_hit=0; always @(posedge npu_soc_clk_o) if(npu_soc_rst_no) begin\n'
 for i,(name,c) in enumerate(zip(events,cond)):
  cg+='    if(!flash_per_hit[%d] && (%s)) begin flash_per_hit[%d]=1; flash_per_observed.sample(%d); $display("FLASH_PER_COV %s t=%%t",$realtime); end\n'%(i,c,i,i,name)
 cg+='  end\n'
 tb=replace_once(tb,"  initial begin: load_and_run_binary",cg+"  initial begin: load_and_run_binary")
(out/'tb_kws_fullsoc_stream.sv').write_text(tb,encoding='utf-8')
