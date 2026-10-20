"""Publish screening results and a training shortlist without launching training."""
import json
from pathlib import Path

OUT=Path(__file__).parent/'hardware_screening'


def main():
    data=json.loads((OUT/'candidate_costs.json').read_text())
    rows=data['candidates'];base=rows[0]
    shortlist=[dict(name='align8_down',priority=1,reason='weight rows -19.35%, memory port requests -14.04%; widths8,8,16,16',
                    training_scope='full causal GSCv2, independent seed0, same budget; not old v1 pruned checkpoint',
                    blockers=['causal pad lowering not supported by ABI2']),
               dict(name='bn_all',priority=2,reason='parameter SRAM27200B to15424B (-43.29%), conv weights unchanged; access -0.081%',
                    training_scope='isolated BN vs SSN comparison, no channel changes',
                    blockers=['causal pad lowering','exporter spatial BN handling']),
               dict(name='align8_s3_down',priority='fallback',reason='less aggressive width change; fewer weight rows, -6.66% requests',
                    training_scope='only if full width reduction loses unacceptable accuracy',
                    blockers=['causal pad lowering'])]
    (OUT/'training_shortlist.json').write_text(json.dumps(dict(training_started=False,shortlist=shortlist,
        rejected_group_reason='all tested group-to-CIM optimistic lowerings cost more requests; general grouped ABI/lowering/repacking absent'),indent=2),encoding='utf-8')
    lines=['# 全因果 BC-ResNet-1 硬件结构筛选（2026-10-18）','',
           '**19个候选均已构造和统计，未启动训练。数字是基于RTL调度的解析估算，不是RTL仿真或硬件实测。**','',
           '## 硬件口径','',
           '- NFU/SPAD为4 lane，Macro-CIM为8输出×64输入位置。原stage通道8,12,16,20已经对齐4 lane；align4为无改动对照。align8是Macro输出组对齐及剪通道，收益不能全归因于对齐。分类输出固定12类，不能擅自改16类。',
           '- Weight SRAM为4 bank×512行×4byte，同索引读出128bit即16byte。weight rows指占用的16byte全局行；另列动态weight row读取请求，两者不能混用。dense权重16byte对齐，depthwise4byte对齐。',
           '- 每次存储访问指成功请求事务，不含停顿周期。SPAD另统计实际bank-word读写次数，逻辑A8入口映射到32bit物理word。PARAM按128bit记录，LUT按byte接口。总数仅为跨端口请求数之和，不能当字节数、周期数或能耗。',
           '- 一次batch1、40×101特征、W8A8图，所有stage保留2,2,4,4块与四个transition投影；相邻stage通道相同仍保留投影/下采样。卷积MAC计入补零位置，访问数跳过补零位置。',
           '- 计入卷积、池化、残差、SiLU LUT、post-op及一次参数preflight。未计AXI模型装载/输入DMA/输出DMA、描述符读取、内部DW缓存访问、CIM内部编程存储和额外tensor copy；这些排除项不能被当作0开销。','',
           '## 全部候选','',
           '|方案|参数量|权重行(16B)|动态权重行读|存储端口请求总数|相对基线|参数存储byte|描述符|额外容量/映射问题|',
           '|---|---:|---:|---:|---:|---:|---:|---:|---|']
    for r in rows:
        m=r['memory'];pct=100*(m['memory_port_requests']/base['memory']['memory_port_requests']-1)
        problem='; '.join(r['mapping_errors']) or '—'
        lines.append(f'|{r["config"]["name"]}|{r["trainable_params"]:,}|{r["weight_storage_rows_16B"]}|{m["weight_row_read_requests"]}|{m["memory_port_requests"]:,}|{pct:+.3f}%|{r["parameter_allocated_bytes"]:,}|{r["descriptor_count"]}|{problem}|')
    lines += ['', '## 值得训练的方案','',
              '1. **优先：align8_down（8,8,16,16）**。参数9232→7660，权重429→346行，估算请求907938→780468。Macro输出有效槽占比90.60%→近100%（12类FC仍有4个空槽）。这同时是剪通道实验，不保证精度保持，不能继承旧v1/W1精度。',
              '2. **第二：bn_all**。参数9232→7760，归一化参数记录少736条，参数SRAM27200→15424byte（省11776byte）。卷积权重和SPAD/LUT/执行期PARAM读取不变，访问总数只因preflight少736次而减少0.081%；价值主要在参数存储，不承诺明显加速。BN均使用冻结推理统计，可沿用现有普通AFFINE profile，但旧exporter写死SSN需要适配。',
              '3. **备选：align8_s3_down（8,12,16,16）**。如果完整缩通道精度不足，再保留stage1的12通道，仅缩stage3。',
              '4. **暂不训练group候选**。每组2/4通道逐组映射到Macro，计入组内padding，但乐观地假设输入输出已免费重排。即使不计重排，所有候选访问数仍上升；不少还超96描述符、8KiB权重或K64限制。这个结论只针对该硬件/该降低方案，不代表分组卷积普遍无效。',
              '5. **排除align8_up**。虽然更充分占用Macro输出槽，但权重8272>8192byte，F1每bank606>512入口，访问量也增加。','',
              '## 部署边界与统计公式','',
              '**所有全因果候选都尚不能由当前ABI2直接部署**：ABI pad枚举仅VALID/SAME_ZERO/VALID_H_SAME_W，缺少causal。这里保留因果模型的真实索引，假设增加causal寻址后沿用引擎调度进行比较，没有修改RTL或宣称仿真通过。grouped还需要图降低和group-major重排，现有descriptor没有groups或任意通道步长。',
              '- dense SPAD读：有效空间tap数×Cin×ceil(Cout/8)，与现有dense TB expected_spad_reads规则一致；每次只启用一个bank/lane。',
              '- DW SPAD读：有效tap数×ceil(C/4)，每次处理最多4通道。权重按覆盖的16byte物理行预载一次，之后内部缓存重复使用，不按MAC数重复计Weight SRAM读取。',
              '- dense权重读取：每8输出组分别计算覆盖行，因组边界可能跨行，不能直接用总权重byte/16代替动态读取。',
              '- SPAD写：输出位置×ceil(Cout/4)，另计有效bank数。pool/RESADD按实际归约高度和2/3分支读取。',
              '- 参数按compiler的OP_HEADER index mod4=3对齐，含头、body、padding。SSN每通道5条，BN每通道1条；preflight每有效头/body读一次。post-op按输出有效lane逐条读参数，SSN换BN不自动减少执行期读取。RESADD预载2/3个branch scale一次，SiLU预载LUT_META一次。','',
              '## 证据与复现','',
              '`candidate_costs.json`保留逐descriptor账本、内存分项、约束和源文件SHA；CSV便于查看。`screen_hardware_candidates.py`复用现有model_stats/ABI定义，并补充RTL规则统计；不是已有编译器支持了新图。',
              '已通过5项单元检查：bank边界KAT、因果补零跳过计数、原模型6804权重/6864对齐byte/69描述符、BN记录减少736及执行期读取不变、等宽stage投影与容量拒绝；并验证重新构造的baseline严格加载原模型后输出完全相同。未运行新RTL仿真。','',
              '在当前rtl/v1目录激活环境后运行：','',
              '```powershell','. E:/bcresnet_runtime/activate_bcresnet.ps1',
              '& E:/bcresnet_runtime/.venv/Scripts/python.exe -B research/bcresnet_setup/screen_hardware_candidates.py',
              '& E:/bcresnet_runtime/.venv/Scripts/python.exe -B research/bcresnet_setup/test_hardware_screening.py',
              '& E:/bcresnet_runtime/.venv/Scripts/python.exe -B research/bcresnet_setup/write_hardware_screening_report.py','```','']
    (OUT/'REPORT.md').write_text('\n'.join(lines),encoding='utf-8')
    print(str(OUT/'REPORT.md'))


if __name__=='__main__':main()
