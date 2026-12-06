"""Prepare a VQ03 full-SoC run in a new, isolated directory, using the stage-one release."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tarfile

ROOT = Path(__file__).resolve().parents[2]
BASE = '416028bb0fa36d1ba1522f10b3b403699c0e2f37'


def prepare(out, deployment, mode, firmware_root, profile='vq03'):
    out.mkdir(parents=True, exist_ok=False)
    files = ['rtl/kws', 'rtl/v1', 'generated', 'soc/pulp_npu_v2/rtl',
             'soc/pulp_npu_v2/sim.json', 'sw/fullsoc', 'sw/include', 'scripts/fullsoc',
             'tb/v1/models/abi2_cim_macro_model.sv', 'tb/v1/soc/fullsoc']
    names = subprocess.check_output(['git', 'ls-tree', '--name-only', BASE], cwd=ROOT).decode().splitlines()
    files.extend(n for n in names if Path(n).suffix in ('.sv', '.svh', '.v', '.vh', '.mem', '.hex', '.bin', '.rom'))
    with subprocess.Popen(['git', 'archive', '--format=tar', BASE] + files, cwd=ROOT, stdout=subprocess.PIPE) as git:
        with tarfile.open(fileobj=git.stdout, mode='r|') as archive:
            archive.extractall(out, filter='data')
        if git.wait():
            raise ValueError('unable to read frozen source revision')
    for path in ('scripts/fullsoc/questa_integrity.py', 'scripts/fullsoc/build_testbench.py',
                 'scripts/fullsoc/run_questa.py', 'tb/v1/soc/fullsoc/vq03_cpu_trace.svh',
                 'sw/fullsoc/acceptance.c', 'sw/include/kws_command.h'):
        shutil.copyfile(ROOT / path, out / path)
    if profile == 'vq04':
        for path in ('generated/soc/kws_soc_pkg.sv', 'sw/include/kws_stream_soc_v1.h',
                     'soc/pulp_npu_v2/rtl/pulpissimo/working_dir/npu_v1/rtl/v1/abi2_axi/abi2_kws_pulp_adapter.sv'):
            shutil.copyfile(ROOT / path, out / path)
    overlay = deployment / 'soc_include'
    for file in (overlay / 'generated/stream').glob('*.svh'):
        shutil.copyfile(file, out / 'generated/stream' / file.name)
    manifest = out / 'soc/pulp_npu_v2/sim.json'
    groups = json.loads(manifest.read_text())
    defines = [row.split('+')[-1] for row in (overlay / (profile + '.f')).read_text().splitlines() if row.startswith('+define+')]
    for group in groups:
        if group['file_type'] != 'vhdl':
            group['defines'].extend([name, None] for name in defines if name not in dict(group['defines']))
    manifest.write_text(json.dumps(groups))
    fixture = out / 'fixture'
    (fixture / 'pcm_fixture').mkdir(parents=True)
    pcm = deployment / 'fixture/quiet_pcm_samples.mem'
    meta = json.loads((pcm.parent / 'quiet_pcm_manifest.json').read_text())
    if hashlib.sha256(pcm.read_bytes()).hexdigest() != meta['file_sha256'][pcm.name]:
        raise ValueError('unexpected PCM fixture')
    shutil.copyfile(pcm, fixture / 'pcm_fixture/pcm.mem')
    fw = firmware_root / ('firmware' if mode == 'acceptance' else 'live')
    for name in ('firmware.srec', 'firmware.json', 'fixture_config.h'):
        shutil.copyfile(fw / name, fixture / name)
    info = json.loads((fixture / 'firmware.json').read_text())
    for path, expected in info['firmware_source_sha256'].items():
        if hashlib.sha256((out / path).read_bytes()).hexdigest() != expected:
            raise ValueError('firmware source mismatch: ' + path)
    if info['model'] != meta['binding'] or info['mode'] != mode:
        raise ValueError('firmware/fixture mismatch')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--deployment', type=Path, default=ROOT / 'build/str220')
    parser.add_argument('--mode', choices=['live', 'acceptance'], required=True)
    parser.add_argument('--firmware-root', type=Path, required=True)
    parser.add_argument('--profile', choices=('vq03','vq04'), default='vq03')
    args = parser.parse_args()
    prepare(args.out, args.deployment, args.mode, args.firmware_root, args.profile)
