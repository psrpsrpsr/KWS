"""Evaluation evidence accounting and explicit statistical limits for a frozen teacher."""
from collections import Counter
import math
import numpy as np


def wilson(correct,total):
    if type(total) is not int or total<=0 or not 0<=correct<=total: raise ValueError('bad binomial counts')
    z=1.959963984540054; p=correct/total; denom=1+z*z/total
    center=(p+z*z/(2*total))/denom
    radius=z*math.sqrt(p*(1-p)/total+z*z/(4*total*total))/denom
    return [100*max(0,center-radius),100*min(1,center+radius)]


def summarize(rows, logits, labels):
    logits=np.asarray(logits,dtype=np.float32)
    if logits.shape!=(len(rows),12) or not np.isfinite(logits).all(): raise ValueError('bad logits')
    if sorted(labels.values())!=list(range(12)): raise ValueError('bad class map')
    if not rows or any(r['split']!='test' for r in rows): raise ValueError('not a test-only result')
    pcm=[r['pcm_sha256'] for r in rows]
    if len(set(pcm))!=len(pcm): raise ValueError('duplicate evaluated PCM')
    y=np.array([r['label'] for r in rows],dtype=np.int64); pred=logits.argmax(1)
    if np.any((y<0)|(y>11)): raise ValueError('bad labels')
    confusion=np.zeros((12,12),dtype=np.int64)
    np.add.at(confusion,(y,pred),1)
    if np.any(confusion.sum(1)==0): raise ValueError('missing class')
    names={value:key for key,value in labels.items()}; correct=int(np.sum(y==pred)); n=len(rows)
    per_class={}
    for label in range(12):
        total=int(confusion[label].sum()); good=int(confusion[label,label]); predicted=int(confusion[:,label].sum())
        per_class[names[label]]={'label':label,'samples':total,'correct':good,'recall_percent':100*good/total,
            'precision_percent':100*good/predicted if predicted else 0.0}
    speech=[i for i,r in enumerate(rows) if r['kind']=='speech']
    keywords=[i for i in speech if rows[i]['label']>=2]
    if not speech or not keywords: raise ValueError('missing speech/keywords')
    groups={}
    for i in speech:
        counts=groups.setdefault(rows[i]['speaker'],[0,0]); counts[0]+=int(y[i]==pred[i]); counts[1]+=1
    cluster_counts=np.asarray(list(groups.values()),dtype=np.int64)
    rng=np.random.default_rng(240925)
    ratios=[]
    for _ in range(2000):
        draws=rng.integers(0,len(cluster_counts),len(cluster_counts))
        good,total=cluster_counts[draws].sum(0)
        ratios.append(100*good/total)
    return {'samples':n,'correct':correct,'accuracy_percent':100*correct/n,
        'balanced_accuracy_percent':float(np.mean([v['recall_percent'] for v in per_class.values()])),
        'confusion_matrix':confusion.tolist(),'per_class':per_class,
        'wilson95_iid_reference_percent':wilson(correct,n),
        'speech_only':{'samples':len(speech),'correct':int(np.sum(y[speech]==pred[speech])),
            'accuracy_percent':100*float(np.mean(y[speech]==pred[speech])),
            'speakers':len(groups),'speaker_cluster_bootstrap95_percent':np.quantile(ratios,[0.025,0.975]).tolist(),
            'bootstrap_replicates':2000,'bootstrap_seed':240925},
        'keyword_only':{'samples':len(keywords),'accuracy_percent':100*float(np.mean(y[keywords]==pred[keywords]))},
        'silence_noise_source_count':len({r['source_sha256'] for r in rows if r['kind']=='noise_crop'}),
        'statistical_limits':'Overall Wilson interval is an IID reference, not a speaker/noise-independent guarantee. '
            'Speaker bootstrap covers speech only, conditional on this dataset. Silence has only two held-out noise sources.'}


def verify_read_phases(logs,manifest_rows,epochs):
    rows={s:[r for r in manifest_rows if r['split']==s] for s in ('train','valid')}
    counts={s:len(r) for s,r in rows.items()}; cursor=0
    for split in ['train','valid']*epochs+['valid']*3:
        chunk=logs[cursor:cursor+counts[split]]; cursor+=counts[split]
        if len(chunk)!=counts[split] or any(r['split']!=split for r in chunk): raise ValueError('read phase mismatch/test read')
        if sorted(r['index'] for r in chunk)!=list(range(counts[split])): raise ValueError('missing/duplicate read')
        for r in chunk:
            original=rows[split][r['index']]
            if r['pcm_sha256']!=original['pcm_sha256'] or r['label']!=original['label']:
                raise ValueError('read identity mismatch')
            if r['augment']!=(split=='train'): raise ValueError('invalid augmentation')
    if cursor!=len(logs): raise ValueError('unexpected extra read')
    return dict(Counter(r['split'] for r in logs))
