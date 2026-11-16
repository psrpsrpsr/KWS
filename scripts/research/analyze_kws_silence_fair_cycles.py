"""Separate a completed A-to-B quiet cycle from finite-track endpoint effects."""
from pathlib import Path
import argparse,json,sys,hashlib
import numpy as np
ROOT=Path(__file__).resolve().parents[2];sys.path.insert(0,str(ROOT))
from tools.kws_silence_cost import ledger,annotate_policy_counts


def main(exact,output):
    base=ROOT/'build/silence_gate_fair_r2_20261116'
    output.mkdir(parents=True,exist_ok=False)
    mainpath=base/'results/test/cases.jsonl'
    originals={r['id']:r for r in map(json.loads,mainpath.read_text().splitlines())}
    extra=list(map(json.loads,(exact/'cases.jsonl').read_text().splitlines()))
    static=ledger();frame=static['steady_frame'];snap=static['snapshot'];groups={};quality={}
    for row in extra:
        original=originals[row['id']]
        if original['source_feature_sha256']!=row['source_feature_sha256']:raise ValueError('feature identity differs')
        key=next(k for k in row['metrics'] if 'hold51' in k and k.endswith('_template'))
        t=row['metrics'][key];f=original['metrics']['oracle_clip_hold100_freeze']
        counts=t['counts'];times=(np.arange(counts['total_frames'])*160+224)/16000
        quiet=(times>=row['condition']['a_end_seconds'])&(times<row['condition']['b_start_seconds'])
        def active(c):
            m=np.zeros(c['total_frames'],bool)
            for a,b in zip(c['active_run_starts'],c['active_run_ends']):m[a:b]=True
            return m
        nf=int(np.count_nonzero(active(f['counts'])&quiet));nt=int(np.count_nonzero(active(counts)&quiet))
        if (nf,nt)!=(99,50):raise ValueError(('unexpected oracle cycle',row['id'],nf,nt))
        if counts['template_restores']!=1:raise ValueError('expected one complete A-to-B restore')
        for group in ('all',row['condition']['name']):
            v=groups.setdefault(group,dict(cases=0,baseline_gap_frames=0,freeze_gap_frames=0,template_gap_frames=0,
                snapshot_restores=0,copy_source_bytes=0,copy_target_bytes=0))
            v['cases']+=1;v['baseline_gap_frames']+=int(quiet.sum());v['freeze_gap_frames']+=nf;v['template_gap_frames']+=nt
            v['snapshot_restores']+=1;v['copy_source_bytes']+=snap['full_payload_copy_source_read_bytes'];v['copy_target_bytes']+=snap['full_payload_copy_target_write_bytes']
        # Keep exact-duration quality separate from the registered H50 grid.
        for name,m in row['metrics'].items():
            q=quality.setdefault(name,dict(A_detected=0,B_detected=0,extra_A_misses=0,extra_B_misses=0,A_wrong=0,B_wrong=0,
                frames=0,processed=0,restores=0,read=0,write=0,copy_source=0,copy_target=0))
            state='baseline' if name=='baseline' else name.rsplit('_',1)[1]
            a=annotate_policy_counts(m['counts'],state,static)
            for w in ('a','b'):
                q[w.upper()+'_detected']+=int(m[w]['detected'])
                q['extra_'+w.upper()+'_misses']+=int(original['metrics']['baseline'][w]['detected'] and not m[w]['detected'])
                q[w.upper()+'_wrong']+=m[w]['wrong_keyword_events']
            q['frames']+=m['counts']['total_frames'];q['processed']+=m['counts']['processed_frames'];q['restores']+=m['counts']['template_restores']
            q['read']+=a['startup_aware_logical']['policy']['activation_column_demand_read_bytes']
            q['write']+=a['startup_aware_logical']['policy']['activation_tensor_write_bytes']
            q['copy_source']+=a['template_copy_payload']['source_read_bytes'];q['copy_target']+=a['template_copy_payload']['target_write_bytes']
    for v in groups.values():
        delta=v['freeze_gap_frames']-v['template_gap_frames']
        v['real_gap_updates_saved_by_template']=delta
        v['activation_read_demand_avoided']=delta*frame['a8_column_demand_read_bytes']
        v['activation_write_demand_avoided']=delta*frame['a8_tensor_write_bytes']
        v['extra_frames_saved_per_complete_restore']=delta/v['snapshot_restores']
        v['equal_byte_cost_load_in_activation_frame_equivalents']=(v['copy_source_bytes']+v['copy_target_bytes'])/(v['snapshot_restores']*(frame['a8_column_demand_read_bytes']+frame['a8_tensor_write_bytes']))
    baseline=quality['baseline']['read']+quality['baseline']['write']
    for q in quality.values():
        q['nn_update_reduction_percent']=100*(1-q['processed']/q['frames'])
        q['logical_byte_proxy_reduction_percent']=100*(1-(q['read']+q['write']+q['copy_source']+q['copy_target'])/baseline)
    result=dict(scope='Completed labelled A-to-B gap only for cycle cost; full-track exact H51 quality separately. Post-hoc timing-convention check, not new blind test.',
        source_sha256=hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),cases=len(extra),groups=groups,exact_tail_quality=quality,
        warning='Equal logical-byte cost is a surrogate, not SRAM energy. Final B-to-end sleep is excluded from cycle cost because it has no observed next wake. Control, retention and physical load interface remain unmeasured.')
    (output/'report.json').write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps(result,indent=2))


if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('--exact',type=Path,required=True);p.add_argument('--output',type=Path,required=True)
    a=p.parse_args();main(a.exact,a.output)
