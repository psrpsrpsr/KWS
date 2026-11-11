"""Supplement event results with old-word frame persistence and paired CIs."""
from pathlib import Path
import json
import numpy as np
from tools.kws_clean_dataset import LABELS

BASE=Path('build/silence_gate_r1_20261111')


def intervals(rows):
    rows=[r for r in rows if r['condition']['name'] in ('zero_gap1','noise32_gap1','weak_noise8')]
    sources=sorted({r['b_source'] for r in rows})
    rng=np.random.default_rng(20261111)
    draws=rng.integers(0,len(sources),(4000,len(sources)))
    result={}
    for name in rows[0]['metrics']:
        values=[]
        for source in sources:
            group=[r for r in rows if r['b_source']==source]
            values.append(100*np.mean([int(r['metrics'][name]['detected'])-int(r['metrics']['baseline']['detected']) for r in group]))
        a=np.asarray(values)
        result[name]=dict(change_percentage_points=float(a.mean()),
            utterance_cluster_bootstrap95=np.quantile(a[draws].mean(1),[.025,.975]).tolist(),
            unique_b_sources=len(sources),related_core_cases=len(rows))
    return result


def main():
    out=BASE/'error_analysis_r1';out.mkdir(exist_ok=False)
    rows=[json.loads(s) for s in (BASE/'streams_test_r1/cases.jsonl').read_text().splitlines()]
    totals={}
    for row in rows:
        if row['condition']['name']!='zero_gap1':continue
        old_label=LABELS[row['a_source'].split('/')[0]]
        tr=np.load(BASE/'streams_test_r1/traces'/f'{row["id"]}.npz')
        window=(tr['times']>=row['condition']['start_b'])&(tr['times']<=row['condition']['start_b']+1.5)
        for name in ('baseline','fe_freeze','fe_reset','fe_template'):
            valid=tr[name+'_valid']&window
            old=(tr[name+'_logits'].argmax(0)==old_label)&valid
            v=totals.setdefault(name,dict(valid_frames=0,old_word_top1_frames=0,all_window_frames=0))
            v['valid_frames']+=int(valid.sum());v['old_word_top1_frames']+=int(old.sum());v['all_window_frames']+=int(window.sum())
    for v in totals.values():
        v['old_word_top1_fraction_of_valid']=v['old_word_top1_frames']/v['valid_frames']
        v['valid_fraction_of_window']=v['valid_frames']/v['all_window_frames']
    adaptive=[json.loads(s) for s in (BASE/'adaptive_stream_r2/test/cases.jsonl').read_text().splitlines()]
    report=dict(zero_gap_old_word_persistence=totals,static_core_paired=intervals(rows),
                adaptive_core_paired=intervals(adaptive),
                warning='related variants clustered by B source; historical model training overlap unresolved; CIs are descriptive')
    (out/'report.json').write_text(json.dumps(report,indent=2)+'\n')
    print(json.dumps(report,indent=2))


if __name__=='__main__':main()
