"""Build the stage-one VQ03 bare-metal SoC acceptance image and its MMIO table."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import struct
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--zig', required=True, type=Path)
    p.add_argument('--objcopy', default='objcopy')
    p.add_argument('--live', action='store_true', help='listen indefinitely with no reference scores')
    p.add_argument('--fixture', required=True, type=Path)
    p.add_argument('--out', required=True, type=Path)
    p.add_argument('--profile', choices=('vq03','vq04'), default='vq03')
    a = p.parse_args()
    out = a.out.resolve()
    fixture = a.fixture.resolve()
    meta = json.loads((fixture / 'quiet_pcm_manifest.json').read_text())
    for file, digest in meta['file_sha256'].items():
        if sha(fixture / file) != digest:
            raise ValueError(file)
    banks = json.loads((fixture / 'model/model_manifest.json').read_text())
    if banks['image_sha256'] != meta['binding']['image_sha256']:
        raise ValueError('bank manifest does not match the PCM model')
    for file, desc in banks['files'].items():
        if sha(fixture / 'model' / file) != desc['sha256']:
            raise ValueError(file)
    samples = int((fixture / 'quiet_pcm_counts.mem').read_text().split()[0], 16)
    subprocess.run([sys.executable, str(ROOT / 'scripts/fullsoc/build_firmware.py'),
                    '--vq03-c-data', '--profile', a.profile, '--samples', str(samples), '--out', str(out),
                    '--fixture', str(fixture)], check=True)
    zig = str(a.zig.resolve())
    elf = out / 'firmware.elf'
    cmd = [zig, 'cc', '-target', 'riscv32-freestanding-none',
           '-mcpu=generic_rv32+m+c+zicsr', '-mabi=ilp32', '-Oz',
           '-ffreestanding', '-fno-builtin', '-msmall-data-limit=0', '-nostdlib',
           '-T', 'sw/fullsoc/link.ld', '-DKWS_MODEL_' + a.profile.upper(), '-Isw/include',
           '-I' + str(out), 'sw/fullsoc/start.S', 'sw/fullsoc/acceptance.c', '-o', str(elf)]
    if a.live:
        cmd.insert(2, '-DKWS_COMMAND_LIVE')
    subprocess.run(cmd, cwd=ROOT, env=dict(os.environ, ZIG_GLOBAL_CACHE_DIR=str(out.parent / 'zigcache')), check=True)
    header = elf.read_bytes()[:52]
    if header[:6] != b'\x7fELF\x01\x01' or struct.unpack_from('<H', header, 18)[0] != 243:
        raise ValueError('expected little-endian RV32 ELF')
    if struct.unpack_from('<I', header, 24)[0] != 0x1c008000:
        raise ValueError('unexpected boot entry')
    code = out / 'code.srec'
    subprocess.run([a.objcopy, '-I', 'elf32-little', '-O', 'srec', '--srec-forceS3',
                    str(elf), str(code)], check=True)
    rows = code.read_text().splitlines()
    image = out / 'firmware.srec'
    data = (out / 'vq03_data.srec').read_text().splitlines()
    if a.live:
        config = (out / 'fixture_config.h').read_text().splitlines()
        gold = int(next(line.split()[2][:-1] for line in config if line.startswith('#define FIXTURE_GOLD ')))
        data = [r for r in data if int(r[4:12], 16) < gold]
    image.write_text('\n'.join([r for r in rows if r.startswith('S3')] +
                              data +
                              [r for r in rows if r.startswith('S7')]) + '\n')
    manifest = dict(mode='live' if a.live else 'acceptance', model=meta['binding'], irq_batch=10, irq_timeout=1228800,
                    compiler=subprocess.check_output([zig, 'version']).decode().strip(),
                    compiler_sha256=sha(Path(zig)), elf_sha256=sha(elf), srec_sha256=sha(image))
    manifest['firmware_source_sha256'] = {name: sha(ROOT / name) for name in (
        'sw/fullsoc/acceptance.c', 'sw/fullsoc/link.ld', 'sw/fullsoc/start.S',
        'sw/include/kws_command.h', 'sw/include/kws_stream_soc_v1.h')}
    (out / 'firmware.json').write_text(json.dumps(manifest, indent=2) + '\n')


if __name__ == '__main__':
    main()
