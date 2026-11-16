"""Run unwaived hierarchical SpyGlass diagnostics on LSF; never equate exit 0 with closure."""
import argparse,hashlib,json,re,subprocess
from pathlib import Path
from sram_analysis_overlay import overlay, SOURCE as SRAM_SOURCE
R=Path(__file__).resolve().parents[2]
p=argparse.ArgumentParser();p.add_argument('--out',required=True);p.add_argument('--scope',choices=['fifo','session','wrapper','soc'],required=True);p.add_argument('--normalize-port-defaults',action='store_true');p.add_argument('--functional',action='store_true');p.add_argument('--negative-consumer',action='store_true');p.add_argument('--struct-only',action='store_true');p.add_argument('--parent-reset-domains',action='store_true');p.add_argument('--optimized-memories',action='store_true');p.add_argument('--soc-production-mode',action='store_true');p.add_argument('--sram-analysis-overlay',action='store_true');a=p.parse_args()
o=Path(a.out).resolve();o.mkdir(parents=True,exist_ok=False)
top={'fifo':'kws_i2s_async_fifo','session':'kws_soc_stream_session','wrapper':'abi2_kws_axi_top','soc':'pulp_soc'}[a.scope]
files=['rtl/kws/soc/kws_i2s_async_fifo.sv'] if a.scope=='fifo' else (R/'rtl/kws/soc/files.f').read_text(encoding='utf-8').splitlines()
include_dirs=['','rtl/kws/frontend','rtl/kws/stream','generated/abi2','generated/hw']
defines=[];languages={};excluded=[]
if a.scope=='soc':
 groups=json.loads((R/'soc/pulp_npu_v2/rtl.json').read_text(encoding='utf-8'))
 files=[]
 for group in groups:
  for name,value in group['defines']:
   if name not in ['CV32E40P_TRACE_EXECUTION','TRACE_EXECUTION']:
    define=name+('='+str(value) if value is not None else '')
    if define not in defines:defines.append(define)
  for inc in group['incdirs']:
   rel=str((R/'soc/pulp_npu_v2'/inc).resolve().relative_to(R))
   if rel not in include_dirs:include_dirs.append(rel)
  for f in group['files']:
   rel=str((R/'soc/pulp_npu_v2'/f).resolve().relative_to(R))
   if any(x in rel for x in ['/rtl/tbtools/','/rtl/generic_fll/']) or rel.endswith(('/pad_functional.sv','/tb_fs_handler.sv')):
    excluded.append(rel);continue
   if rel not in files:files.append(rel)
   languages[rel]=group['file_type']
if a.scope=='soc':defines.append('SYNTHESIS')
if (a.soc_production_mode or a.parent_reset_domains) and a.scope!='soc':raise ValueError('production mode requires SoC scope')
if a.parent_reset_domains and not a.soc_production_mode:raise ValueError('parent reset domains require production mode: DFT bypass must be disabled')
report={'excluded_non_soc_or_simulation_files':excluded,'scope':a.scope,'reset_mode':('held deasserted; reset analysis excluded' if a.functional else 'reset transitions included'),'top':top,'waivers':[],'signoff':False,'source_sha256':{},'analysis_overlay':{},'normalized_port_defaults':a.normalize_port_defaults}
for helper in ['scripts/cdc/run_static.py','scripts/cdc/sram_analysis_overlay.py']:
 d=o/'sources'/helper;d.parent.mkdir(parents=True,exist_ok=True);d.write_bytes((R/helper).read_bytes())
 report['source_sha256'][helper]=hashlib.sha256(d.read_bytes()).hexdigest()
for f in files:
 d=o/'sources'/f;d.parent.mkdir(parents=True,exist_ok=True);d.write_bytes((R/f).read_bytes());report['source_sha256'][f]=hashlib.sha256(d.read_bytes()).hexdigest()
# Optional analysis-only normalization; originals remain frozen separately.
# Default-valued input ports are unsupported by this SpyGlass synthesis frontend.
# This is not an equivalence proof: all affected instantiations need audit.
if a.normalize_port_defaults:
 for f in files:
  d=o/'sources'/f;text=d.read_text(encoding='utf-8');edits=[];ports=[]
  # Mask comments with equal-length spaces so source offsets/line numbers stay valid.
  masked=re.sub(r'/\*.*?\*/|//[^\n]*',lambda m:re.sub(r'[^\n]',' ',m.group()),text,flags=re.S)
  for module in re.finditer(r'\bmodule\s+\w+',masked):
   end=masked.find(');',module.end())
   if end<0:raise ValueError('unterminated module header '+f)
   header=masked[module.end():end]
   pattern=r"(\binput\b[^,;=]*?\b(\w+)\s*)=\s*(?:\d+)?'[sS]?[bBdDhH]?[0-9a-fA-F_xXzZ]+"
   for m in re.finditer(pattern,header):
    ports.append(m.group(2));edits.append((module.end()+m.end(1),module.end()+m.end()))
  if ports:
   original=o/'originals'/f;original.parent.mkdir(parents=True,exist_ok=True);original.write_bytes(d.read_bytes())
   for start,end in reversed(edits):text=text[:start]+re.sub(r'[^\n]',' ',text[start:end])+text[end:]
   d.write_text(text,encoding='utf-8')
   report['analysis_overlay'][f]={'removed_defaults':ports,'analyzed_sha256':hashlib.sha256(d.read_bytes()).hexdigest()}
if a.sram_analysis_overlay:
 if a.scope!='soc':raise ValueError('SRAM overlay requires SoC scope')
 f=SRAM_SOURCE;d=o/'sources'/f;raw=d.read_bytes()
 original=o/'originals'/f;original.parent.mkdir(parents=True,exist_ok=True);original.write_bytes(raw)
 d.write_text(overlay(raw),encoding='utf-8')
 report['analysis_overlay'][f]={'contract':'SimInit=none only; memory/read/write/reset logic unchanged','analyzed_sha256':hashlib.sha256(d.read_bytes()).hexdigest()}
if a.negative_consumer:
 if a.scope!='session':raise ValueError('negative consumer requires session scope')
 f='rtl/kws/soc/kws_pcm_format_adapter.sv';d=o/'sources'/f
 original=o/'originals'/f;original.parent.mkdir(parents=True,exist_ok=True);original.write_bytes(d.read_bytes())
 text=d.read_text(encoding='utf-8');assert 'if(valid_i&&ready_o)' in text
 d.write_text(text.replace('if(valid_i&&ready_o)','if(ready_o)'),encoding='utf-8')
 report['analysis_overlay'][f]={'negative_mutation':'consume without valid','analyzed_sha256':hashlib.sha256(d.read_bytes()).hexdigest()}
# Include memories/header assets with their original paths.
for root in (['rtl/kws','generated']+(['soc/pulp_npu_v2/rtl'] if a.scope=='soc' else [])):
 for f in (R/root).rglob('*'):
  if not f.is_file() or f.suffix not in ['.svh','.vh']:continue
  rel=str(f.relative_to(R));d=o/'sources'/rel;d.parent.mkdir(parents=True,exist_ok=True);d.write_bytes(f.read_bytes());report['source_sha256'][rel]=hashlib.sha256(d.read_bytes()).hexdigest()
# Resolve literal includes, including headers named .sv (I2C and AXI IP).
pending=list(files);seen=set()
while pending:
 f=pending.pop()
 if f in seen:continue
 seen.add(f)
 for name in re.findall(r'`include\s+"([^"\n]+)"',(R/f).read_text(encoding='utf-8')):
  candidates=[(R/f).parent/name,R/name]+[R/inc/name for inc in include_dirs]
  found=next((x.resolve() for x in candidates if x.is_file()),None)
  if found is None:
   report.setdefault('unresolved_literal_includes',[]).append({'source':f,'include':name,'note':'may be inactive conditional; tool diagnostics decide'})
   continue
  rel=str(found.relative_to(R));dest=o/'sources'/rel
  if not dest.exists():dest.parent.mkdir(parents=True,exist_ok=True);dest.write_bytes(found.read_bytes())
  report['source_sha256'][rel]=hashlib.sha256(found.read_bytes()).hexdigest()
  parent=str(found.parent.relative_to(R))
  if parent not in include_dirs:include_dirs.append(parent)
  pending.append(rel)
srcclk='src_clk_i' if a.scope=='fifo' else 'i2s_clk_i'
dstclk='dst_clk_i' if a.scope=='fifo' else 'clk_i'
sg=[f'current_design {top}',f'clock -name {srcclk} -period 976.5625 -edge {{0 488.28125}} -domain AUDIO',f'clock -name {dstclk} -period 81.380208 -edge {{0 40.690104}} -domain SYS','reset -name rst_ni -value 0 -async']
header=(R/('rtl/kws/soc/'+top+'.sv')).read_text(encoding='utf-8').split(');',1)[0] if a.scope!='soc' else ''
header=re.sub(r'//[^\n]*','',header)
if a.scope=='soc':
 sg=['current_design pulp_soc']
 for clk,period in [('soc_clk_i',81.380208),('per_clk_i',81.380208),('slow_clk_i',30517),('jtag_tck_i',100)]:
  sg.append(f'clock -name {clk} -period {period} -edge {{0 {period/2}}} -domain {clk}')
 for rst in ['soc_rstn_synced_i','per_rstn_synced_i','slow_clk_rstn_synced_i','soc_cluster_cdc_rst_ni']:
  sg.append(f'reset -name {rst} -value 0 -async')
 if a.soc_production_mode:
  sg += ['reset -name jtag_trst_ni -value 0 -async',
         'set_case_analysis -name dft_test_mode_i -value 0',
         'set_case_analysis -name dft_cg_enable_i -value 0']
  report['production_mode_basis']='pulpissimo.sv: s_dft_test_en=0 and s_dft_cg_en=0; JTAG TRST active-low. SYS/PER remain independent; no I2S CSR forced.'
 if a.parent_reset_domains:
  for rst,clk in [('soc_rstn_synced_i','soc_clk_i'),('per_rstn_synced_i','per_clk_i'),('slow_clk_rstn_synced_i','slow_clk_i')]:
   sg.append(f'input -name {rst} -clock {clk}')
  report['reset_boundary_basis']='pulpissimo.sv i_rstgen_soc_clk/i_rstgen_per_clk/i_rstgen_slow_clk: shared global reset, independently synchronized release; input constraints identify source domains, async reset declarations retained'
 report['limitation']='SoC discovery only: external ports/generated clocks/modes not fully constrained; no signoff'
 if a.functional:raise ValueError('SoC functional mode requires reviewed mode constraints')
for direction,segment in re.findall(r'\b(input|output)\s+(.*?)(?=\binput\b|\boutput\b|$)',header,re.S):
 segment=re.sub(r'\[[^]]*\]','',segment)
 names=re.findall(r'\b[A-Za-z_]\w*\b',segment)
 for name in names:
  if name in ['logic','wire','reg','signed','integer','int'] or name in [srcclk,dstclk,'rst_ni']:continue
  if not re.search(r'\b'+re.escape(name)+r'\s*(?:,|$)',segment):continue
  if a.scope=='fifo':clock=srcclk if name in ['src_data_i','src_valid_i','src_ready_o'] else dstclk
  else:clock=srcclk if name in ['i2s_data_i','i2s_seq_i','i2s_channel_i','i2s_valid_i','i2s_ready_o'] else dstclk
  sg.append(f'{direction} -name {name} -clock {clock}')
sg += [f'gray_signals -name {top}.wgray {top}.rgray'] if a.scope=='fifo' else []
if a.functional:sg.append('set_case_analysis -name rst_ni -value 1')
(o/'constraints.sgdc').write_text('\n'.join(sg)+'\n')
tcl=['new_project cdc -f',f'set_option top {top}','set_option enableSV yes','set_option enableSV09 yes','set_option mthresh 1048576','set_option sgsyn_loop_limit 8192']
if a.optimized_memories:
 tcl += ['set_option handlememory yes','set_option mthresh 4096']
 report['memory_analysis']='SpyGlass handlememory yes / mthresh 4096: tool memory optimization; inspect inference and blackbox reports; not protocol proof'
tcl += ['set_option incdir {'+' '.join(str(o/'sources'/x) for x in include_dirs if (o/'sources'/x).is_dir())+'}']
if a.scope=='soc':
 tcl += ['set_option param {pulp_soc.USE_HWPE=0 pulp_soc.SIM_STDOUT=0 pulp_soc.NPU_CU_ENABLE=1 pulp_soc.NPU_AUDIO_TASK_ENABLE=1 pulp_soc.NPU_I2S_STREAM_ENABLE=1}']
 report['top_parameter_overrides']={'USE_HWPE':0,'SIM_STDOUT':0,'NPU_CU_ENABLE':1,'NPU_AUDIO_TASK_ENABLE':1,'NPU_I2S_STREAM_ENABLE':1,'basis':'pulpissimo default parameters'}
if defines:tcl += ['set_option define {'+' '.join(defines)+'}']
tcl += [f'read_file -type {languages.get(f,"verilog")} {o/"sources"/f}' for f in files]
tcl += [f'read_file -type sgdc {o/"constraints.sgdc"}']
if not a.struct_only:tcl += ['current_goal cdc/cdc_setup','run_goal']
tcl += ['current_goal cdc/cdc_verify_struct','run_goal','save_project','exit']
(o/'run.tcl').write_text('\n'.join(tcl)+'\n')
with (o/'tool.log').open('w') as log:
 r=subprocess.run(['/apps/EDAs/synopsys/2025/spyglass/X-2025.06-SP2/SPYGLASS_HOME/bin/sg_shell','-tcl',str(o/'run.tcl')],cwd=o,stdout=log,stderr=subprocess.STDOUT)
report['returncode']=r.returncode
(o/'report.json').write_text(json.dumps(report,indent=2)+'\n')
raise SystemExit(r.returncode)
