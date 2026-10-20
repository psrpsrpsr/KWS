"""Structural screening grounded in ABI2 packing and RTL request schedules.

No training/accuracy prediction/RTL execution. Causal addresses are a hypothetical
extension; grouped lowering additionally assumes free group packing (lower bound).
All per-port counts and assumptions remain explicit in generated evidence.
"""
import os,sys,json,math,hashlib,csv,re
from pathlib import Path
import torch
from torch import nn

HERE=Path(__file__).parent
TARGET=HERE.parents[3]
sys.path.insert(0,os.environ['BCRESNET_SOURCE_ROOT'])
sys.path.insert(0,str(TARGET/'generated/abi2'))
import kws_npu_abi2 as abi
from bcresnet import ConvBNReLU
import train_w1_channel_candidate as w1
w1.ConvBNReLU=ConvBNReLU
from train_slim_channels import SlimBCResNets,model_stats
from causal_bcresnet import make_causal,build_model,CausalConv2d

OUT=HERE/'hardware_screening'
LANES=abi.SPAD_BANK_COUNT
_dense_rtl=(HERE.parents[1]/'abi2/abi2_cim_dense_engine.sv').read_text(encoding='utf-8')
MACRO_OUTPUTS=int(re.search(r'CIM_M\s*=\s*(\d+)',_dense_rtl).group(1))
MACRO_K=int(re.search(r'CIM_N\s*=\s*(\d+)',_dense_rtl).group(1))
assert MACRO_OUTPUTS==8 and MACRO_K==64, 'Update scheduling tests for changed Macro geometry'
assert abi.SPAD_BANK_COUNT*abi.SPAD_WORD_BYTES==16


def ceildiv(x,y):return (x+y-1)//y
def align(x,n):return ceildiv(x,n)*n


def build(config):
    model=SlimBCResNets(config.get('widths',[8,12,16,20]),{},None).eval()
    bn_stages=config.get('bn_stages',[])
    for stage,blocks in enumerate(model.BCBlocks):
        for b in blocks:
            if stage in bn_stages:
                dw=b.f2[-1].block
                dw[1]=nn.BatchNorm2d(dw[0].out_channels)
    changed=[]
    per_group=config.get('per_group',1)
    scope=config.get('group_scope','none')
    for name,m in list(model.named_modules()):
        selected=(scope=='all' or (scope=='frequency' and '.f2.' in name) or
                  (scope=='temporal' and '.f1.' in name) or (scope=='classifier' and name=='classifier.0'))
        if selected and isinstance(m,nn.Conv2d) and m.groups==m.in_channels and m.in_channels>1:
            assert m.in_channels%per_group==0
            replacement=nn.Conv2d(m.in_channels,m.out_channels,m.kernel_size,m.stride,m.padding,
                                  m.dilation,m.in_channels//per_group,bias=m.bias is not None)
            parent=model.get_submodule(name.rsplit('.',1)[0]);parent._modules[name.rsplit('.',1)[1]]=replacement
            changed.append(name)
    for blocks in model.BCBlocks:
        for b in blocks:
            if config.get('causal',True):make_causal(b.f1[0].block[0])
            if config.get('activation','silu')=='relu':b.f1[0].block[2]=nn.ReLU(True)
    if config.get('causal',True):
        make_causal(model.cnn_head[0]);make_causal(model.classifier[0])
    model.eval()
    return model,changed


def valid_taps(conv,shape,out_shape):
    _,_,hin,win=shape;_,_,hout,wout=out_shape
    kh,kw=conv.kernel_size;dh,dw=conv.dilation;sh,sw=conv.stride
    ph=conv.padding[0]
    pw=(kw-1)*dw if isinstance(conv,CausalConv2d) else conv.padding[1]
    vh=sum(0<=h*sh+tap*dh-ph<hin for h in range(hout) for tap in range(kh))
    vw=sum(0<=w*sw+tap*dw-pw<win for w in range(wout) for tap in range(kw))
    return vh*vw


def new_counter():
    return dict(spad_read_requests=0,spad_read_bank_words=0,spad_write_requests=0,
                spad_write_bank_words=0,weight_row_read_requests=0,
                parameter_runtime_record_reads=0,parameter_preflight_record_reads=0,lut_byte_reads=0)


def analyze(config):
    model,changed=build(config)
    shapes={};handles=[]
    for name,m in model.named_modules():
        if isinstance(m,nn.Conv2d):
            def hook(m,args,y,key=name):shapes[key]=(tuple(args[0].shape),tuple(y.shape))
            handles.append(m.register_forward_hook(hook))
    with torch.no_grad():assert model(torch.zeros(1,1,40,101)).shape==(1,12)
    for h in handles:h.remove()
    stats=model_stats(model,torch.device('cpu'))
    ledger=[];weight_cursor=0;param_cursor=0;descriptors=0;errors=[]
    def add(name,kind,cout,positions,body,counts,weight_bytes=0,alignment=1,groups=1,k=0):
        nonlocal weight_cursor,param_cursor,descriptors
        base=align(weight_cursor,alignment)
        weight_cursor=base+weight_bytes
        param_cursor+=(abi.OP_HEADER_INDEX_MOD4-param_cursor%4)%4
        param_base=param_cursor;param_cursor+=1+body;descriptors+=1
        counts['parameter_preflight_record_reads']=1+body
        counts['spad_write_requests']=positions*ceildiv(cout,LANES)
        counts['spad_write_bank_words']=positions*cout
        ledger.append(dict(name=name,kind=kind,cout=cout,positions=positions,
                           weight_base=base,weight_bytes=weight_bytes,param_base=param_base,
                           parameter_body_records=body,k_total=k,**counts))
        return base
    def conv(name,norm='affine',silu=False):
        m=model.get_submodule(name);inp,out=shapes[name]
        cout=m.out_channels;cin=m.in_channels;positions=out[2]*out[3]
        valid=valid_taps(m,inp,out)
        depthwise=m.groups==cin and cin==cout
        grouped=m.groups>1 and not depthwise
        parts=m.groups if grouped else 1
        ci=cin//parts;co=cout//parts
        for group in range(parts):
            c=new_counter()
            is_dw=depthwise
            if is_dw:
                c['spad_read_requests']=valid*ceildiv(cout,LANES)
                c['spad_read_bank_words']=valid*cout
            else:
                c['spad_read_requests']=valid*ci*ceildiv(co,MACRO_OUTPUTS)
                c['spad_read_bank_words']=c['spad_read_requests']
            c['parameter_runtime_record_reads']=positions*co+(1 if silu else 0)
            c['lut_byte_reads']=positions*co if silu else 0
            body=co*(5 if norm=='ssn' else 1)+(1 if silu else 0)
            count=co*(1 if is_dw else ci)*math.prod(m.kernel_size)
            k=ci*math.prod(m.kernel_size)
            if not is_dw and k>64:errors.append(f'{name}: Macro K={k}>64')
            base=align(weight_cursor,4 if is_dw else 16)
            if is_dw:c['weight_row_read_requests']=(base+count-1)//16-base//16+1
            else:
                for oc in range(0,co,MACRO_OUTPUTS):
                    lo=base+oc*k;hi=lo+min(MACRO_OUTPUTS,co-oc)*k
                    c['weight_row_read_requests']+=(hi-1)//16-lo//16+1
            add(name+(f'.group{group}' if grouped else ''),'DW_NFU' if is_dw else ('GROUP_CIM_ideal_packed' if grouped else 'DENSE_CIM'),
                co,positions,body,c,count,4 if is_dw else 16,k=k)
    conv('cnn_head.0')
    for stage,blocks in enumerate(model.BCBlocks):
        for idx,b in enumerate(blocks):
            prefix=f'BCBlocks.{stage}.{idx}'
            if b.transition_block:conv(prefix+'.f2.0.block.0')
            dwindex=1 if b.transition_block else 0
            frequency=prefix+f'.f2.{dwindex}.block.0'
            norm='affine' if stage in config.get('bn_stages',[]) else 'ssn'
            conv(frequency,norm)
            _,shape=shapes[frequency];cout=shape[1];height=shape[2];width=shape[3]
            c=new_counter();c['spad_read_requests']=height*width*ceildiv(cout,LANES)
            c['spad_read_bank_words']=height*width*cout
            c['parameter_runtime_record_reads']=width*cout
            add(prefix+'.poolH','POOL_H',cout,width,1,c)
            conv(prefix+'.f1.0.block.0',silu=config.get('activation','silu')=='silu')
            conv(prefix+'.f1.1')
            branches=2 if b.transition_block else 3
            c=new_counter();c['spad_read_requests']=branches*height*width*ceildiv(cout,LANES)
            c['spad_read_bank_words']=branches*height*width*cout
            c['parameter_runtime_record_reads']=branches # shared post-op preloads branch scales once
            add(prefix+'.resadd','RESADD',cout,height*width,branches,c)
    conv('classifier.0');conv('classifier.1')
    c=new_counter();channels=32;width=101
    c['spad_read_requests']=width*ceildiv(channels,LANES);c['spad_read_bank_words']=width*channels
    c['parameter_runtime_record_reads']=channels
    add('classifier.gap','GAP_W',channels,1,1,c)
    conv('classifier.5')
    totals={key:sum(r[key] for r in ledger) for key in new_counter()}
    totals['memory_port_requests']=sum(v for k,v in totals.items() if k not in ('spad_read_bank_words','spad_write_bank_words'))
    totals['parameter_record_reads']=totals['parameter_runtime_record_reads']+totals['parameter_preflight_record_reads']
    dense=[r for r in ledger if r['kind'] in ('DENSE_CIM','GROUP_CIM_ideal_packed')]
    utilization=dict(weight_alignment_padding_bytes=weight_cursor-stats['conv_kernel_elements'],
        spad_write_unused_lane_slots=LANES*totals['spad_write_requests']-totals['spad_write_bank_words'],
        cim_compute_calls=sum(r['positions']*ceildiv(r['cout'],8) for r in dense),
        cim_program_pulses=sum(32*ceildiv(r['cout'],8) for r in dense),
        cim_output_unused_slots=sum(r['positions']*(8*ceildiv(r['cout'],8)-r['cout']) for r in dense),
        cim_output_utilization=sum(r['positions']*r['cout'] for r in dense)/sum(r['positions']*8*ceildiv(r['cout'],8) for r in dense))
    if weight_cursor>abi.WEIGHT_BYTES:errors.append(f'Weight SRAM {weight_cursor}>{abi.WEIGHT_BYTES}')
    if param_cursor>abi.PARAMETER_RECORD_COUNT:errors.append(f'Parameter SRAM {param_cursor}>{abi.PARAMETER_RECORD_COUNT}')
    if descriptors>abi.DESC_COUNT_MAX:errors.append(f'Descriptors {descriptors}>{abi.DESC_COUNT_MAX}')
    max_act=max(shape[1][2]*shape[1][3]*ceildiv(shape[1][1],LANES) for shape in shapes.values())
    if max_act>abi.ACTIVATION_ENTRIES_PER_BANK:errors.append(f'ACT bank entries {max_act}>{abi.ACTIVATION_ENTRIES_PER_BANK}')
    max_f1=max(shape[1][3]*ceildiv(shape[1][1],LANES) for name,shape in shapes.items() if '.f1.' in name)
    if max_f1>abi.F1_ENTRIES_PER_BANK:errors.append(f'F1 bank entries {max_f1}>{abi.F1_ENTRIES_PER_BANK}')
    return dict(config=config,**stats,weight_logical_allocated_bytes=weight_cursor,
                weight_storage_rows_16B=ceildiv(weight_cursor,16),
                weight_bank_words_4B=sum(ceildiv(max(0,min(4,weight_cursor-row*16-bank*4)),4)
                    for row in range(ceildiv(weight_cursor,16)) for bank in range(4)),
                parameter_allocated_records=param_cursor,parameter_allocated_bytes=param_cursor*16,
                max_act_entries_per_bank=max_act,max_f1_entries_per_bank=max_f1,
                descriptor_count=descriptors,changed_depthwise_layers=changed,
                mapping_errors=sorted(set(errors)),
                deployment_supported=False,
                unsupported=(['ABI2 lacks causal padding'] if config.get('causal',True) else [])+(['grouped conv needs lowering + tensor repack; repack traffic excluded'] if changed else [])+(['BN spatial fusion needs exporter update'] if config.get('bn_stages') else []),
                counts_are='optimistic group-packing lower bound' if changed else ('RTL-schedule estimate with hypothetical causal padding' if config.get('causal',True) else 'RTL-schedule analytical estimate'),
                utilization=utilization,memory=totals,ledger=ledger)


def main():
    torch.set_num_threads(1)
    OUT.mkdir(exist_ok=True)
    configs=[dict(name='baseline_full_causal'),dict(name='align4_no_change'),
             dict(name='align8_down',widths=[8,8,16,16]),dict(name='align8_up',widths=[8,16,16,24]),
             dict(name='align8_s1_down',widths=[8,8,16,20]),dict(name='align8_s3_down',widths=[8,12,16,16]),
             dict(name='bn_all',bn_stages=[0,1,2,3])]
    configs += [dict(name=f'bn_stage{s}',bn_stages=[s]) for s in range(4)]
    configs += [dict(name=f'group_{scope}_cpg{cpg}',group_scope=scope,per_group=cpg)
                for scope in ['all','frequency','temporal','classifier'] for cpg in [2,4]]
    results=[analyze(c) for c in configs]
    baseline=results[0]
    assert baseline['trainable_params']==9232 and baseline['conv_kernel_elements']==6804
    assert baseline['weight_logical_allocated_bytes']==6864, 'Cross-check existing exporter allocation'
    assert baseline['descriptor_count']==69
    assert results[1]['memory']==baseline['memory']
    assert results[6]['trainable_params']==9232-8*184
    assert results[6]['conv_kernel_elements']==6804
    assert results[6]['memory']['spad_read_requests']==baseline['memory']['spad_read_requests']
    # Equal-width stage projections must preserve baseline graph semantics.
    torch.manual_seed(0);model,_=build(configs[0]);reference=build_model(5).eval()
    model.load_state_dict(reference.state_dict(),strict=True)
    with torch.no_grad():
        x=torch.randn(1,1,40,101);torch.testing.assert_close(model(x),reference(x),rtol=0,atol=0)
    files=[TARGET/'generated/abi2/kws_npu_abi2.py',TARGET/'tools/compile_kws_w8a8.py',
           TARGET/'tools/export_kws_qat_specs.py',HERE.parents[1]/'abi2/abi2_cim_dense_engine.sv',
           HERE.parents[1]/'abi2/abi2_nfu_engine.sv',HERE.parents[1]/'abi2/abi2_shared_postop.sv']
    sources={str(p):hashlib.sha256(p.read_bytes()).hexdigest() for p in files}
    report=dict(scope='structural screening only; no training; not RTL measured; not production exporter outputs',
                hardware=dict(spad_lanes=LANES,cim_outputs=8,weight_row_bytes=16,weight_capacity_bytes=8192),
                checks='PASS: actual model parameters/MACs, baseline6864B/69desc, lane4 no-op, BN delta, baseline model output equality',
                sources=sources,candidates=results)
    (OUT/'candidate_costs.json').write_text(json.dumps(report,indent=2),encoding='utf-8')
    with (OUT/'candidate_costs.csv').open('w',newline='',encoding='utf-8-sig') as f:
        fields=['name','parameters','weight_rows','weight_reads','spad_reads','spad_writes','param_reads','lut_reads','total_requests','descriptors','weight_bytes','parameter_bytes','mapping_errors']
        writer=csv.DictWriter(f,fieldnames=fields);writer.writeheader()
        for r in results:
            m=r['memory'];writer.writerow(dict(name=r['config']['name'],parameters=r['trainable_params'],
                weight_rows=r['weight_storage_rows_16B'],weight_reads=m['weight_row_read_requests'],
                spad_reads=m['spad_read_requests'],spad_writes=m['spad_write_requests'],param_reads=m['parameter_record_reads'],
                lut_reads=m['lut_byte_reads'],total_requests=m['memory_port_requests'],descriptors=r['descriptor_count'],
                weight_bytes=r['weight_logical_allocated_bytes'],parameter_bytes=r['parameter_allocated_bytes'],mapping_errors='; '.join(r['mapping_errors'])))
    print(json.dumps([{k:r[k] for k in ['config','trainable_params','weight_storage_rows_16B','mapping_errors']}|dict(memory=r['memory']['memory_port_requests']) for r in results],indent=2))


if __name__=='__main__':main()
