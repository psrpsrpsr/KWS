"""Emit pair-checked VQ03 includes and simulator filelist for a PULP SoC build."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from scripts.run_kws_stream_rtl import validate_quiet_template_selection, validate_schedule_selection

ROM_SHA = 'aa33b8ec13a8a5e6bd132dbcc38e22363c40dcfc68066874005e2fea24d077ed'


def prepare(deployment, profile_name='vq03'):
    candidate = deployment / 'candidate'
    stream = candidate / 'stream'
    fixture = deployment / 'fixture'
    rom = stream / 'quiet_template/kws_quiet_template.svh'
    schedule = stream / 'kws_stream_schedule_rom.svh'
    selected = validate_schedule_selection(fixture, schedule)
    template = validate_quiet_template_selection(fixture, rom, rom.with_name('manifest.json'))
    profile = json.loads((ROOT / 'spec/soc/kws_stream_soc_v1.json').read_text())['model_profiles'][profile_name]
    if (selected['image_sha256'], selected['schedule_sha256'], template['include_sha256']) != (
            profile['MODEL_IMAGE_SHA256'], profile['MODEL_SCHEDULE_SHA256'], (ROM_SHA if profile_name == 'vq03' else 'eaa3866629a9bcb3efcd0e6442411d4c895b3c40e76ecbd1dfc408a6d8b1ef0f')):
        raise ValueError('expected frozen VQ03/PQ03 image, schedule and learned template')
    for name in ('live', 'firmware'):
        meta = json.loads((deployment / name / 'firmware.json').read_text())
        if (meta['model']['image_sha256'] != selected['image_sha256'] or
            hashlib.sha256((deployment / name / 'firmware.srec').read_bytes()).hexdigest() != meta['srec_sha256']):
            raise ValueError('firmware pairing mismatch: ' + name)
    out = deployment / 'soc_include'
    dest = out / 'generated/stream'
    dest.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(schedule, dest / 'kws_stream_selected_schedule.svh')
    shutil.copyfile(rom, dest / 'kws_quiet_template_selected.svh')
    flags = ['KWS_MACRO_PROFILE_N32_M4', 'KWS_STREAM_PROFILE_SELECTED', 'KWS_STREAM_PROFILE_' + profile_name.upper(),
             'KWS_QUIET_TEMPLATE_SELECTED', 'KWS_PULP_QUIET_ENABLE']
    # Paths are relative to the project root. This overlay precedes normal SoC source paths.
    (out / (profile_name + '.f')).write_text('+incdir+' + out.relative_to(ROOT).as_posix() + '\n' +
                                ''.join('+define+' + flag + '\n' for flag in flags))


if __name__ == '__main__':
    p = argparse.ArgumentParser()
    p.add_argument('deployment', type=Path)
    p.add_argument('--profile', choices=('vq03','vq04'), default='vq03')
    args = p.parse_args()
    prepare(args.deployment.resolve(), args.profile)
