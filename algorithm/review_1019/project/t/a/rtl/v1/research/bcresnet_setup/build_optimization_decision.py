"""Recompute legacy noncausal costs and assemble an evidence-backed decision table."""
import json, hashlib
from pathlib import Path
import torch
from screen_hardware_candidates import analyze, HERE

OUT=HERE/'optimization_decision'
evidence={}
def read(path):
    p=Path(path)
    if not p.is_absolute(): p=HERE/p
    evidence[str(p)]=hashlib.sha256(p.read_bytes()).hexdigest()
    return json.loads(p.read_text(encoding='utf-8-sig'))
def link(path,label='项目实测'):
    return f'[{label}](../{path})'
def acc(result): return result['accuracy_pct']

def main():
    torch.set_num_threads(1)
    OUT.mkdir(exist_ok=True)
    configs=[dict(name='original_silu'),dict(name='original_relu',activation='relu')]
    configs += [dict(name=n,widths=w) for n,w in [('w1',[8,8,16,16]),('w2',[8,4,8,8]),('w3',[4,4,8,8]),('w4',[8,8,12,12])]]
    configs += [dict(name='w3_relu',widths=[4,4,8,8],activation='relu')]
    costs={c['name']:analyze(dict(c,causal=False)) for c in configs}
    assert [costs[n]['trainable_params'] for n in ['original_silu','w1','w2','w3','w4']]==[9232,7660,3916,3588,5800]
    assert costs['original_relu']['memory']['lut_byte_reads']==0
    assert costs['w3_relu']['conv_kernel_elements']==2472
    assert costs['original_relu']['conv_mac']==costs['original_silu']['conv_mac']
    baseline=read('E:/bcresnet_runtime/runs/gscv1_tau1_seed0_ptq_int8/ptq_report.json')
    frozen_path='runs/w3_relu_frozen_official_test/test_report.json'
    frozen=read(frozen_path)
    qatcfg=read('runs/w3_relu_qat_seed0/config.json')['qat']
    w1path='runs/w1_distillation_seed0/ce_ptq_mse/official_test_report.json'
    w1=read(w1path)
    apaths={a:f'runs/a1_activation_seed0/{a}_mse/official_test_report.json' for a in ['silu','relu']}
    activ={a:read(p) for a,p in apaths.items()}
    statuses={n:read(f'runs/{n}_channels_seed0/status.json') for n in ['w2','w3','w4']}
    refine=read('runs/w3_refine_channels_seed0/status.json')
    f=frozen['results']
    ptq=f['mse_ptq_w8a8'];qat=f['qat_seed0_w8a8']
    assert ptq['correct']==2763 and qat['correct']==2792
    for result in f.values():
        assert abs(result['accuracy_pct']-100*result['correct']/result['samples'])<1e-9
    base=costs['original_silu']
    def hw(name,ref='original_silu'):
        c=costs[name]; b=costs[ref];m=c['memory'];bm=b['memory']
        reduction=lambda x,y:100*(y-x)/y
        return (f"参数 {c['trainable_params']:,}（减{reduction(c['trainable_params'],b['trainable_params']):.2f}%）；"
                f"Weight占用 {c['weight_storage_rows_16B']}行（原{b['weight_storage_rows_16B']}）；"
                f"动态权重行读 {m['weight_row_read_requests']}（原{bm['weight_row_read_requests']}）；"
                f"总访存请求 {m['memory_port_requests']:,}（减{reduction(m['memory_port_requests'],bm['memory_port_requests']):.2f}%）；"
                f"卷积MAC {c['conv_mac']:,}")
    rows=[]
    def row(option,accuracy,hardware,preconditions,decision):rows.append([option,accuracy,hardware,preconditions,decision])
    row('量化：MSE PTQ（4488 ReLU，对照）',f"测试 {acc(f['fp32']):.6f}%→{acc(ptq):.6f}%，代价 {acc(f['fp32'])-acc(ptq):.6f} 个百分点。{link(frozen_path)}",hw('w3_relu')+'；卷积W8载荷2472B，非整网大小', '冻结的4488 ReLU FP32权重；仅训练集拟合MSE范围、固定量化边界及舍入/饱和规则；无需梯度训练。','作为QAT对照')
    row('量化：固定MSE范围 W8A8 QAT',f"测试 {acc(qat):.6f}%；比PTQ恢复 {acc(qat)-acc(ptq):.6f} 个百分点，仍比同源FP32低 {acc(f['fp32'])-acc(qat):.6f}。{link(frozen_path)}",hw('w3_relu','w3_relu')+'；相对同图PTQ所有结构计数不变，QAT额外硬件收益为0',f"同源FP32 master权重、训练MSE scales与STE封装；BN/SSN冻结运行统计、仿射可训练；SGD lr={qatcfg['lr']}、20轮、batch100、clip5。重载必须用train_slim_qat.QATModel；导出需匹配目标整数规则。",'低比特精度不够时优先；不能当作结构压缩')
    base_test=acc(baseline['fp32_official_test']);base_valid=acc(baseline['fp32_validation'])
    row('剪枝：W1 [8,8,16,16]',f"测试FP32 {acc(w1['fp32_official_test']):.6f}%，相对原模型 {base_test:.6f}%低 {base_test-acc(w1['fp32_official_test']):.6f} 个百分点；MSE PTQ {acc(w1['mse_ptq_official_test']):.6f}%。非等预算配对。{link(w1path)}",hw('w1'),'原v1 best权重；训练集每类80条激活排名；保存通道索引并一致切片DW/PW/BN/SSN和残差；保留跨stage投影。20轮CE后曾再续13轮，续训重置优化器。','优先的温和压缩候选')
    for n,title in [('w4','W4 [8,8,12,12]'),('w2','W2 [8,4,8,8]'),('w3','W3 [4,4,8,8]')]:
        val=statuses[n]['best_validation_accuracy_pct']
        extra=f"；再训练至合计62轮验证 {refine['best_validation_accuracy_pct']:.6f}%" if n=='w3' else ''
        row('剪枝：'+title,f"20轮验证 {val:.6f}%，比原无增强验证 {base_valid:.6f}%低 {base_valid-val:.6f} 个百分点{extra}。该SiLU候选无冻结测试结果，不能与测试列横比。{link(f'runs/{n}_channels_seed0/status.json')}"+(f" {link('runs/w3_refine_channels_seed0/status.json','续训证据')}" if n=='w3' else ''),hw(n),'原v1权重、训练激活排名、对应宽度与selected_indices；残差/SSN切片和shape核验；CE微调20轮。若续训须记录追加预算，最后重做校准；验证选模后才冻结测试。','W4作折中备选' if n=='w4' else '仅在硬件容量约束强时考虑；准确率损失较大')
    direct=read('runs/a1_activation_seed0/summary.json')['initial_validation']['relu']['accuracy_pct']
    row('激活：SiLU直接换ReLU，不训练',f"验证 {base_valid:.6f}%→{direct:.6f}%，低 {base_valid-direct:.6f} 个百分点。{link('EXPERIMENT_LOG_2026-10-12.md','A1实验记录')}；非测试集",hw('original_relu')+'；12个SiLU表变0，按每表256B省3072B LUT分配','恢复模型结构时显式替换12个时间激活；state_dict不能证明激活类型；虽无需训练，现有结果不支持直接交付。','排除直接替换')
    af=acc(activ['silu']['fp32_official_test']);ar=acc(activ['relu']['fp32_official_test'])
    aqf=acc(activ['silu']['mse_ptq_official_test']);aqr=acc(activ['relu']['mse_ptq_official_test'])
    row('激活：SiLU→ReLU，并配对微调20轮',f"同预算测试FP32 {af:.6f}%→{ar:.6f}%，低 {af-ar:.6f} 个百分点；MSE PTQ {aqf:.6f}%→{aqr:.6f}%，低 {aqf-aqr:.6f}。{link(apaths['silu'],'SiLU对照')} / {link(apaths['relu'],'ReLU结果')}",hw('original_relu')+'；参数/MAC/权重行不变；删除12个SiLU LUT及对应查表请求','同一原始FP32权重、固定数据划分/种子/增强和20轮预算；CE lr0.001，SGD与余弦衰减；核对12个替换并重新校准。若移植到因果v2需独立重新实验。','可选：用小幅精度代价换查表简化')
    lines=['# QAT、剪枝、激活替换决策表','', '日期：2026-10-18。范围：因果化之前的 Speech Commands v1、12类、seed0 实验。下列准确率是历史文件复核，本次只重新运行结构统计，没有训练或复测测试集。不能外推成 v2 全因果模型的准确率。','',
      '所有差值单位为“百分点”。测试3081条，验证3093条。不同训练预算的比较已标明；单seed不能填写跨seed标准误。准确率出处为项目原始报告，文献作为方法依据，不把其他数据集的掉点套到本模型。','',
      '| 选项 | 准确率代价与出处 | 项目脚本硬件收益 | 重新训练／应用的前置条件 | 决策 |','|---|---|---|---|---|']
    lines += ['| '+' | '.join(r)+' |' for r in rows]
    lines += ['', '## 统计口径与证据','',
      '本次复用并扩展 [screen_hardware_candidates.py](../screen_hardware_candidates.py)，显式 causal=False，依据实际非因果图重新计算，而非套用近期全因果统计。输入1×1×40×101、单次整段推理。默认W8A8映射：SPAD 4lane、CIM 8输出×K64，Weight全局行16B。参数量由真实模型统计，MAC包含补零位置；访存按有效tap和RTL调度规则计算。',
      'Weight占用行是静态存储；动态权重行读是一次推理的读取请求，两者不能混称。总访存请求合计SPAD读写、Weight行读、参数运行/预取、LUT字节读，是不同端口请求数，不是字节数或周期。未计AXI/DMA、描述符读取、内部缓存/编程等流量。',
      '这是脚本解析统计，未运行RTL，没有实测速度/能耗结论，也不代表所有候选已被部署编译器支持。统计参数存储包括BN/SSN融合仿射记录；不能把训练参数个数直接乘1B当整数网络大小。SiLU LUT按每个块独立256B分配，实际共享与更大LUT须重新计数。',
      'PTQ和QAT准确率均来自软件浮点Q/DQ模拟，非ABI2位精确整数验证。QAT的4倍卷积权重载荷压缩是相对FP32量化本身的收益，同样适用于PTQ；两者相互比较没有额外压缩收益。',
      '每个模型完整逐层计数、映射限制与源文件哈希见 [hardware_costs.json](hardware_costs.json)；数值出处快照见 [accuracy_evidence.json](accuracy_evidence.json)。旧W2历史报告的MAC不沿用，以本次真实图统计为准。', '',
      '## 调研依据与迁移条件','',
      '- [Jacob等，CVPR 2018：整数推理与量化训练](https://arxiv.org/abs/1712.05877)：量化训练让模型适应低比特算术；论文实验架构/任务不同，不提供本项目必然掉点上限。',
      '- [Li等，ICLR 2017：Pruning Filters for Efficient ConvNets](https://arxiv.org/abs/1608.08710)：删除整组滤波器可形成更小的稠密网络。项目优先结构化通道剪枝；仅把权重置零而不改shape，在当前稠密映射下不会减少权重行/访存，未列作已验证候选。',
      '- [Ramachandran等：Searching for Activation Functions](https://arxiv.org/abs/1710.05941)：讨论Swish形式及其精度表现，不能推出ReLU无损；本表的替换代价取项目配对实验。',
      '- 面向当前v2全因果系统复做：先固定v2数据索引、全因果权重、整数格式及统计图；先做同源FP32/PTQ基线，再选择温和剪枝或ReLU微调，最后QAT补偿。剪枝/激活改完必须重新校准，不能复用不匹配的尺度；多seed完整完成后才计算均值与标准误。', '',
      '复现：激活项目环境后运行 `python -B research/bcresnet_setup/build_optimization_decision.py`。只统计和读报告，不启动训练。']
    (OUT/'DECISION_TABLE.md').write_text('\n'.join(lines)+'\n',encoding='utf-8')
    sources=[Path(__file__),HERE/'screen_hardware_candidates.py',HERE.parents[1]/'abi2/abi2_cim_dense_engine.sv',HERE.parents[1]/'abi2/abi2_nfu_engine.sv',HERE.parents[1]/'abi2/abi2_shared_postop.sv',HERE.parents[3]/'generated/abi2/kws_npu_abi2.py']
    (OUT/'hardware_costs.json').write_text(json.dumps(dict(scope='legacy v1 noncausal; analytical mapping, not RTL measured',sources={str(p):hashlib.sha256(p.read_bytes()).hexdigest() for p in sources},candidates=costs),indent=2),encoding='utf-8')
    (OUT/'accuracy_evidence.json').write_text(json.dumps(dict(source_sha256=evidence,frozen_results=f,baseline_fp32_test=baseline['fp32_official_test'],baseline_fp32_valid=baseline['fp32_validation'],decision_rows=rows),indent=2,ensure_ascii=False),encoding='utf-8')
    print(json.dumps({n:dict(params=c['trainable_params'],rows=c['weight_storage_rows_16B'],weight_reads=c['memory']['weight_row_read_requests'],requests=c['memory']['memory_port_requests'],mac=c['conv_mac'],lut=c['memory']['lut_byte_reads']) for n,c in costs.items()},indent=2))

if __name__=='__main__':main()
