"""Read-only content/speaker screening for a new Speech Commands evaluation."""
import hashlib
import io
import re
import numpy as np
import soundfile as sf
from scipy.signal import correlate, correlation_lags

LABELS = {'_silence_':0, '_unknown_':1, 'down':2, 'go':3, 'left':4,
          'no':5, 'off':6, 'on':7, 'right':8, 'stop':9, 'up':10, 'yes':11}

def sha(path):
    h=hashlib.sha256()
    with open(path,'rb') as f:
        for b in iter(lambda:f.read(8*1024*1024),b''): h.update(b)
    return h.hexdigest()

def pcm(path):
    info=sf.info(path)
    if (info.samplerate,info.channels,info.subtype)!=(16000,1,'PCM_16'):
        raise ValueError('requires mono PCM16/16k: '+str(path))
    x,_=sf.read(path,dtype='int16')
    return x.astype('<i2',copy=False)

def canonical(x):
    y=np.zeros(16000,dtype='<i2'); y[:min(16000,len(x))]=x[:16000]
    return y

def digest(x): return hashlib.sha256(x.tobytes()).hexdigest()

def reference_decode(data):
    """Historical float-WAV silence is normalized to PCM16 for exclusion only."""
    with sf.SoundFile(io.BytesIO(data)) as f:
        if (f.samplerate,f.channels)!=(16000,1): raise ValueError('invalid reference rate/channels')
        subtype=f.subtype
        if subtype=='PCM_16': x=f.read(dtype='int16')
        elif subtype=='FLOAT':
            v=f.read(dtype='float64')
            if not np.isfinite(v).all(): raise ValueError('nonfinite historical WAV')
            x=np.clip(np.rint(v*32768),-32768,32767).astype('<i2')
        else: raise ValueError('unsupported historical WAV subtype: '+subtype)
    return x.astype('<i2',copy=False),subtype

def speaker(path):
    m=re.fullmatch(r'([0-9a-f]+)_nohash_\d+\.wav',path.name)
    return m[1] if m else None

def fingerprint(x):
    """64 log spectral bands; only a shortlist heuristic, not identity proof."""
    v=x.astype(np.float64); v-=v.mean()
    power=np.abs(np.fft.rfft(v,n=16384))**2
    bands=np.array([np.mean(a) for a in np.array_split(power[1:],64)])
    f=np.log(np.maximum(bands,1e-12)); f-=f.mean()
    return (f/max(np.linalg.norm(f),1e-12)).astype(np.float32)

def shifted_correlation(x,y,max_shift=1600):
    """Gain/polarity/DC tolerant overlap correlation, >=90% overlap."""
    a=x.astype(np.float64); b=y.astype(np.float64)
    a-=a.mean(); b-=b.mean()
    cc=correlate(a,b,mode='full',method='fft')
    lags=correlation_lags(len(a),len(b)); keep=np.abs(lags)<=max_shift
    lag=lags[keep]; cc=cc[keep]
    sa=np.r_[0,np.cumsum(a*a)]; sb=np.r_[0,np.cumsum(b*b)]
    a0=np.maximum(lag,0); b0=np.maximum(-lag,0); n=len(a)-np.abs(lag)
    energy=(sa[a0+n]-sa[a0])*(sb[b0+n]-sb[b0])
    values=np.abs(cc)/np.sqrt(np.maximum(energy,1e-30))
    i=int(values.argmax()); return float(values[i]),int(lag[i])

def exact_reasons(row,raw,decoded,effective,speakers):
    reasons=[]
    if row['source_sha256'] in raw: reasons.append('raw_file_overlap')
    if row['decoded_sha256'] in decoded: reasons.append('decoded_pcm_overlap')
    if row['pcm_sha256'] in effective: reasons.append('effective_pcm_overlap')
    if not row['speaker']: reasons.append('missing_speaker_id')
    elif row['speaker'] in speakers: reasons.append('known_speaker')
    return reasons
