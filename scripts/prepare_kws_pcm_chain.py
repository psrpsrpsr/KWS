"""Bind the selected fixed-FE checkpoint to a NEW ABI2 image and chain vectors.

The existing compiler's eight-sample golden API is preserved: derive a lossless
network-only view of source samples 0..7, with an explicit projection manifest.
No training, requantization, source overwrite or legacy image replacement.
"""
from datetime import datetime
import hashlib
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
TRAIN = Path('E:/24212020150/kws soc/qualcomm-kws/bcresnet-main')
SOURCE = TRAIN / 'artifacts/bcresnet_e2e_w8a8_v1'
CHECKPOINT_SHA = '815afd99d834c040abd3ab9bd28f92502f63da058a11bd01aa5f896927febca2'
sys.path[:0] = [str(ROOT), str(ROOT / 'tools'), str(TRAIN)]


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    import numpy as np
    import torch
    from hw_qat.export_hw import load_bundle, export_bundle
    from hw_qat.integer_frontend import FixedPointLogMelFrontend
    import w8a8_bundle_reader as reader
    import lower_kws_w8a8 as lower
    import compile_kws_w8a8 as compiler
    import verify_kws_w8a8_program as verify
    import export_kws_w8a8_rtl_fixture as exporter
    from tools.kws_fe_contract import canonical_program
    from tools.abi2_uvm_fixture import interleave_banks
    torch.set_num_threads(2)
    checkpoint = TRAIN / 'checkpoints/hw_qat_e2e_w8a8/deploy_best.pth'
    assert sha(checkpoint) == CHECKPOINT_SHA
    network = reader.load_bundle(SOURCE / 'network')
    assert network.manifest['metadata']['checkpoint']['sha256'] == CHECKPOINT_SHA
    src = load_bundle(SOURCE / 'golden', verify_hashes=True)
    summary = json.loads((SOURCE / 'summary.json').read_text(encoding='utf-8'))
    assert summary['checkpoint']['sha256'] == CHECKPOINT_SHA
    for name in ('network', 'golden', 'frontend'):
        assert sha(SOURCE / name / 'manifest.json') == summary['bundle_bindings'][name]['manifest_sha256']
    out = ROOT / 'build' / ('kws-pcm-chain-assets-' + datetime.now().strftime('%Y%m%d-%H%M%S'))
    out.mkdir(exist_ok=False)
    print('OUTPUT=' + str(out), flush=True)
    source_map, tensors, captures = [], {}, []
    pairs = [('input_int8', 'network.input_int8'), ('logits_int8', 'network.logits_int8')]
    for item in src.manifest['metadata']['network_node_captures']:
        new_name = item['tensor'].removeprefix('network.')
        value = src.tensors[item['tensor']][:8].clone().contiguous()
        captures.append({**item, 'tensor': new_name, 'shape': list(value.shape)})
        pairs.append((new_name, item['tensor']))
    for name, original in pairs:
        value = src.tensors[original][:8].clone().contiguous()
        assert value.dtype == torch.int8 and value.shape[0] == 8
        tensors[name] = value
        source_map.append(dict(tensor=name, source_tensor=original, source_indices=list(range(8)),
                               selected_bytes_sha256=hashlib.sha256(value.numpy().tobytes()).hexdigest()))
    projection = dict(source_manifest_sha256=sha(SOURCE / 'golden/manifest.json'),
                      checkpoint_sha256=CHECKPOINT_SHA, mode='lossless-prefix-8-network-only', tensors=source_map)
    export_bundle(out / 'golden8', tensors, metadata=dict(format='bcresnet_integer_golden_v1', num_samples=8,
        node_capture_count=81, node_captures=captures, input_tensor='input_int8', logits_tensor='logits_int8', projection=projection))
    golden = reader.load_bundle(out / 'golden8')
    program = compiler.compile_program(canonical_bundle=network, lowering_ir=lower.lower_bundle(network),
        baseline_spec=ROOT / 'model/v1/specs/kws_nfu69.json', golden_bundle=golden,
        model_id=0x4b574645, program_id=0x4b574669)
    image, manifest, program_report = compiler.write_outputs(program, out / 'program')
    print('COMPILE_PASS new selected-checkpoint image', flush=True)
    verified = verify.verify_program(image, manifest, out / 'golden8')
    verify.write_report_atomic(verified, out / 'packed_verify.json')
    assert verified['status'] == 'PASS' and verified['comparison_count'] == 648
    print('PACKED_PASS 8 samples x 81 checkpoints =648', flush=True)
    fixture = exporter.build_fixture(image, manifest, out / 'golden8', 0)
    exporter.publish_fixture(fixture, out / 'fixture0')
    assets = out / 'assets'
    assets.mkdir()
    raw_image = image.read_bytes()
    sections = {s['name']: raw_image[s['offset']:s['offset']+s['length']] for s in json.loads(manifest.read_text())['sections']}
    blobs = {
        'weights.mem': interleave_banks([sections[f'WEIGHT_BANK{b}'] for b in range(4)], 4),
        'parameters.mem': interleave_banks([sections[f'PARAMETER_BANK{b}'] for b in range(4)], 16),
        'npu_descriptors.mem': sections['DESCRIPTOR'], 'lut.mem': sections['LUT_BACKING'],
    }
    fe = FixedPointLogMelFrontend(network.manifest['metadata']['model']['input']['scale']).eval()
    samples = []
    for i in range(2):
        pcm = src.tensors['raw.pcm16'][i:i+1].contiguous()
        with torch.inference_mode(): actual = fe.forward_with_intermediates(pcm)['network_input_int8']
        assert torch.equal(actual, src.tensors['network.input_int8'][i:i+1])
        blobs[f'pcm_{i}.mem'] = pcm.numpy().astype('<i2').tobytes()
        blobs[f'features_{i}.mem'] = actual[0, 0].T.contiguous().numpy().tobytes()
        blobs[f'logits_{i}.mem'] = src.tensors['network.logits_int8'][i].numpy().tobytes() + bytes(4)
        samples.append(dict(index=i, pcm_sha256=hashlib.sha256(blobs[f'pcm_{i}.mem']).hexdigest(),
                            feature_sha256=hashlib.sha256(blobs[f'features_{i}.mem']).hexdigest(),
                            logits_hex=blobs[f'logits_{i}.mem'].hex()))
    for name, blob in blobs.items():
        (assets / name).write_text(''.join(f'{b:02x}\n' for b in blob), encoding='ascii')
    (assets / 'fe_program.mem').write_text(''.join(f'{int.from_bytes(d.encode(),"little"):032x}\n' for d in canonical_program()), encoding='ascii')
    (assets / 'metadata.mem').write_text(''.join(f'{x:08x}\n' for x in (0x4b574645, 0x4b574669, 2, 69, 1700, 3072)), encoding='ascii')
    sources = [Path(__file__), checkpoint, SOURCE / 'summary.json', ROOT / 'model/v1/specs/kws_nfu69.json']
    sources += [p for name in ('network', 'golden', 'frontend') for p in (SOURCE / name).glob('*') if p.is_file()]
    sources += [Path(m.__file__) for m in list(sys.modules.values()) if getattr(m, '__file__', None)
                and Path(m.__file__).suffix == '.py' and (Path(m.__file__).is_relative_to(ROOT) or Path(m.__file__).is_relative_to(TRAIN))]
    report = dict(passed=True, scope='new image and source oracle binding, not RTL or accuracy evaluation',
        checkpoint_sha256=CHECKPOINT_SHA, model_id=0x4b574645, program_id=0x4b574669, projection=projection, samples=samples,
        packed_checks=648, image_sha256=sha(image), sources={str(p.resolve()): sha(p) for p in sources},
        assets={p.name: sha(p) for p in assets.glob('*.mem')},
        generated={str(p.relative_to(out)): sha(p) for folder in ('program', 'golden8', 'fixture0') for p in (out / folder).glob('*') if p.is_file()},
        packed_report_sha256=sha(out / 'packed_verify.json'))
    (out / 'report.json').write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
    print('PASS ' + str(out / 'report.json'), flush=True)


if __name__ == '__main__':
    main()
