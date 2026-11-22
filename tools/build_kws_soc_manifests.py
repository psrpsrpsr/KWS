"""Generate merged V3 manifests from tracked inputs; preserve historical ZIPs."""
from pathlib import Path
import argparse
from collections import Counter
import json
import os
import zipfile

ROOT = Path(__file__).resolve().parents[1]
SOC = ROOT / 'soc/pulp_npu_v2'
BASE = ROOT / 'spec/integration/kws_soc_manifest_base_r1'
OLD = 'pulpissimo/working_dir/npu_v1/'
REMOVED = ('rtl/udma_camera/', 'rtl/udma_sdio/', 'rtl/udma_hyper/', 'rtl/udma_filter/')
SOC_MODULES = [
    'rtl/pulp_soc/rtl/pulp_soc/autonomy/soc_per_apb_gate.v',
    'rtl/pulp_soc/rtl/pulp_soc/autonomy/soc_per_sleep_guard.v',
    'rtl/pulp_soc/rtl/pulp_soc/debug/jtag_diag_transport.v',
    'rtl/pulp_soc/rtl/pulp_soc/soc_debug_controller.v',
    'rtl/pulp_soc/rtl/pulp_soc/soc_debug_per_guard.v',
]
ROOT_GATE = 'rtl/pulpissimo/hw/soc_per_root_gate.v'


def removed(path):
    return any(path.startswith(prefix) for prefix in REMOVED)


def convert(groups):
    canonical = [os.path.relpath(ROOT / line.strip(), SOC).replace('\\', '/')
                 for line in (ROOT / 'rtl/kws/soc/files.f').read_text().splitlines()
                 if line.strip() and not line.lstrip().startswith(('#', '//'))]
    result = []
    inserted = False
    for group in groups:
        new = dict(group)
        files = [f for f in group['files'] if not removed(f)]
        npu = [f for f in files if f.startswith('../../rtl/kws/') or
               f.startswith('../../generated/') or
               (OLD in f and not f.endswith('/abi2_kws_pulp_adapter.sv'))]
        if npu:
            if inserted:
                raise ValueError('More than one canonical NPU group')
            new['files'] = canonical
            new['incdirs'] = list(dict.fromkeys(
                [p for p in group['incdirs'] if not removed(p + '/')] + ['../..']))
            result.append(new)
            inserted = True
            files = [f for f in files if f not in npu]
            new = dict(group)
        if not files:
            continue
        if 'rtl/pulp_soc/rtl/pulp_soc/pulp_soc.sv' in files:
            at = files.index('rtl/pulp_soc/rtl/pulp_soc/soc_interconnect_wrap.sv')
            files[at:at] = [f for f in SOC_MODULES if f not in files]
        if 'rtl/pulpissimo/hw/pulpissimo.sv' in files and ROOT_GATE not in files:
            files.insert(0, ROOT_GATE)
        new['files'] = files
        new['incdirs'] = [p for p in group['incdirs'] if not removed(p + '/')]
        result.append(new)
    if not inserted:
        raise ValueError('Canonical NPU input group missing')
    flat = [f for g in result for f in g['files']]
    prior_counts = Counter(f for g in groups for f in g['files'])
    for name, count in Counter(flat).items():
        if count > max(1, prior_counts[name]):
            raise ValueError('New duplicate production source: ' + name)
    for f in flat:
        if not (SOC / f).is_file():
            raise FileNotFoundError(f)
        if removed(f):
            raise ValueError('Pruned IP reintroduced: ' + f)
        if OLD in f and not f.endswith('/abi2_kws_pulp_adapter.sv'):
            raise ValueError('Legacy embedded NPU reintroduced: ' + f)
    for suffix in ('/abi2_kws_axi_top.sv', '/kws_npu_abi2_pkg.sv'):
        if sum(f.endswith(suffix) for f in flat) != 1:
            raise ValueError('Exactly one production ' + suffix + ' is required')
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--original', type=Path, default=BASE,
                        help='Grouped input directory; default is tracked pre-merge V3')
    parser.add_argument('--check', action='store_true')
    args = parser.parse_args()
    for kind in ('rtl', 'sim'):
        groups = convert(json.loads((args.original / (kind + '.json')).read_text()))
        outputs = {
            kind + '.json': json.dumps(groups, indent=2) + '\n',
            kind + '.sources.txt': '\n'.join(f for g in groups for f in g['files']) + '\n',
        }
        for name, content in outputs.items():
            path = SOC / name
            if args.check:
                if path.read_text() != content:
                    raise ValueError('Stale merged V3 manifest: ' + name)
            else:
                path.write_text(content, encoding='utf-8', newline='\n')
        print(kind, sum(len(g['files']) for g in groups), 'merged V3 sources')
    archive = SOC / 'filelists_v3_quiet_gate_r1.zip'
    names = ['rtl.json', 'rtl.sources.txt', 'sim.json', 'sim.sources.txt']
    if args.check:
        with zipfile.ZipFile(archive) as bundle:
            if bundle.namelist() != names or any(
                    bundle.read(n) != (SOC / n).read_bytes() for n in names):
                raise ValueError('Stale merged V3 manifest archive')
    else:
        with zipfile.ZipFile(archive, 'w', compression=zipfile.ZIP_DEFLATED) as bundle:
            for name in names:
                info = zipfile.ZipInfo(name, date_time=(2026, 11, 22, 0, 0, 0))
                info.compress_type = zipfile.ZIP_DEFLATED
                bundle.writestr(info, (SOC / name).read_bytes())


if __name__ == '__main__':
    main()
