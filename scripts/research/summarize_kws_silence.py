"""Derive paired, utterance-clustered software-study summaries and figures."""
from pathlib import Path
import argparse
import json
import numpy as np
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt


def main(root):
    out=root/'analysis_r1';out.mkdir(exist_ok=False)
    report=json.loads((root/'streams_test_r1/report.json').read_text())
    rows=[json.loads(s) for s in (root/'streams_test_r1/cases.jsonl').read_text().splitlines()]
    core=[r for r in rows if r['condition']['name'] in ['zero_gap1','noise32_gap1','weak_noise8']]
    sources=sorted({r['b_source'] for r in core})
    strategies=list(core[0]['metrics'])
    rng=np.random.default_rng(20261111)
    draws=rng.integers(0,len(sources),(4000,len(sources)))
    ci={}
    for name in strategies:
        groups={source:[] for source in sources}
        for row in core:
            groups[row['b_source']].append(int(row['metrics'][name]['detected'])-int(row['metrics']['baseline']['detected']))
        differences=np.array([np.mean(groups[source])*100 for source in sources])
        bootstrap=differences[draws].mean(axis=1)
        ci[name]=dict(paired_recall_change_percentage_points=float(differences.mean()),
                      utterance_cluster_bootstrap95=np.quantile(bootstrap,[.025,.975]).tolist(),
                      unique_b_sources=len(sources),derived_cases=len(core))
    (out/'paired_cluster_intervals.json').write_text(json.dumps(ci,indent=2)+'\n')
    # Core condition summaries, excluding repeated-word/no-previous stress rows.
    fig,axes=plt.subplots(1,2,figsize=(12,4.4),layout='constrained')
    labels=['Baseline','Freeze','Reset','Quiet template']
    keys=['baseline','fe_freeze','fe_reset','fe_template']
    colors=['#555555','#cc5533','#4477aa','#228866']
    conds=['zero_gap1','noise32_gap1','weak_noise8']
    x=np.arange(3)
    for j,(label,key,color) in enumerate(zip(labels,keys,colors)):
        y=[report['summary'][c][key]['recall_percent'] for c in conds]
        axes[0].bar(x+(j-1.5)*.19,y,width=.18,label=label,color=color)
    axes[0].set(xticks=x,xticklabels=['Zero gap','Noise RMS32','Weak + noise RMS8'],ylabel='B event detection (%)',ylim=(0,105))
    axes[0].legend(fontsize=8,loc='lower left');axes[0].grid(axis='y',alpha=.2)
    work=[report['summary'][c]['fe_freeze']['real_nn_update_reduction_percent'] for c in conds]
    axes[1].bar(x,work,color=['#cc5533','#999999','#999999'])
    axes[1].set(xticks=x,xticklabels=['Zero gap','Noise RMS32','Weak + noise RMS8'],ylabel='Real NN updates avoided (%)',ylim=(0,100))
    axes[1].grid(axis='y',alpha=.2)
    fig.suptitle('Frozen VB31 model: constructed streams, 200 B utterances per condition\nFixed validation FE gate; event rule is research-only')
    fig.savefig(out/'stream_results.png',dpi=180);plt.close(fig)
    forgetting=json.loads((root/'executor_forgetting_r1/report.json').read_text())
    fig,ax=plt.subplots(figsize=(8,3.8),layout='constrained')
    for case in forgetting['cases']:
        y=case['maximum_absolute_logit_delta_by_new_frame']
        ax.plot(np.arange(len(y))*.01,y,label=case['case'])
    ax.axvline(2.16,color='black',ls='--',label='216 new-frame steps')
    ax.set(xlabel='New processed-frame span (s at 10 ms hop)',ylabel='Maximum absolute A8 logit difference',
           title='Old history eventually disappears; this does not prove short-word recall')
    ax.legend(fontsize=8);ax.grid(alpha=.2);fig.savefig(out/'history_replacement.png',dpi=180);plt.close(fig)
    # Select a deterministic failure (not claimed representative of population).
    failure=next((r for r in rows if r['condition']['name']=='zero_gap1' and r['metrics']['baseline']['detected'] and
                  not r['metrics']['fe_freeze']['detected']),None)
    if failure is None:
        failure=next(r for r in rows if r['condition']['name']=='zero_gap1')
    trace=np.load(root/'streams_test_r1/traces'/f'{failure["id"]}.npz')
    t=trace['times'];fig,axes=plt.subplots(3,1,figsize=(10,7),sharex=True,layout='constrained')
    axes[0].plot(t,trace['features'].mean(0));axes[0].set(ylabel='Mean FE A8')
    axes[1].step(t,trace['fe_active'].astype(int),where='post');axes[1].set(ylabel='NN active',ylim=(-.1,1.2))
    target=failure['b_label']
    for name,color in [('baseline','#555555'),('fe_freeze','#cc5533'),('fe_reset','#4477aa'),('fe_template','#228866')]:
        logits=trace[name+'_logits'].astype(np.int16);valid=trace[name+'_valid']
        competitors=logits.copy();competitors[target]=-1000
        delta=logits[target]-competitors.max(0)
        axes[2].plot(t,np.where(valid,delta,np.nan),label=name,color=color)
    axes[2].axhline(4,color='grey',ls='--');axes[2].set(ylabel='B logit minus best other',xlabel='Frame availability time (s)')
    for ax in axes:
        ax.axvspan(failure['condition']['start_b'],failure['condition']['start_b']+1,color='gold',alpha=.15)
        ax.grid(alpha=.2)
    axes[2].legend(fontsize=8)
    fig.suptitle(f'Diagnostic selected trace: {failure["id"]}, B={failure["b_word"]}\nGolden region = B clip; missing lines = no new NN result')
    fig.savefig(out/'diagnostic_trace.png',dpi=180);plt.close(fig)
    (out/'selected_trace.json').write_text(json.dumps(failure,indent=2)+'\n')
    print(json.dumps(ci,indent=2))


if __name__=='__main__':
    ap=argparse.ArgumentParser();ap.add_argument('--root',type=Path,default=Path('build/silence_gate_r1_20261111'))
    main(ap.parse_args().root)
