"""Small Questa regressions for result publication and interrupt CSR semantics.

Run via the site's LSF environment, never on its login node.
"""
import argparse, hashlib, json, subprocess, os
from pathlib import Path

R = Path(__file__).resolve().parents[2]
os.environ['MTI_VCO_MODE'] = '64'
p = argparse.ArgumentParser()
p.add_argument('--out', required=True)
a = p.parse_args()
out = Path(a.out).resolve()
out.mkdir(parents=True, exist_ok=False)
files = ['generated/abi2/kws_npu_abi2_pkg.sv',
         'rtl/kws/compute/abi2_runtime_pkg.sv',
         'rtl/kws/control/abi2_kws_csr.sv',
         'tb/v1/abi2_axi/abi2_csr_abort_join_tb.sv']
files += (R/'tb/v1/soc/writer_files.f').read_text().splitlines()
files += ['soc/pulp_npu_v2/rtl/pulp_soc/rtl/pulp_soc/autonomy/soc_access_guard.v',
          'tb/v1/soc/fullsoc/soc_debug_guard_tb.sv']
report = {'passed': False, 'source_sha256': {}, 'runs': []}
for f in files:
    dest = out/'sources'/f
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_bytes((R/f).read_bytes())
    report['source_sha256'][f] = hashlib.sha256(dest.read_bytes()).hexdigest()
def run(cmd, name):
    with (out/(name+'.log')).open('w') as log:
        subprocess.run(cmd, cwd=str(out), stdout=log, stderr=subprocess.STDOUT,
                       timeout=120, check=True)
    text = (out/(name+'.log')).read_text()
    if '** Error:' in text or '** Fatal:' in text:
        raise RuntimeError(name+' simulator error')
    return text
try:
    run(['vlib','work'], 'vlib')
    run(['vlog','-64','-sv','-mfcu']+[str(out/'sources'/f) for f in files], 'compile')
    for name, top, opts, marker in [
        ('legacy', 'abi2_csr_abort_join_tb', [], 'D07_JOIN_PASS'),
        ('irq', 'abi2_csr_abort_join_tb', ['-gSTREAM_IRQ=1'], 'STREAM_RESULT_IRQ_PASS'),
        ('writer', 'kws_soc_writer_tb', [], 'kws_soc_writer_tb PASS'),
        ('guard', 'soc_debug_guard_tb', [], 'SOC_DEBUG_GUARD_PASS')]:
        text = run(['vsim','-64','-c',top]+opts+['-do',
                   'onerror {quit -code 1}; onbreak {quit -code 2}; run -all; quit -code 0'], name)
        assert marker in text, name
        report['runs'].append({'case':name,'passed':True})
    report['passed'] = True
finally:
    (out/'report.json').write_text(json.dumps(report,indent=2)+'\n')
print('IRQ_UNITS_PASS')
