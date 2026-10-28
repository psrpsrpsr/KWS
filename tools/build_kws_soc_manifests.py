"""Select canonical V3 STR1 RTL in the supplied grouped SoC manifests.

Paths in rtl.json/sim.json stay relative to soc/pulp_npu_v2. Group defines and
include directories are retained; only the obsolete embedded NPU is replaced.
The original input is archived separately, not used as a second active build.
"""
from pathlib import Path
import argparse
import json
import os
import zipfile

ROOT = Path(__file__).resolve().parents[1]
SOC = ROOT / 'soc/pulp_npu_v2'
OLD = 'pulpissimo/working_dir/npu_v1/'


def convert(groups):
    result = []
    inserted = False
    gpio_stage_present = any('rtl/gpio/src/gpio_input_stage.sv' in g['files'] for g in groups)
    cpu_wrapper = 'rtl/cv32e40p/bhv/cv32e40p_wrapper.sv'
    cpu_wrapper_present = any(cpu_wrapper in g['files'] for g in groups)
    canonical = [os.path.relpath(ROOT / line, SOC).replace('\\', '/')
                 for line in (ROOT / 'rtl/kws/soc/files.f').read_text().splitlines()
                 if line.strip() and not line.startswith(('#', '//'))]
    for group in groups:
        files = group['files']
        if any(OLD in name for name in files) and not inserted:
            new = dict(group)
            new['files'] = canonical
            new['incdirs'] = list(dict.fromkeys([*group['incdirs'], '../..']))
            result.append(new)
            inserted = True
        retained = [name for name in files if OLD not in name or
                    name.endswith('/abi2_kws_pulp_adapter.sv')]
        if retained:
            new = dict(group)
            # The supplied manifest omitted a real child instantiated by gpio.
            # Add the existing production source, without replacing GPIO logic.
            gpio = 'rtl/gpio/src/gpio.sv'
            stage = 'rtl/gpio/src/gpio_input_stage.sv'
            if gpio in retained and not gpio_stage_present:
                retained.insert(retained.index(gpio), stage)
            # fc_subsystem selects this existing wrapper unless SYNTHESIS,
            # PULP_FPGA_EMUL or VERILATOR is defined. The supplied RTL manifest
            # defines none of them, although it omitted the wrapper. SIM already
            # carries it in a separate tracing group and must keep that group.
            if 'rtl/cv32e40p/rtl/cv32e40p_core.sv' in retained and not cpu_wrapper_present:
                retained.append(cpu_wrapper)
                cpu_wrapper_present = True
            new['files'] = retained
            result.append(new)
    if not inserted:
        raise ValueError('Original embedded NPU group not found')
    allfiles = [name for group in result for name in group['files']]
    for name in allfiles:
        if not (SOC / name).is_file():
            raise FileNotFoundError(name)
    if sum(name.endswith('/abi2_kws_axi_top.sv') for name in allfiles) != 1:
        raise ValueError('Exactly one NPU top must be selected')
    if sum(name.endswith('/kws_npu_abi2_pkg.sv') for name in allfiles) != 1:
        raise ValueError('Exactly one numerical ABI package must be selected')
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--original', type=Path,
                        default=ROOT/'build/kws_soc_str1_v1/soc_original/pulp_npu_v2')
    parser.add_argument('--check', action='store_true')
    args = parser.parse_args()
    for kind in ('rtl', 'sim'):
        groups = convert(json.loads((args.original / (kind+'.json')).read_text()))
        outputs = {
            kind+'.json': json.dumps(groups, indent=2)+'\n',
            kind+'.sources.txt': '\n'.join(f for g in groups for f in g['files'])+'\n',
        }
        for name, content in outputs.items():
            path = SOC/name
            if args.check:
                if path.read_text() != content:
                    raise ValueError('Stale V3 manifest: '+name)
            else:
                path.write_text(content, encoding='utf-8', newline='\n')
        print(kind, sum(len(g['files']) for g in groups), 'V3 sources')
    # Keep the user-supplied filelists.zip immutable as an input snapshot.
    # A distinctly named archive carries the upgraded active manifests.
    archive = SOC/'filelists_v3_layout_r1.zip'
    names = ['rtl.json', 'rtl.sources.txt', 'sim.json', 'sim.sources.txt']
    if args.check:
        with zipfile.ZipFile(archive) as bundle:
            if bundle.namelist() != names or any(bundle.read(n) != (SOC/n).read_bytes() for n in names):
                raise ValueError('Stale V3 filelist archive')
    else:
        with zipfile.ZipFile(archive, 'w', compression=zipfile.ZIP_DEFLATED) as bundle:
            for name in names:
                info = zipfile.ZipInfo(name, date_time=(2026, 10, 28, 0, 0, 0))
                info.compress_type = zipfile.ZIP_DEFLATED
                bundle.writestr(info, (SOC/name).read_bytes())


if __name__ == '__main__':
    main()
