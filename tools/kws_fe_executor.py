"""Independent scalar descriptor/micro-operation FE model (NOT cycle-accurate RTL).

One command is outstanding. A generator retires its writes only when a result
is delivered back; the harness can delay request/result or abort without
advancing the generator. Butterfly is one functional micro-op using four raw
32x32 products, NOT a claim of one-cycle hardware execution.
"""
from dataclasses import dataclass
import hashlib
import random

import numpy as np
from tools.kws_fe_contract import Descriptor, preflight, range_proof, reflect_index, rne


def sat(v,bits): return max(-(1 << (bits-1)),min((1 << (bits-1))-1,v))


def multiply32(a,b,unsigned=False):
    low,high=(0,(1 << 32)-1) if unsigned else (-(1 << 31),(1 << 31)-1)
    if not low<=a<=high or not low<=b<=high: raise OverflowError('32-bit multiplier operand')
    return a*b


@dataclass(frozen=True)
class Command:
    tag: tuple  # (epoch, frame, opcode, stage, index)
    kind: str
    operands: tuple


def execute(command):
    a=command.operands
    if command.kind=='window':
        return (sat(rne(multiply32(a[0],a[1]),15),16),),1
    if command.kind=='butterfly':
        ar,ai,br,bi,wr,wi=a
        rr=rne(multiply32(br,wr)-multiply32(bi,wi),15)
        ri=rne(multiply32(br,wi)+multiply32(bi,wr),15)
        return (sat(ar+rr,32),sat(ai+ri,32),sat(ar-rr,32),sat(ai-ri,32)),4
    if command.kind=='power':
        p=multiply32(a[0],a[0])+multiply32(a[1],a[1])
        if not 0<=p<(1 << 63): raise OverflowError('power INT64')
        return (p,),2
    if command.kind=='mel':
        power,coef,acc=a
        product=multiply32(power&0xffffffff,coef,True)+(multiply32(power>>32,coef,True)<<32)
        total=acc+product  # Full 80-bit-equivalent Python integer before range gate.
        if not 0<=total<(1 << 63): raise OverflowError('Mel INT64')
        return (total,),2
    if command.kind=='requant':
        value,multiplier,shift=a
        return (sat(rne(multiply32(value,multiplier),shift),8),),1
    raise ValueError('unknown micro-op')


class FrontendExecutor:
    def __init__(self,tables):
        # Copy immutable table payloads so caller mutations cannot change a live job.
        self.tables={k:tuple(v) for k,v in tables.items()}
        t=self.tables
        self.proof=range_proof(t['coeff.hamming_q15'],t['coeff.twiddle_real_q15'],
            t['coeff.twiddle_imag_q15'],t['coeff.mel_q15'],t['coeff.log_mantissa_lut_q20'])
        self.sparse=tuple(tuple((m,t['coeff.mel_q15'][k*40+m]) for m in range(40)
                                if t['coeff.mel_q15'][k*40+m]) for k in range(257))
        if sum(map(len,self.sparse))!=493 or max(map(len,self.sparse))!=2:
            raise ValueError('noncanonical sparse Mel geometry')
        for name,value in (('constant.epsilon_mel_q45',35184372),('constant.ln2_q20',726817),
                           ('constant.mel_log_denominator_q20',32706787)):
            if t[name]!=(value,): raise ValueError('profile constant mismatch')

    def commands(self,program,pcm,*,epoch=0,multiplier,shift,pcm_addr=0x100000,feature_addr=0x200000):
        preflight(program,pcm_addr=pcm_addr,feature_addr=feature_addr,multiplier=multiplier,shift=shift)
        if type(epoch) is not int or epoch<0: raise ValueError('bad epoch')
        pcm=np.asarray(pcm)
        if pcm.dtype!=np.int16 or pcm.shape!=(16000,): raise ValueError('requires PCM16[16000]')
        pcm=pcm.copy().tolist()
        desc=[Descriptor.decode(program[i:i+16]) for i in range(0,80,16)]
        t=self.tables
        capture={'pcm16':pcm,'frames_pcm16':[],'windowed_pcm16':[],
            'fft_real_int32':[],'fft_imag_int32':[],'power_int64':[],
            'mel_acc_q15_int64':[],'log_mel_q20':[],'network_input_int8':[]}
        retired=[]
        for frame in range(101):
            codes=[]
            for d in desc:
                if d.opcode==1:
                    samples=[pcm[reflect_index(frame,k)] for k in range(d.count)]
                    win=[]
                    for k,x in enumerate(samples):
                        result=yield Command((epoch,frame,d.opcode,0,k),'window',(x,t['coeff.hamming_q15'][k]))
                        win.append(result[0])
                    win += [0]*32
                    capture['frames_pcm16'].append(samples); capture['windowed_pcm16'].append(win)
                    real=[0]*512; imag=[0]*512
                    for k,value in enumerate(win): real[int(f'{k:09b}'[::-1],2)]=value
                elif d.opcode==2:
                    length=2
                    for stage in range(1,10):
                        half=length//2; out_r=[0]*d.count; out_i=[0]*d.count
                        index=0
                        for base in range(0,d.count,length):
                            for k in range(half):
                                a=base+k; b=a+half; tw=k*(d.count//length)
                                operands=(real[a],imag[a],real[b],imag[b],
                                    t['coeff.twiddle_real_q15'][tw],t['coeff.twiddle_imag_q15'][tw])
                                result=yield Command((epoch,frame,d.opcode,stage,index),'butterfly',operands)
                                out_r[a],out_i[a],out_r[b],out_i[b]=result
                                index+=1
                        # Entire stage writes have returned before swapping banks.
                        real,imag=out_r,out_i; length*=2
                    capture['fft_real_int32'].append(real[:257]); capture['fft_imag_int32'].append(imag[:257])
                elif d.opcode==3:
                    power=[]
                    for k in range(d.count):
                        result=yield Command((epoch,frame,d.opcode,0,k),'power',(real[k],imag[k]))
                        power.append(result[0])
                    capture['power_int64'].append(power)
                elif d.opcode==4:
                    mel=[0]*40; index=0
                    for k,terms in enumerate(self.sparse):
                        for band,coef in terms:
                            result=yield Command((epoch,frame,d.opcode,0,index),'mel',(power[k],coef,mel[band]))
                            mel[band]=result[0]; index+=1
                    if index!=d.count: raise ValueError('Mel term count')
                    capture['mel_acc_q15_int64'].append(mel.copy())
                elif d.opcode==5:
                    logs=[]
                    for band in range(d.count):
                        positive=mel[band]+35184372; e=positive.bit_length()-1
                        normalized=positive>>(e-12) if e>=12 else positive<<(12-e)
                        value=e*726817+t['coeff.log_mantissa_lut_q20'][normalized-4096]-32706787
                        result=yield Command((epoch,frame,d.opcode,0,band),'requant',(value,multiplier,shift))
                        logs.append(value); codes.append(result[0])
                    capture['log_mel_q20'].append(logs); capture['network_input_int8'].append(codes)
                retired.append((epoch,frame,d.opcode))
        for name in capture:
            dtype=np.int8 if name=='network_input_int8' else np.int16 if name in ('pcm16','frames_pcm16','windowed_pcm16') else np.int32 if name.startswith('fft_') else np.int64
            capture[name]=np.asarray(capture[name],dtype=dtype)
        wire=capture['network_input_int8'].tobytes() # [time,band], WHC
        capture['network_input_int8']=capture['network_input_int8'].T[None,:,:].copy()
        return {'capture':capture,'feature_bytes':wire,'retired':retired}

    def run(self,program,pcm,*,stall_seed=None,abort_after=None,**job):
        gen=self.commands(program,pcm,**job)
        rng=random.Random(stall_seed); result=None; count=0; mults=0; delays=0
        tags=hashlib.sha256(); first=None; last=None; op_counts={}; committed=0
        while True:
            try: command=gen.send(result)
            except StopIteration as done:
                return {**done.value,'status':'complete','micro_ops':count,'multiplies':mults,
                        'committed_results':committed,'op_counts':op_counts,'delay_slots':delays,
                        'tag_sha256':tags.hexdigest(),'first_tag':first,'last_tag':last}
            if abort_after is not None and count>=abort_after:
                gen.close()
                return {'status':'aborted','feature_bytes':None,'micro_ops':count,'committed_results':committed}
            # These are logical pause slots, NOT hardware cycle/latency estimates.
            request_delay=rng.randrange(4) if stall_seed is not None else 0
            result_delay=rng.randrange(4) if stall_seed is not None else 0
            for _ in range(request_delay):
                if not isinstance(command.operands,tuple): raise ValueError('unstable request payload')
            result,nmul=execute(command)
            for _ in range(result_delay):
                if not isinstance(result,tuple): raise ValueError('unstable result payload')
            delays+=request_delay+result_delay
            tags.update(repr(command.tag).encode())
            first=command.tag if first is None else first; last=command.tag
            count+=1; committed+=1; mults+=nmul
            op_counts[command.kind]=op_counts.get(command.kind,0)+1
