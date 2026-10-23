"""Combine immutable CAF1 PCM and finite acceptance fixtures for NPU-side DV."""
import argparse
import hashlib
import json
import shutil
from pathlib import Path

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--pcm',type=Path,default=Path('build/kws_causal_fe_v1/stream_pcm_r2'))
    p.add_argument('--finite',type=Path,default=Path('build/kws_causal_fe_v1/model_fixture_r1'))
    p.add_argument('--output',type=Path,default=Path('build/kws_soc_v1/fixture'))
    a=p.parse_args()
    if a.output.exists():raise SystemExit('Output already exists; choose a fresh fixture directory.')
    for name in ['descriptors.mem','lut.mem',*[f'{t}_bank{b}.mem' for t in ['weight','param'] for b in range(4)]]:
        if (a.pcm/'model'/name).read_bytes()!=(a.finite/name).read_bytes():
            raise SystemExit(f'PCM/finite model mismatch: {name}')
    shutil.copytree(a.pcm,a.output)
    dst=a.output/'finite';dst.mkdir()
    for name in ['descriptors.mem','input_whc.mem','fixture_manifest.json']:
        shutil.copy2(a.finite/name,dst/name)
    index=json.loads((a.finite/'post_descriptor_index.json').read_text())
    logits=index['entries'][-1]
    assert logits['descriptor_index']==68 and logits['elements']==12
    golden=(a.finite/'golden_post_descriptor_whc.mem').read_text().splitlines()
    offset=logits['offset_elements']
    (dst/'logits.mem').write_text('\n'.join(golden[offset:offset+12])+'\n',newline='\n')
    manifest={str(f.relative_to(a.output)).replace('\\','/'):hashlib.sha256(f.read_bytes()).hexdigest()
              for f in a.output.rglob('*') if f.is_file()}
    (a.output/'soc_fixture_sha256.json').write_text(json.dumps(manifest,indent=2)+'\n',newline='\n')
    print(a.output)

if __name__=='__main__':main()
