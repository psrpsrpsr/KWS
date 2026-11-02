"""Adapt the upstream boot TB, keeping actual padframe, CPU and SoC fabric."""
from pathlib import Path
import re,argparse
R=Path(__file__).resolve().parents[2]
p=argparse.ArgumentParser();p.add_argument('--out',required=True);a=p.parse_args();out=Path(a.out);out.mkdir(parents=True,exist_ok=True)
tb=(R/'soc/pulp_npu_v2/rtl/pulpissimo/target/sim/tb/tb_pulp_simple.sv').read_text().replace('module tb_pulp_simple;','module tb_kws_fullsoc_stream;')
tb=tb.replace('`timescale 1ns/100ps','`timescale 1ns/1ps')
tb=tb.replace('localparam time REF_CLK_PERIOD = 30517ns;','localparam realtime REF_CLK_PERIOD = 81.380208333ns; // simulation 12.288 MHz')
tb=tb.replace("assign w_pad_clk_byp_en = 1'b0;", "assign w_pad_clk_byp_en = 1'b1;")
ports=[];decl=[]
for line in (R/'soc/pulp_npu_v2/rtl/pulpissimo/hw/pulpissimo.sv').read_text().splitlines():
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
# Upstream preload indexes past the queue and treats an X as a sentinel.
# Explicit queue bound avoids a simulator-dependent out-of-range read.
tb=tb.replace('stimuli_start_offset > $size(stimuli) || stimuli[stimuli_start_offset] === 96\'bx','stimuli_start_offset >= stimuli.size()')
extra=(R/'tb/v1/soc/fullsoc/stream_monitors.svh').read_text()
decls, body = extra.split('  assign w_pad_io[4]=pad_sd;', 1)
tb=tb.replace('  // DUT Connection Signals',decls+'\n  // DUT Connection Signals')
tb=tb.replace('endmodule',model+'  assign w_pad_io[4]=pad_sd;'+body+'\nendmodule')
(out/'tb_kws_fullsoc_stream.sv').write_text(tb)
