"""Promote a frozen 220-step or session-24 model and its matched template."""
import argparse
import hashlib
from pathlib import Path
import shutil
import sys

import numpy as np
import torch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from scripts.research.build_kws_quiet_pcm_fixture import build as pcm_fixture
from tools import kws_quiet_candidate_export as ex
from tools.kws_stream_common import QUIET_220_IMAGE_IDS, QUIET_E24_IMAGE_IDS

SOURCE_SHA = '21e244211d863ea2d9826c98f5e77e7c0c7610579debfd0ed3c16c4138ffb85e'


def build(src, out, *, e24=False):
    ids = QUIET_E24_IMAGE_IDS if e24 else QUIET_220_IMAGE_IDS
    source_sha = "9850a19740d2c6fd234b8f55fd7f8991c54410e442d168a6d528c55ee04ec745" if e24 else SOURCE_SHA
    model = ex.CandidateSilenceEvaluator(src, expected_image_sha256=source_sha)
    if e24:
        receipt = ex.read_json(src / 'candidate.json')
        archive = ex.read_json(ROOT / 'releases/firstword-session25/assets_manifest.json')
        receipt_path = 'build/firstword_session25/full/e24/candidate/candidate.json'
        digest = next(entry['sha256'] for entry in archive['files'] if entry['path'] == receipt_path)
        if hashlib.sha256((src / 'candidate.json').read_bytes()).hexdigest() != digest or receipt['template'] != model.template:
            raise ValueError('candidate or quiet template differs from archived full/e24')
        lock = ex.read_json(ROOT / 'docs/verification/firstword_session25/lock.json')
        if lock['full'] != 24 or model.binding['image_sha256'] != ex.read_json(ROOT / 'docs/verification/firstword_session25/balanced_full24.json')['image']:
            raise ValueError('checkpoint differs from development selection')
    else:
        frozen = ex.read_json(ROOT / 'docs/verification/vq01_expanded_r5/finite.json')['binding']['candidate']
        if model.binding != frozen:
            raise ValueError('candidate binding differs from verified checkpoint')
    out.mkdir(parents=True, exist_ok=False)
    canonical = out / 'canonical'
    shutil.copytree(src / 'canonical', canonical)
    image, manifest, schedule = ex.compile_candidate(
        canonical, ex.load_bundle(canonical / 'golden'), out, image_ids=ids)
    stream = out / 'stream'
    ex.export_schedule(schedule, stream)
    hardware = ex.CandidateSilenceEvaluator.__new__(ex.CandidateSilenceEvaluator)
    hardware._open_candidate(out, None, image_ids=ids)
    continuation, _ = ex.kws_stream_fixture.golden_features(canonical, 10)
    template = ex.write_template(
        stream / 'quiet_template', hardware, continuation,
        quiet_feature=np.asarray(model.template['fe_quiet_feature'], np.int8))
    for name in ('state32.mem', 'gap32.mem', 'next_base13.mem'):
        if template['files_sha256'][name] != model.template['files_sha256'][name]:
            raise ValueError('snapshot changed: ' + name)
    ex.write_json(out / 'candidate.json', dict(status='PASS', asset_scope='rtl-e24' if e24 else 'rtl-220',
                  binding=hardware.binding, template=template, source=model.binding))
    raw = ex.build_fixture(image, manifest, canonical / 'golden', 0)
    ex.publish_fixture(raw, out / 'finite_rtl_fixture')
    ex.kws_stream_assets.copy_model_banks(out / 'finite_rtl_fixture', stream / 'model', image, manifest)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--e24', action='store_true')
    parser.add_argument('--src', type=Path, default=None)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--dev', type=Path, default=ROOT / 'build/kws_quiet_finetune_data_rapid_20261122/dev.npz')
    args = parser.parse_args()
    torch.set_num_threads(1)
    source = args.src or ROOT / ('build/firstword_session25/full/e24/candidate' if args.e24 else 'build/vq01_expanded_r5/220/candidate')
    build(source, args.out / 'candidate', e24=args.e24)
    pcm_fixture(args.out / 'candidate', args.dev, args.out / 'fixture', case_index=37,
                on_sum=-2200, off_sum=-2240)
