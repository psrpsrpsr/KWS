from pathlib import Path
import zipfile,json,re,hashlib
R=Path.cwd();o=R/'build/fullsoc_kc705_probe_20261108';s=o/'source';s.mkdir()
with zipfile.ZipFile(R/'releases/kws-str1-ext-r1-20261105/acceptance_assets.zip') as z:
 for n in z.namelist():
  if n.startswith(('rtl/','soc/','generated/','tb/v1/models/')):
   p=s/n;p.parent.mkdir(parents=True,exist_ok=True);p.write_bytes(z.read(n))
# Functional Macro model is explicit digital emulation, never an ASIC macro area claim.
p=s/'tb/v1/models/abi2_cim_macro_model.sv'
if not p.exists():
 p.parent.mkdir(parents=True,exist_ok=True);p.write_bytes((R/'tb/v1/models/abi2_cim_macro_model.sv').read_bytes())
text=(s/'soc/pulp_npu_v2/rtl/pulpissimo/hw/pulpissimo.sv').read_text()
a=text.index('module pulpissimo');b=text.index('\n);',a)+3;header=text[a:b].replace('module pulpissimo','module pulpissimo_kc705_probe',1)
internal=[];lines=[]
for line in header.splitlines():
 m=re.match(r'\s*(input|output)\s+(.*?)\s+(npu_macro_\w+)\s*,?\s*$',line)
 if m:internal.append('  '+m[2]+' '+m[3]+';')
 else:lines.append(line)
header='\n'.join(lines);header=re.sub(r',\s*\n\);','\n);',header)
mp={'clk_i':'npu_soc_clk_o','rst_ni':'npu_soc_rst_no'}
for n in ['cim_en','cim_row_addr','xin','wsignd_cfg','reuse_count_cfg','global_rw_en','global_rw_mode','global_row_addr','global_wdata','global_bwen']:mp[n+'_i']='npu_macro_'+n+'_o'
for n in ['compute_ready','acc_out','acc_valid','global_ready','global_done','err_valid','err_code']:mp[n+'_o']='npu_macro_'+n+'_i'
wrapper=header+'\n'+'\n'.join(internal)+'\npulpissimo #(.SIM_STDOUT(0)) u_soc(.*);\nabi2_cim_macro_model u_macro(\n'+',\n'.join('.'+k+'('+v+')' for k,v in mp.items())+'\n);\nendmodule\n'
(s/'pulpissimo_kc705_probe.sv').write_text(wrapper)
groups=json.loads((s/'soc/pulp_npu_v2/rtl.json').read_text());base=s/'soc/pulp_npu_v2'
def q(x):return '{'+str(x).replace('\\','/')+'}'
incs=sorted({str((base/p).resolve()) for g in groups for p in g['incdirs']});defs=sorted({k+('='+str(v) if v is not None else '') for g in groups for k,v in g['defines'] if k not in ['TARGET_RTL_SIM','TARGET_SIM','TRACE_EXECUTION','CV32E40P_TRACE_EXECUTION'] }|{'EXTERNAL_CLOCK','XSIM'})
t=['set_param general.maxThreads 2','create_project -in_memory -part xc7k325tffg900-2','set_property include_dirs [list '+' '.join(q(x) for x in incs)+'] [current_fileset]','set_property verilog_define [list '+' '.join(q(x) for x in defs)+'] [current_fileset]']
seen=set()
for g in groups:
 for f in g['files']:
  p=(base/f).resolve()
  if p in seen:continue
  seen.add(p);assert p.is_file(),p
  t.append(('read_vhdl -vhdl2008 ' if g['file_type']=='vhdl' else 'read_verilog -sv ')+q(p))
t+=['read_verilog -sv '+q(s/'tb/v1/models/abi2_cim_macro_model.sv'),'read_verilog -sv '+q(s/'pulpissimo_kc705_probe.sv'),'synth_design -top pulpissimo_kc705_probe -part xc7k325tffg900-2 -mode out_of_context','report_utilization -hierarchical -file utilization_hierarchical.rpt','report_utilization -file utilization.rpt','write_checkpoint -force post_synth.dcp','puts FULLSOC_SYNTH_COMPLETED']
(o/'probe.tcl').write_text('\n'.join(t)+'\n');(o/'source_hashes.json').write_text(json.dumps({str(p.relative_to(s)):hashlib.sha256(p.read_bytes()).hexdigest() for p in seen},indent=2));print(len(seen),'sources; wrapper and digital Macro connected')
