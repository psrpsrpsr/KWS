"""Four-state differential simulation for the restricted CDC SRAM overlay."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
from sram_analysis_overlay import SOURCE, overlay

root = Path(__file__).resolve().parents[2]
p = argparse.ArgumentParser()
p.add_argument('--out', required=True)
a = p.parse_args()
out = Path(a.out).resolve()
out.mkdir(parents=True, exist_ok=False)
os.environ['MTI_VCO_MODE'] = '64'
report = {'passed': False, 'scope': 'SimInit=none, single-port 32-bit, latency 0/1/2; simulation, not formal', 'sources': {}, 'runs': []}
for name in [SOURCE, 'scripts/cdc/sram_analysis_overlay.py', 'scripts/cdc/run_sram_analysis_check.py', 'tb/v1/soc/tb_tc_sram_analysis.sv']:
    raw = (root / name).read_bytes()
    dst = out / 'sources' / name
    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_bytes(raw)
    report['sources'][name] = hashlib.sha256(raw).hexdigest()
raw = (out / 'sources' / SOURCE).read_bytes()
adapted = overlay(raw)
(out / 'analysis.sv').write_text(adapted, encoding='utf-8')
(out / 'reference.sv').write_text(raw.decode('utf-8').replace('module tc_sram #(', 'module tc_sram_reference #('), encoding='utf-8')
tb = out / 'sources/tb/v1/soc/tb_tc_sram_analysis.sv'


def run(cmd, name, check=True):
    with (out / (name + '.log')).open('w') as log:
        r = subprocess.run(cmd, cwd=str(out), stdout=log, stderr=subprocess.STDOUT, timeout=180)
    text = (out / (name + '.log')).read_text(encoding='utf-8', errors='replace')
    if check and (r.returncode or '** Error:' in text or '** Fatal:' in text):
        raise RuntimeError(name)
    return r.returncode, text


try:
    run(['vlib', 'work'], 'library')
    run(['vlog', '-64', '-sv', 'analysis.sv', 'reference.sv', str(tb)], 'compile')
    for latency in [0, 1, 2]:
        for seed in [1, 17, 20261116]:
            name = 'latency{}_seed{}'.format(latency, seed)
            _, text = run(['vsim', '-64', '-c', '-t', '1ps', '-sv_seed', str(seed), 'tb_tc_sram_analysis', '-gLATENCY='+str(latency), '-do', 'onerror {quit -code 1}; onbreak {quit -code 2}; run -all; quit -code 0'], name)
            assert 'TC_SRAM_ANALYSIS_PASS' in text, name
            report['runs'].append({'case': name, 'passed': True})
    # This unsupported use must not silently produce an analysis result.
    _, text = run(['vsim', '-64', '-c', 'tc_sram', '-gSimInit=random', '-do', 'quit -code 0'], 'unsupported_random', False)
    assert 'CDC_ANALYSIS_REQUIRES_SIMINIT_NONE' in text and ('Error' in text or 'failed' in text)
    report['runs'].append({'case': 'unsupported_random', 'rejected': True})
    old = 'rdata_o[i] = rdata_q[i][0];'
    assert adapted.count(old) == 1
    (out / 'mutant.sv').write_text(adapted.replace(old, "rdata_o[i] = rdata_q[i][0] ^ data_t'(1);"), encoding='utf-8')
    run(['vlog', '-64', '-sv', 'mutant.sv', str(tb)], 'compile_mutant')
    _, text = run(['vsim', '-64', '-c', 'tb_tc_sram_analysis', '-gLATENCY=1', '-do', 'onerror {quit -code 1}; onbreak {quit -code 2}; run -all; quit -code 0'], 'negative_data', False)
    assert '** Fatal: mismatch' in text and 'TC_SRAM_ANALYSIS_PASS' not in text
    report['runs'].append({'case': 'corrupted_read_data', 'detected': True})
    report['passed'] = True
finally:
    (out / 'report.json').write_text(json.dumps(report, indent=2)+'\n')
print('SRAM_ANALYSIS_CHECK_PASS')
