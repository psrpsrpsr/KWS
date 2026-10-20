"""Fail-closed parsing of real DUT samples; classification is not an RTL gate."""
import hashlib
import re


def audio_evidence(log,first,count,samples):
    if not 0<=first<100 or not 1<=count<=4 or first+count>len(samples):
        raise ValueError("invalid batch range")
    rows=re.findall(r"^ABI2_AUDIO_SAMPLE index=(\d+) split=(\d+) bytes=([0-9a-f]{32}) "
                    r"start_to_checked_cycles=(\d+) matched=(\d+)$",log,re.M)
    if len(rows)!=count or len(re.findall(r"^ABI2_AUDIO_SAMPLE\b",log,re.M))!=count:
        raise ValueError("missing, duplicate or malformed sample")
    result=[]
    for n,(idx,split,hex_data,cycles,matched) in enumerate(rows):
        index=first+n; s=samples[index]; data=bytes.fromhex(hex_data)
        if int(idx)!=index or int(split)!=index%2 or int(matched)!=n+1:
            raise ValueError("sample order, identity, layout or matching")
        if not 0<int(cycles)<=4020000: raise ValueError("unbounded/vacuous latency")
        if data[12:]!=bytes(4) or hashlib.sha256(data[:12]).hexdigest()!=s["logits_sha256"]:
            raise ValueError("raw observed logits/padding mismatch")
        signed=[v if v<128 else v-256 for v in data[:12]]
        prediction=max(range(12),key=lambda j:signed[j])
        if prediction!=s["expected_prediction"]: raise ValueError("prediction inconsistent with golden")
        result.append(dict(index=index,source_index=s["source_index"],label=s["label"],prediction=prediction,
                           classification_correct=prediction==s["label"],bytes=hex_data,
                           start_to_checked_cycles=int(cycles),split=bool(int(split))))
    names="first jobs accepted expected actual matched R W B AR AW commits publishes macro pending".split()
    pattern="^ABI2_AUDIO_BATCH "+" ".join(name+r"=(\d+)" for name in names)+"$"
    batches=re.findall(pattern,log,re.M)
    split=sum(i%2 for i in range(first,first+count))
    expected=[first]+[count]*5+[505*count,2*count,count+split,32*count+split,count+split,1,1,16667*count,0]
    if len(batches)!=1 or list(map(int,batches[0]))!=expected:
        raise ValueError("batch lifecycle/DMA accounting")
    if re.findall(r"^ABI2_BP_COMPLETION done=(\d+)$",log,re.M)!=[str(count)]:
        raise ValueError("missing/duplicate DONE witness")
    return dict(samples=result,batch=dict(zip(names,expected)))


def self_evidence(log,count,negative):
    rows=re.findall(r"^ABI2_AUDIO_SELF jobs=(\d+) matched=(\d+) rejected=(\d+) actual_first=(\d+)$",log,re.M)
    return len(rows)==1 and list(map(int,rows[0]))==[count,count,int(bool(negative)),count//2]
