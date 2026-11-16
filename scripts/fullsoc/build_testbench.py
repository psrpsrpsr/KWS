"""Adapt the upstream boot TB, keeping actual padframe, CPU and SoC fabric."""
from pathlib import Path
import re,argparse
R=Path(__file__).resolve().parents[2]
p=argparse.ArgumentParser();p.add_argument('--out',required=True);p.add_argument('--samples',type=int,default=20000);p.add_argument('--sessions',type=int,default=1);p.add_argument('--require-irq',action='store_true');p.add_argument('--dynamic-clock',action='store_true');p.add_argument('--disable-per-gating',action='store_true');p.add_argument('--per-i2s',action='store_true');a=p.parse_args();out=Path(a.out);out.mkdir(parents=True,exist_ok=True)
tb=(R/'soc/pulp_npu_v2/rtl/pulpissimo/target/sim/tb/tb_pulp_simple.sv').read_text(encoding='utf-8').replace('module tb_pulp_simple;','module tb_kws_fullsoc_stream;')
def replace_once(text, before, after):
 if text.count(before)!=1:raise RuntimeError('TB template anchor count: '+repr(before))
 return text.replace(before,after,1)

gate_enabled=not a.disable_per_gating and not a.per_i2s
tb=replace_once(tb,'  pulpissimo #(\n',"  pulpissimo #(\n    .I2S_USE_SOC_CLK(1'b%d),\n    .PER_CLK_GATING_ENABLE(1'b%d),\n"%(not a.per_i2s,not a.disable_per_gating))

tb=tb.replace('`timescale 1ns/100ps','`timescale 1ns/1ps')
tb=tb.replace('localparam time REF_CLK_PERIOD = 30517ns;','localparam realtime REF_CLK_PERIOD = 81.380208333ns; // simulation 12.288 MHz')
tb=tb.replace("assign w_pad_clk_byp_en = 1'b0;", "assign w_pad_clk_byp_en = 1'b1;")

if a.dynamic_clock:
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
tb=tb.replace('    $stop;','''    if(exit_code != 0 || cpu_stage != 5 || cpu_records < 2 || cpu_error != 0)
      $fatal(1,"FULLSOC_STREAM_CPU_FAIL stage=%0d records=%0d error=%0d",cpu_stage,cpu_records,cpu_error);
    if(i_dut.i_soc_domain.i_pulp_soc.i_soc_interconnect_wrap.task_active || npu_busy_o || !i_dut.i_soc_domain.i_pulp_soc.i_soc_interconnect_wrap.dma_idle || !i_dut.i_soc_domain.i_pulp_soc.i_soc_interconnect_wrap.control_idle)
      $fatal(1,"FULLSOC_STREAM_NOT_IDLE");
    if(cpu_slots != serial_slots || cpu_samples < 16000)$fatal(1,"CPU final count mismatch");
    $display("FULLSOC_STREAM_CPU_PASS stage=%0d records=%0d samples=%0d serial_slots=%0d",cpu_stage,cpu_records,cpu_samples,serial_slots);
    $finish;''')
tb=tb.replace('    $display("FULLSOC_STREAM_CPU_PASS', '    check_per_gate();\n    $display("FULLSOC_STREAM_CPU_PASS')
if a.dynamic_clock:
 tb=tb.replace('    $display("FULLSOC_STREAM_CPU_PASS', '    if(clock_changes!=6)$fatal(1,"clock changes not exercised");\n    $display("FULLSOC_STREAM_CPU_PASS')
# Upstream preload indexes past the queue and treats an X as a sentinel.
# Explicit queue bound avoids a simulator-dependent out-of-range read.
tb=tb.replace('stimuli_start_offset > $size(stimuli) || stimuli[stimuli_start_offset] === 96\'bx','stimuli_start_offset >= stimuli.size()')
extra=(R/'tb/v1/soc/fullsoc/stream_monitors.svh').read_text(encoding='utf-8')
per_mon=(R/'tb/v1/soc/fullsoc/per_gate_monitors.svh').read_text(encoding='utf-8')
per_mon=per_mon.replace('EXPECT_GATE=1', 'EXPECT_GATE=%d'%gate_enabled).replace('EXPECT_IRQ=1', 'EXPECT_IRQ=%d'%a.require_irq)
extra=replace_once(extra,'  `undef SOC',per_mon+'\n  `undef SOC')
# Serial input is 16 kHz; retain 1 s startup/drain margin beyond the audio.
watchdog_ms=(a.samples*a.sessions*1000+15999)//16000+1000
extra=extra.replace('#2s;', '#%dms;'%watchdog_ms)
extra=extra.replace('integer cpu_stage=0', 'integer cpu_sessions=0;\n  integer cpu_stage=0')
extra=extra.replace("32'h1c010100:begin","32'h1c010120:begin cpu_sessions=`SOC.s_lint_fc_data_bus.wdata;$display(\"CPU_SESSION_DONE %0d\",cpu_sessions);end\n        32'h1c010100:begin")
extra=extra.replace("32'h1c010100:begin","32'h1c010128:$display(\"CPU_DELAY_BACKLOG %0d\",`SOC.s_lint_fc_data_bus.wdata-8);\n        32'h1c010100:begin")
extra=extra.replace("32'h1c010100:begin","32'h1c010124:$display(\"CPU_EXPECTED_RECOVERY_ERROR %h\",`SOC.s_lint_fc_data_bus.wdata);\n        32'h1c010100:begin")
tb=tb.replace('cpu_stage != 5 ||', 'cpu_sessions != %d || cpu_stage != 5 ||'%a.sessions)
if a.require_irq:
 extra=extra.replace('integer cpu_stage=0','longint irq_ack_count=0,sleep_cycles=0; integer irq_count=0,wfi_count=0,result_irq_count=0,terminal_irq_count=0;\n  integer cpu_stage=0')
 extra=extra.replace('if(npu_soc_rst_no && w_pad_clk_byp_en', 'if(npu_soc_rst_no)begin\n      if(`SOC.fc_subsystem_i.core_irq_ack)irq_ack_count++;\n      if(`SOC.fc_subsystem_i.FC_CORE.FC_CORE_i.core_sleep_o)sleep_cycles++;\n    end\n    if(npu_soc_rst_no && w_pad_clk_byp_en')
 extra=extra.replace("32'h1c010100:begin", "32'h1c01012c:irq_count=`SOC.s_lint_fc_data_bus.wdata;\n        32'h1c010130:wfi_count=`SOC.s_lint_fc_data_bus.wdata;\n        32'h1c010134:result_irq_count=`SOC.s_lint_fc_data_bus.wdata;\n        32'h1c010138:terminal_irq_count=`SOC.s_lint_fc_data_bus.wdata;\n        32'h1c010100:begin")
 tb=tb.replace('    $display("FULLSOC_STREAM_CPU_PASS', '    if(irq_ack_count==0 || sleep_cycles==0 || irq_count==0 || wfi_count==0 || result_irq_count==0 || terminal_irq_count==0)$fatal(1,"FULLSOC_IRQ_NOT_EXERCISED");\n    $display("FULLSOC_IRQ_PASS ack=%0d handlers=%0d wfi=%0d sleeping_cycles=%0d result_irqs=%0d terminal_irqs=%0d",irq_ack_count,irq_count,wfi_count,sleep_cycles,result_irq_count,terminal_irq_count);\n    $display("FULLSOC_STREAM_CPU_PASS')

decls, body = extra.split('  assign w_pad_io[4]=pad_sd;', 1)
tb=tb.replace('  // DUT Connection Signals',decls+'\n  // DUT Connection Signals')
tb=tb.replace('endmodule',model+'  assign w_pad_io[4]=pad_sd;'+body+'\nendmodule')
(out/'tb_kws_fullsoc_stream.sv').write_text(tb,encoding='utf-8')
