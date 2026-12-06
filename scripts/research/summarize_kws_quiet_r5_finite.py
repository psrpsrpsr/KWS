"""Compare the four locked R5 models on identical official finite utterances."""
import argparse
import hashlib
import json
from pathlib import Path

import numpy as np


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def compare(root, decision, models):
    scores = {}
    bindings = {}
    reports = {}
    labels = None
    feature_identity = None
    lock = json.loads(decision.read_text(encoding='utf-8'))['models']
    for name in models:
        path = root/name
        report = json.loads((path/'report.json').read_text(encoding='utf-8'))
        archive = path/'logits.npz'
        if (report['status']!='PASS' or report['split']!='official_test'
                or digest(archive)!=report['logits_sha256']):
            raise ValueError(f'Invalid official test archive for {name}')
        feature_id = report['cache_sha256'], report['index_sha256']
        if feature_identity is not None and feature_identity!=feature_id:
            raise ValueError('Folds differ between candidates')
        feature_identity = feature_id
        for label, role in [('vq01','baseline'),(name,'candidate')]:
            if report['binding'][role]!=lock[label]['binding']:
                raise ValueError(f'{label} image differs from blind lock')
            bindings[label]=report['binding'][role]
        with np.load(archive,allow_pickle=False) as data:
            if labels is None:
                labels = data['labels']
                scores['vq01'] = data['baseline']
            np.testing.assert_array_equal(data['labels'], labels)
            np.testing.assert_array_equal(data['baseline'],scores['vq01'])
            scores[name]=data['candidate']
        reports[name]=digest(path/'report.json')
    output = {}
    for key, ids in [('all',np.ones(len(labels),bool)), ('on',labels==7), ('off',labels==6)]:
        truth=labels[ids]
        preds={k:v[ids].argmax(1) for k,v in scores.items()}
        group={}
        for name,pred in preds.items():
            ok = pred==truth
            more = {}
            for ref,other in preds.items():
                old = other==truth
                more[ref] = dict(gained=int((~old & ok).sum()),lost=int((old & ~ok).sum()))
            group[name]=dict(correct=int(ok.sum()),total=len(truth),
                on_off_swaps=int((((truth==6)&(pred==7))|((truth==7)&(pred==6))).sum()),
                paired_vs=more)
        output[key]=group
    return dict(archive_reports=reports,bindings=bindings,fold=feature_identity,metrics=output)


if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--root',required=True,type=Path)
    p.add_argument('--lock',required=True,type=Path)
    p.add_argument('--model',required=True,action='append')
    args=p.parse_args()
    result=compare(args.root,args.lock,args.model)
    (args.root/'comparison.json').write_text(json.dumps(result,indent=2)+'\n',encoding='utf-8')
    print({k:v['correct'] for k,v in result['metrics']['all'].items()})
