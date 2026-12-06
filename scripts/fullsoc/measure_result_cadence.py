"""Measure result IRQ assertion at one and ten records using a 10 ms publication cadence."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
FILES = ['generated/abi2/kws_npu_abi2_pkg.sv', 'generated/soc/kws_soc_pkg.sv',
         'generated/hw/kws_macro_profile_pkg.sv', 'rtl/kws/compute/abi2_runtime_pkg.sv',
         'rtl/kws/control/abi2_kws_csr.sv', 'tb/v1/abi2_axi/abi2_csr_abort_join_tb.sv',
         'tb/v1/abi2_axi/kws_command_cadence_tb.sv']


def summarize(log):
    rows = re.findall(r'^CADENCE_(PUB|IRQ) (\d+) (\d+) (\d+)', log, re.M)
    if 'CADENCE_PASS' not in log:
        raise ValueError('incomplete simulation')
    waits = {}
    for size in (1, 10):
        pubs = [int(t) for kind, b, _, t in rows if kind == 'PUB' and int(b) == size]
        irqs = [int(t) for kind, b, _, t in rows if kind == 'IRQ' and int(b) == size]
        assert len(pubs) == 11 and len(irqs) == (11 if size == 1 else 2)
        waits[size] = [next(t for t in irqs if t >= pub) - pub for pub in pubs]
    delta = [b - a for a, b in zip(waits[1], waits[10])]
    return dict(clock_hz=12288000, frame_period_cycles=122880, waits_cycles=waits,
                extra_ms=[x / 12288 for x in delta],
                sources_sha256={f: hashlib.sha256((ROOT / f).read_bytes()).hexdigest() for f in FILES})


if __name__ == '__main__':
    p = argparse.ArgumentParser()
    p.add_argument('--xsim-bin', type=Path, required=True)
    p.add_argument('--out', type=Path, required=True)
    args = p.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=False)
    for name, argv in [('xvlog', ['--sv', *[str(ROOT / f) for f in FILES]]),
                       ('xelab', ['kws_command_cadence_tb', '-s', 'cadence', '--timescale', '1ns/1ps']),
                       ('xsim', ['cadence', '-testplusarg', 'CADENCE', '-runall', '-onfinish', 'quit', '-onerror', 'quit'])]:
        with (out / (name + '.txt')).open('w') as log:
            subprocess.run([str(args.xsim_bin / (name + '.bat')), *argv], cwd=out,
                           check=True, stdout=log, stderr=subprocess.STDOUT, timeout=240)
    (out / 'result.json').write_text(json.dumps(summarize((out / 'xsim.txt').read_text()), indent=2))
