"""Software-only quality and symbolic-cost comparison of every fair R2 cell."""
from __future__ import annotations
import argparse
import hashlib
import json
from pathlib import Path
import sys

ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT))
from tools.kws_silence_cost import ledger,annotate_policy_counts

BASE=ROOT/'build/silence_gate_fair_r2_20261116'


def sha(p):return hashlib.sha256(Path(p).read_bytes()).hexdigest()


def quality_flags(metrics):
    lost=metrics['a']['baseline_detected_lost']+metrics['b']['baseline_detected_lost']
    aggregate=(not lost and all(metrics[w]['wrong_keyword_events']<=metrics['baseline_'+w+'_wrong'] for w in ('a','b')))
    strict=aggregate and metrics['positive_extra_a_wrong_events']==0 and metrics['positive_extra_b_wrong_events']==0
    return dict(aggregate_observed_pass=bool(aggregate),strict_casewise_observed_pass=bool(strict),
                extra_baseline_success_failures=lost,
                warning='Observed paired filters; no statistical noninferiority or product FAR assertion')


def parse_policy(name):
    if name=='baseline':return 'baseline',None,'baseline'
    branch,tail=name.split('_hold');hold,state=tail.split('_')
    return branch,int(hold),state


def analyze(source,output):
    output.mkdir(parents=True,exist_ok=False)
    report=json.loads((source/'report.json').read_text(encoding='utf-8'))
    rows=[json.loads(s) for s in (source/'cases.jsonl').read_text(encoding='utf-8').splitlines()]
    static=ledger();acc={}
    for row in rows:
        for group in ('all',row['condition']['name']):
            for name,m in row['metrics'].items():
                branch,hold,state=parse_policy(name)
                annotation=annotate_policy_counts(m['counts'],state,static)
                exact=annotation['startup_aware_logical']
                entry=acc.setdefault(group,{}).setdefault(name,dict(policy={},baseline={},
                    copy_source_read_bytes=0,copy_target_write_bytes=0,
                    positive_extra_a_wrong_events=0,positive_extra_b_wrong_events=0))
                for side in ('policy','baseline'):
                    for key,val in exact[side].items():entry[side][key]=entry[side].get(key,0)+int(val)
                entry['copy_source_read_bytes']+=annotation['template_copy_payload']['source_read_bytes']
                entry['copy_target_write_bytes']+=annotation['template_copy_payload']['target_write_bytes']
                for word in ('a','b'):
                    entry[f'positive_extra_{word}_wrong_events']+=max(0,m[word]['wrong_keyword_events']-row['metrics']['baseline'][word]['wrong_keyword_events'])
    combined={}
    for group,policies in report['summary'].items():
        combined[group]={}
        for name,metrics in policies.items():
            m=dict(metrics);c=acc[group][name]
            for w in ('a','b'):m['baseline_'+w+'_wrong']=policies['baseline'][w]['wrong_keyword_events']
            m.update({k:c[k] for k in ('positive_extra_a_wrong_events','positive_extra_b_wrong_events')})
            m['quality']=quality_flags(m)
            r='activation_column_demand_read_bytes';w='activation_tensor_write_bytes'
            baseline_bytes=c['baseline'][r]+c['baseline'][w]
            c['state_copy_inclusive_logical_bytes']=c['policy'][r]+c['policy'][w]+c['copy_source_read_bytes']+c['copy_target_write_bytes']
            c['baseline_logical_bytes']=baseline_bytes
            c['state_copy_inclusive_logical_byte_reduction_percent']=100*(1-c['state_copy_inclusive_logical_bytes']/baseline_bytes)
            c['scope']='Startup-aware semantic column demand plus full 9804B source read and target write per restore. Not physical SRAM traffic or energy. Metadata/wake/retention unknown.'
            m['logical_cost']=c
            combined[group][name]=m
    pairs=[]
    for group,policies in combined.items():
        for branch in ('fe_relative','oracle_clip'):
            for hf in (0,20,50,100):
                f=policies[f'{branch}_hold{hf}_freeze']
                for ht in (0,20,50,100):
                    t=policies[f'{branch}_hold{ht}_template'];copies=t['template_restores']
                    cf,ct=f['logical_cost'],t['logical_cost']
                    r='activation_column_demand_read_bytes';w='activation_tensor_write_bytes'
                    dr=cf['policy'][r]-ct['policy'][r];dw=cf['policy'][w]-ct['policy'][w]
                    pairs.append(dict(group=group,branch=branch,freeze_hold_frames=hf,template_hold_frames=ht,
                        freeze_aggregate_quality_pass=f['quality']['aggregate_observed_pass'],
                        template_aggregate_quality_pass=t['quality']['aggregate_observed_pass'],
                        template_restores=copies,additional_real_frames_saved_by_template=f['processed_frames']-t['processed_frames'],
                        allowable_mean_copy_cost_in_NN_frames_ignoring_other_costs=(f['processed_frames']-t['processed_frames'])/copies if copies else None,
                        logical_read_delta_before_copy=dr,logical_write_delta_before_copy=dw,
                        template_source_read_bytes=ct['copy_source_read_bytes'],template_target_write_bytes=ct['copy_target_write_bytes'],
                        macro_program_delta_before_copy=cf['policy']['macro_program_count']-ct['policy']['macro_program_count'],
                        macro_compute_delta_before_copy=cf['policy']['macro_compute_count']-ct['policy']['macro_compute_count'],
                        gap_register_read_delta=cf['policy']['gap_acc32_register_read_bytes']-ct['policy']['gap_acc32_register_read_bytes'],
                        gap_register_write_delta=cf['policy']['gap_acc32_register_write_bytes']-ct['policy']['gap_acc32_register_write_bytes'],
                        activation_copy_equal_byte_cost_surrogate_source_ratio=(dr+dw-ct['copy_target_write_bytes'])/ct['copy_source_read_bytes'] if ct['copy_source_read_bytes'] else None,
                        scope='Source-ratio threshold uses ONLY an equal-cost-per-logical-byte activation/copy surrogate, including GAP payload as bytes. Not physical measured energy. Macro/GAP/control/cache/wake/retention need independent terms or calibrated effective coefficients.'))
    protocol=json.loads((BASE/'analysis_protocol.json').read_text())
    sensitivity=[]
    for group,policies in combined.items():
        for branch in ('fe_relative','oracle_clip'):
            for budget in protocol['latency_sensitivity_ms']:
                for kw in protocol['sensitivity']['common_wake_frame_equivalents']:
                    for kt in protocol['sensitivity']['snapshot_restore_frame_equivalents']:
                        for kr in protocol['sensitivity']['reset_metadata_frame_equivalents']:
                            candidates=[];strict_candidates=[]
                            for name,m in policies.items():
                                if name!='baseline' and not name.startswith(branch+'_'):continue
                                if not m['quality']['aggregate_observed_pass']:continue
                                if name!='baseline' and any(m[w]['added_latency_p95_ms'] is None or m[w]['added_latency_p95_ms']>budget+1e-7 for w in ('a','b')):continue
                                value=m['processed_frames']+kw*m['wake_count']+kt*m['template_restores']+kr*m['reset_count']
                                candidates.append((value,name))
                                if m['quality']['strict_casewise_observed_pass']:strict_candidates.append((value,name))
                            value,name=min(candidates)
                            strict_value,strict_name=min(strict_candidates)
                            sensitivity.append(dict(group=group,branch=branch,latency_p95_budget_ms=budget,
                                common_wake_cost_frames=kw,template_copy_cost_frames=kt,reset_metadata_cost_frames=kr,
                                minimum_modeled_work_policy=name,work_frame_equivalents=value,
                                reduction_percent=100*(1-value/policies['baseline']['processed_frames']),
                                strict_casewise_minimum_policy=strict_name,strict_casewise_work_frame_equivalents=strict_value,
                                strict_casewise_reduction_percent=100*(1-strict_value/policies['baseline']['processed_frames']),
                                scope='Uniform frame-equivalent hypothetical sensitivity; aggregate and strict filters shown separately. Startup-aware logical costs are separately reported, not folded into this uniform score. No physical energy ranking.'))
    freeze=dict(source_report_sha256=sha(source/'report.json'),source_cases_sha256=sha(source/'cases.jsonl'),
        analysis_protocol_sha256=sha(BASE/'analysis_protocol.json'),analysis_source_sha256=sha(Path(__file__)),
        cost_source_sha256=sha(ROOT/'tools/kws_silence_cost.py'),
        scope='Descriptive software follow-up, repeated source utterances; no training, hardware or measured power.')
    result=dict(freeze=freeze,binding=report['binding'],cases=len(rows),summary=combined,
        pairwise_break_even=pairs,frame_equivalent_sensitivity=sensitivity,
        symbolic_activity_cost_formula='R*c_effective_logical_read + W*c_effective_logical_write + copy_source*c_copy_read + copy_target*c_copy_write + Macro_program*c_program + Macro_compute*c_compute + GAP/control/cache/wake/retention. Logical counts require calibrated effective coefficients or replacement by physical transactions; copy includes128B GAP register payload and is not purely SRAM.',
        limitations=static['excluded'])
    (output/'report.json').write_text(json.dumps(result,indent=2)+'\n')
    # A compact full matrix is retained separately for review.
    lines=['branch,hold_ms,state,A_detected,B_detected,extra_A_misses,extra_B_misses,A_wrong,B_wrong,NN_updates_avoided_pct,modeled_data_bytes_avoided_pct,A_added_p95_ms,B_added_p95_ms,aggregate_observed_pass']
    for name,m in combined['all'].items():
        branch,hold,state=parse_policy(name)
        lines.append(','.join(map(str,[branch,'' if hold is None else hold*10,state,m['a']['detected'],m['b']['detected'],
            m['a']['baseline_detected_lost'],m['b']['baseline_detected_lost'],m['a']['wrong_keyword_events'],m['b']['wrong_keyword_events'],
            m['real_nn_update_reduction_percent'],m['logical_cost']['state_copy_inclusive_logical_byte_reduction_percent'],
            m['a']['added_latency_p95_ms'],m['b']['added_latency_p95_ms'],m['quality']['aggregate_observed_pass']])))
    (output/'matrix.csv').write_text('\n'.join(lines)+'\n')
    print('\n'.join(lines))
    return result


if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('--source',type=Path,required=True);p.add_argument('--output',type=Path,required=True)
    a=p.parse_args();analyze(a.source,a.output)
