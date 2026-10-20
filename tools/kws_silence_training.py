"""Train-only silence diversity with a private RNG; speech augmentation unchanged."""
import hashlib
import math
import torch
from tools.kws_clean_training import TrainingData

SILENCE_SEED=440925
POLICY={'original':0.25,'train_crop':0.25,'procedural':0.45,'zero':0.05,
        'target_rms_log10':[-4.0,-1.0],'procedural_psd_exponent':[-1.0,2.0],
        'seed':SILENCE_SEED,'speech_augmentation':'unchanged, original global Torch RNG'}


def silence_waveform(x,noise,generator,*,force_mode=None):
    if tuple(x.shape)!=(1,16000) or x.dtype!=torch.float32: raise ValueError('requires mono FP32 1-second PCM grid')
    if force_mode is None:
        draw=int(torch.randint(20,(),generator=generator))
        mode='original' if draw<5 else 'train_crop' if draw<10 else 'procedural' if draw<19 else 'zero'
    else: mode=force_mode
    info={'mode':mode}
    if mode=='original': y=x.clone()
    elif mode=='zero': y=torch.zeros_like(x)
    elif mode in ('train_crop','procedural'):
        rms=10**(-4+3*float(torch.rand((),generator=generator))); info['target_rms']=rms
        if mode=='train_crop':
            if not noise or any(n.ndim!=1 or len(n)<16000 for n in noise): raise ValueError('invalid train noise')
            source=int(torch.randint(len(noise),(),generator=generator)); n=noise[source]
            offset=int(torch.randint(len(n)-16000+1,(),generator=generator))
            y=n[offset:offset+16000].clone().reshape(1,16000)
            info.update(train_noise_index=source,offset=offset)
        else:
            exponent=-1+3*float(torch.rand((),generator=generator)); info['psd_exponent']=exponent
            white=torch.randn(16000,generator=generator)
            spectrum=torch.fft.rfft(white)
            bins=torch.arange(len(spectrum),dtype=torch.float32).clamp_min(1)
            spectrum*=bins.pow(-exponent/2); spectrum[0]=0
            y=torch.fft.irfft(spectrum,n=16000).reshape(1,16000)
        y=y-y.mean(); power=float(y.square().mean().sqrt())
        if not math.isfinite(power) or power<=0: raise ValueError('degenerate generated noise')
        y=y*(rms/power)
    else: raise ValueError('unknown silence mode')
    if not torch.isfinite(y).all(): raise ValueError('nonfinite silence')
    pcm=torch.round(y*32768).clamp(-32768,32767).to(torch.int16)
    info['output_pcm_sha256']=hashlib.sha256(pcm.numpy().astype('<i2',copy=False).tobytes()).hexdigest()
    return pcm.float()/32768,info


class SilenceTrainingData(TrainingData):
    def __init__(self,manifest,expected_sha):
        super().__init__(manifest,expected_sha)
        self.silence_generator=torch.Generator().manual_seed(SILENCE_SEED)
        self.silence_events=[]

    def augment(self,x,label):
        if label!=0: return super().augment(x,label)
        read=self.reads[-1]
        if read['split']!='train' or not read['augment'] or read['label']!=0:
            raise ValueError('silence augmentation crossed data boundary')
        y,event=silence_waveform(x,self.noise,self.silence_generator)
        event.update(index=read['index'],input_pcm_sha256=read['pcm_sha256'])
        if event['mode']=='train_crop': event['train_noise_sha256']=self.noise_sha[event['train_noise_index']]
        self.silence_events.append(event)
        return y
