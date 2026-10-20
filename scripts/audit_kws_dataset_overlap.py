"""Audit split overlap without changing source datasets or checkpoints."""
import hashlib
import json
from pathlib import Path
import sys
from datetime import datetime
TRAIN=Path(r"E:\24212020150\kws soc\qualcomm-kws\bcresnet-main")
ROOT=Path(__file__).resolve().parents[1]
OUT=ROOT/'build'/('frontend-data-split-audit-'+datetime.now().strftime('%Y%m%d-%H%M%S'))
OUT.mkdir()
sys.path.insert(0,str(TRAIN))
from hw_qat.data import DeterministicSpeechCommands
from hw_qat.evaluate import default_split_root
from hw_qat.data import LABELS
ds={s:DeterministicSpeechCommands(default_split_root(1,s),seed=0,version=1) for s in ('train','valid','test')}
items={s:{(label,p.name):p for p,label in zip(d.paths,d.labels)} for s,d in ds.items()}
report={'script_sha256':hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),'sample_counts':{s:len(d) for s,d in ds.items()},'pairs':{}}
for a,b in (('train','valid'),('train','test'),('valid','test')):
    matches=[]; different=[]
    for key in sorted(items[a].keys()&items[b].keys()):
        pa,pb=items[a][key],items[b][key]
        ha=hashlib.sha256(pa.read_bytes()).hexdigest();hb=hashlib.sha256(pb.read_bytes()).hexdigest()
        rec={'label':key[0],'filename':key[1],'a':str(pa),'b':str(pb),'sha_a':ha,'sha_b':hb}
        (matches if ha==hb else different).append(rec)
    report['pairs'][a+'_'+b]={'same_label_filename_and_bytes':len(matches),'same_label_filename_different_bytes':len(different),
        'exact_keyword_duplicates':sum(x['label']>=2 for x in matches),
        'keyword_total_in_second_split':sum(label>=2 for label in ds[b].labels),
        'exact_by_class':{name:sum(x['label']==label for x in matches) for name,label in LABELS.items()},
        'matches':matches,'different':different}
report['independent_split_gate_passed']=not any(report['pairs'][k]['exact_keyword_duplicates'] for k in ('train_valid','train_test','valid_test'))
(OUT/'report.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8')
print(OUT/'report.json')
print(json.dumps({'sample_counts':report['sample_counts'],'pairs':{k:{x:y for x,y in v.items() if x not in ('matches','different')} for k,v in report['pairs'].items()},'independent_split_gate_passed':report['independent_split_gate_passed']},indent=2))
