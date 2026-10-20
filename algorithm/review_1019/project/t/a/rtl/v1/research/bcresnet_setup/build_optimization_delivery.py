"""Assemble the first delivery item from existing, scoped experiment evidence."""
from pathlib import Path
import json

HERE=Path(__file__).parent
OUT=HERE/'optimization_decision'

def main():
    table=(OUT/'DECISION_TABLE.md').read_text(encoding='utf-8').split('\n',2)[2]
    intro='''# 网络优化和量化结果

交付日期：2026-10-19。

本项交付围绕量化感知训练（QAT）、结构化通道剪枝、激活函数替换，给出一张方案决策表。每个选项对应三类证据：准确率代价及出处、项目统计脚本计算的硬件收益、重新训练或应用所需的前置条件。表中另列建议，方便选择后续实验。

阅读顺序：先看下方决策表，再查统计口径和原始报告。汇报可使用[可视化总览](DECISION_OVERVIEW.png)或[PDF图](DECISION_OVERVIEW.pdf)。统计明细为[hardware_costs.json](hardware_costs.json)，准确率证据及来源哈希为[accuracy_evidence.json](accuracy_evidence.json)。

本项采用已有v1非因果实验支撑调研。当前v2全因果结果单列在附录，不用它们替代尚未在v2上做过的QAT或ReLU实验。表中“代价”均相对于明确列出的基线，不能将不同模型、预算或验证/测试结果直接相减。

## 方案决策表

'''
    appendix='''

## 当前建议

1. 优先考虑W1温和通道剪枝：有权重行和访存收益，已有测试准确率证据；正式迁移时仍需在目标数据和结构上独立验证。
2. 若需要简化激活硬件，考虑ReLU替换后微调；直接替换的验证准确率损失过大。
3. 固定网络结构与量化规则后，若PTQ精度不足，再用QAT恢复精度。同图QAT不额外降低权重行或访存量。

## 附录：已完成的v2全因果结果

本附录用于说明当前项目已有量化结果，不改变上表v1实验的适用范围。

| 结果 | 准确率 | 范围与出处 |
|---|---:|---|
| 全因果FP32 seed0 | 96.237219% | 官方测试4706/4890；[整数结果报告](../exports/v2_full_integer_seed0/RESULTS.md) |
| 全因果MSE W8A8 PTQ模拟 seed0 | 96.278119% | 官方测试4708/4890；同一报告，浮点Q/DQ模拟 |
| 全因果导出整数参考网络 seed0 | 96.237219% | 官方测试4706/4890；同一报告，独立软件整数核心，LogMel前端浮点；非ABI2部署镜像 |
'''
    p=Path('E:/bcresnet_runtime/runs/gscv2_causal_full_multiseed/summary.json')
    summary=json.loads(p.read_text(encoding='utf-8'))
    assert summary['state']=='complete' and len(summary['results'])==3
    appendix+=f"| 全因果FP32三种子均值±标准误 | {summary['mean_accuracy_pct']:.6f}% ± {summary['standard_error_pp']:.6f} 个百分点 | n=3，各200轮；此统计不适用于单seed量化结果 |\n"
    appendix+='''
三种子来源：[RESULTS.md](E:/bcresnet_runtime/runs/gscv2_causal_full_multiseed/RESULTS.md)。seed0/1/2的测试准确率分别为96.237219%、96.441718%、96.094070%，均以验证集选择best权重。

## 交付文件与复现

| 文件 | 用途 |
|---|---|
| 本报告 `网络优化和量化结果.md` | 正式阅读入口，包含决策表、出处、前置条件及范围 |
| `DECISION_OVERVIEW.png` / `.pdf` / `.svg` | 汇报图，源数据与决策表一致 |
| `hardware_costs.json` | 各候选逐层结构计数、映射限制和统计源文件哈希 |
| `accuracy_evidence.json` | 准确率数据出处、哈希和决策行内容 |
| `../build_optimization_decision.py` | 重算非因果候选硬件统计并生成决策表 |
| `../screen_hardware_candidates.py` | 项目结构与硬件调度统计逻辑 |
| `../visualize_optimization_decision.py` | 按证据生成图表 |
| `../build_optimization_delivery.py` | 组装正式报告 |

在已激活的项目环境中，依次运行上述三个生成脚本（决策表、可视化、正式报告）即可更新交付内容；不会自动训练。源实验权重与完整日志保留在各原始run目录，报告链接用于追溯；异机交付时需一并携带相关证据文件，E盘绝对路径不会自动迁移。

本次整理未新增训练或准确率测试。此交付项是调研决策与已有结果报告；整数网络文件本身另见原始导出目录。
'''
    target=OUT/'网络优化和量化结果.md'
    target.write_text(intro+table+appendix,encoding='utf-8')
    print(target)

if __name__=='__main__':main()
