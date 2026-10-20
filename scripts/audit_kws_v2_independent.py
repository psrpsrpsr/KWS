"""Freeze novel official-v2 test speech without inspecting any model prediction."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import io
from collections import Counter
from datetime import datetime
import json
from pathlib import Path
import sys
import numpy as np
import soundfile as sf
from scipy.spatial import cKDTree
ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'tools'))
from kws_independent_audit import *

def dump(path,obj): path.write_text(json.dumps(obj,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')

def read_file(p):
    data=p.read_bytes()
    return p,data,hashlib.sha256(data).hexdigest()

def read_records(paths):
    with ThreadPoolExecutor(max_workers=8) as pool:
        for start in range(0,len(paths),256):
            yield from pool.map(read_file,paths[start:start+256])

def decode(data):
    return reference_decode(data)

def main():
    ap=argparse.ArgumentParser(); ap.add_argument('--run',type=Path,required=True)
    ap.add_argument('--reference',type=Path,default=Path('E:/24212020150/kws soc/qualcomm-kws/bcresnet-main/data'))
    args=ap.parse_args(); run=args.run.resolve(); out=run/'audit_complete_v2'; out.mkdir(exist_ok=False)
    protocol={'created':datetime.now().isoformat(),'candidate_split':'official v2 testing_list.txt only',
      'reference_root':str(args.reference),'reference_scope':'all recursive WAV files, all historical splits',
      'checks':['raw SHA256','decoded PCM SHA256','one-second effective PCM SHA256','all-known speaker ID',
                '64-band spectral nearest-8 shortlist then |waveform correlation| >=0.995 within +/-1600 samples'],
      'near_duplicate_limits':'Heuristic shortlist, not exhaustive arbitrary-transform or speaker re-identification proof.',
      'reference_float_WAV':'16k mono FLOAT converted with round-to-even *32768, clipped to PCM16, for exclusion only; candidates remain strictly PCM16',
      'selection':'all eligible target keywords; unknown SHA256-ranked first ceil(keyword_count/10)',
      'silence':'exclude all silence: independent source provenance not established',
      'minimum_gate':'all ten keywords and unknown present; >=30 speakers',
      'no_predictions_used':True,'labels':LABELS,
      'code_hashes':{str(p):sha(p) for p in (Path(__file__),ROOT/'tools/kws_independent_audit.py')}}
    dump(out/'protocol.json',protocol)
    paths=sorted(args.reference.rglob('*.wav'))
    if not paths: raise RuntimeError('empty reference corpus')
    raw=set(); decoded=set(); effective=set(); speakers=set(); refs=[]; cache={}; unique={}; features=[]
    for i,(p,data,h) in enumerate(read_records(paths)):
        sp=speaker(p)
        if h not in cache:
            try: x,subtype=decode(data)
            except Exception as exc: raise ValueError('reference decode failed: '+str(p)) from exc
            y=canonical(x); cache[h]=(digest(x),digest(y),len(x),subtype)
            if len(x)<=16000 and digest(y) not in unique:
                unique[digest(y)]=str(p); features.append(fingerprint(y))
        dh,eh,n,subtype=cache[h]; raw.add(h); decoded.add(dh); effective.add(eh)
        if sp: speakers.add(sp)
        refs.append({'path':str(p),'source_sha256':h,'decoded_sha256':dh,'pcm_sha256':eh,'speaker':sp,'samples':n,'subtype':subtype})
        if i%10000==0: print('REFERENCE',i,'/',len(paths),flush=True)
    dump(out/'reference_inventory.json',refs)
    tree=cKDTree(np.asarray(features)); near_paths=list(unique.values())
    v2=run/'speech_commands_v0.02'; official=(v2/'testing_list.txt').read_text().splitlines()
    if len(official)!=len(set(official)): raise ValueError('duplicate official list')
    rows=[]; counts=Counter(); seen=set(); eligible=[]; near_cache={}
    for i,rel in enumerate(sorted(official)):
        p=(v2/rel).resolve(); p.relative_to(v2.resolve())
        if len(Path(rel).parts)!=2: raise ValueError('bad official entry')
        x=pcm(p); y=canonical(x); word=Path(rel).parts[0]
        r={'path':str(p),'relative_path':rel,'word':word,'label':LABELS.get(word,1),'speaker':speaker(p),
           'source_sha256':sha(p),'decoded_sha256':digest(x),'pcm_sha256':digest(y),'samples':len(x)}
        reasons=exact_reasons(r,raw,decoded,effective,speakers)
        if len(x)>16000: reasons.append('long_speech')
        if not np.any(y): reasons.append('zero_signal')
        if not reasons:
            _,indices=tree.query(fingerprint(y),k=min(8,len(near_paths)))
            for index in np.atleast_1d(indices):
                q=near_paths[int(index)]
                if q not in near_cache: near_cache[q]=canonical(reference_decode(Path(q).read_bytes())[0])
                corr,lag=shifted_correlation(y,near_cache[q])
                if corr>=0.995:
                    reasons.append('near_duplicate'); r['near_match']={'path':q,'correlation':corr,'lag':lag}; break
        if r['pcm_sha256'] in seen: reasons.append('duplicate_candidate_pcm')
        seen.add(r['pcm_sha256']); r['reasons']=reasons; rows.append(r)
        counts.update(reasons)
        if not reasons: eligible.append(r)
        if i%1000==0: print('CANDIDATE',i,'/',len(official),'eligible',len(eligible),flush=True)
    keywords=[r for r in eligible if r['label']>=2]
    unknown=sorted([r for r in eligible if r['label']==1],key=lambda r:(r['source_sha256'],r['relative_path']))
    selected=sorted(keywords+unknown[:(len(keywords)+9)//10],key=lambda r:r['relative_path'])
    class_counts=Counter(r['label'] for r in selected); novel_speakers=len({r['speaker'] for r in selected})
    passed=set(class_counts)==set(range(1,12)) and novel_speakers>=30
    dump(out/'candidate_audit.json',rows)
    manifest={'format':'kws_independent_v2_speech_v1','passed':passed,'labels':LABELS,'rows':selected,
      'protocol_sha256':sha(out/'protocol.json'),'reference_inventory_sha256':sha(out/'reference_inventory.json'),
      'official_testing_list_sha256':sha(v2/'testing_list.txt')}
    dump(out/'manifest.json',manifest)
    # Background identity is reported but never admitted to independent speech evaluation.
    noise=[]
    for p in sorted((v2/'_background_noise_').glob('*.wav')):
        noise.append({'path':str(p),'source_sha256':sha(p),'raw_overlap':sha(p) in raw,'decoded_overlap':digest(pcm(p)) in decoded})
    report={'passed':passed,'reference_files':len(refs),'reference_unique_raw':len(raw),'reference_speakers':len(speakers),
      'reference_subtype_counts':dict(Counter(r['subtype'] for r in refs)),
      'official_test_speech':len(rows),'rejection_reason_counts_nonexclusive':dict(counts),'eligible':len(eligible),
      'selected':len(selected),'selected_speakers':novel_speakers,'class_counts':dict(class_counts),'background_noise':noise,
      'manifest_sha256':sha(out/'manifest.json'),'scope':'known local data isolation; no immutable historical training manifest exists',
      'near_duplicate_limits':protocol['near_duplicate_limits']}
    dump(out/'audit_report.json',report); print(json.dumps(report,ensure_ascii=False),flush=True)
    if not passed: raise RuntimeError('isolation/minimum sample gate did not pass')

if __name__=='__main__': main()
