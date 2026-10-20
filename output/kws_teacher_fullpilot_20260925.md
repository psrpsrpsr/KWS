# 新 teacher 全量训练试跑与独立审计

日期：2026-09-25。大节点：从24条训练冒烟推进到全部干净train/valid的实际训练，验证完整数据遍历、学习行为、checkpoint与部署迁移。

## 验收结果

**全量试跑通过，teacher尚未收敛或批准。没有进行test准确率评估。**

固定配方：随机初始化BCResNet-1（base_c=8，12类）、FP32 log-Mel、seed240925、CPU2线程、batch64、2个epoch、AdamW lr0.001/weight_decay0.0001、gradient clip5、既定train-only增强。没有加载旧teacher或旧QAT权重，没有根据test调参。

| 指标 | Epoch 1 | Epoch 2 |
|---|---:|---:|
| train样本 | 22056 | 22056 |
| optimizer step | 345 | 345 |
| 平均batch CE loss（未按末batch大小加权） | 2.14102 | 1.40596 |
| valid样本 | 3080 | 3080 |
| valid正确数 | 1216 | 2059 |
| valid准确率 | 39.48% | 66.85% |
| valid CE loss | 1.82000 | 1.11236 |
| train耗时（终端实测） | 342.1s | 79.2s |
| train+valid耗时（终端实测） | 379.9s | 83.0s |

整个run含初始化、两轮训练、重载/重放/部署检查共478.92s（约8分钟）。首轮和次轮耗时差异很大，缓存/首次读取可能影响耗时，但本轮没有做I/O归因profile，不能把单轮耗时直接当长期吞吐保证。

学习趋势是积极的：train和valid loss都下降，valid正确率提升27.37个百分点。但两轮明显不足以判断最终精度，不能用66.85%与旧污染测试集的97.56%作公平比较，也不能据此认定新方案较差。

## 独立检查了哪些内容

审计脚本：[audit_kws_teacher_pilot.py](../scripts/audit_kws_teacher_pilot.py)。

- 逐条核对read_audit中的index、label、有效PCM SHA与固定manifest一致。
- 每个epoch所有train index恰好一次，不只检查样本总数；每次valid也完整且无重复。
- 读取次数train44112、valid15400、test0。valid包含2次epoch评估，以及best重载、重放、部署迁移共3次额外全量评估。
- 所有valid confusion行和与该类实际样本数一致，对角和与correct一致。
- last/best实际tensor hash与report一致；best由valid选出，最终为epoch2。
- 105份optimizer参数状态的保存step均为690，匹配实际训练总步数。
- checkpoint重载重放的valid logits逐位一致。
- 部署迁移后全部3080条valid logits通过rtol1e-4/atol1e-5，最大绝对误差5.4836273193359375e-06。
- manifest/source/artifact SHA均匹配，当前报告`teacher_qualified=false`。

新增12项审计测试通过，覆盖：正常证据、样本重复替代缺失、test读取、valid增强、confusion错误、漏batch、漏epoch、文件漂移、checkpoint正常、伪造optimizer step、伪造权重、破坏best平分择早规则。
原有13项训练/算术测试与18项准备层测试也重跑通过。新版训练入口另做两次独立smoke，初始/最终/best state和history完全一致。

## 本轮修改

- 每轮保存本run的`last.pth`和`history.json`，避免只在训练结束后才有阶段记录；报告保存总耗时。
- 每100个batch输出进度，不改变数值计算或训练配方。
- 新增全量遍历/模型状态/优化器状态独立审计与故障注入测试。
- 没有修改生产RTL/UVM、外部训练源码、原始WAV或旧模型。没有Git提交/推送。

## 文件与复现

- [全量训练报告](../build/kws-teacher-fullpilot-20260925/report.json)
- [完整history](../build/kws-teacher-fullpilot-20260925/history.json)
- [全量试跑独立审计](../build/kws-teacher-pilot-audit-20260925-013256/report.json)
- [新版重复性与31项回归验收](../build/kws-clean-training-audit-20260925-013240/report.json)
- [best checkpoint](../build/kws-teacher-fullpilot-20260925/best.pth)
- [last checkpoint](../build/kws-teacher-fullpilot-20260925/last.pth)
- [部署候选checkpoint](../build/kws-teacher-fullpilot-20260925/deploy_candidate.pth)

manifest SHA：`e965110818eae43a97fcefb3fa687346c759021a9d77988b773483c0daab9698`。
所有checkpoint都是本轮来源可追溯的**短程训练候选**，不是已批准teacher。原训练入口仍不支持任意resume。

```powershell
E:/miniconda/python.exe -B scripts/train_kws_clean.py --manifest build/kws-clean-data-20260924-173015/manifest.json --manifest-sha256 e965110818eae43a97fcefb3fa687346c759021a9d77988b773483c0daab9698 --mode train --epochs 2 --batch-size 64
E:/miniconda/python.exe -B scripts/audit_kws_teacher_pilot.py build/kws-teacher-fullpilot-20260925
E:/miniconda/python.exe -B scripts/test_kws_teacher_pilot_audit.py
```

## 后续重点

下一阶段应将新teacher推进到较长训练和valid收敛，同时保持test封存：先实现仅接受这条干净来源链的续训/恢复门槛，再固定训练总轮数和学习率计划；不能无记录地改变配方或继续旧checkpoint。
机器实测有RTX3060 Laptop GPU（6GiB），但当前PyTorch为2.10.0+cpu，未安装或切换CUDA环境。本轮没有改动用户Python环境；若启用GPU，需要独立环境、来源记录和小规模一致性/稳定性验证，不能认为CPU的逐位复现承诺自动跨设备成立。

FE生产RTL仍未在本轮改动。G2原语RTL可随后推进，但不会把这次训练pilot当作固定模型参数/M/S已冻结的依据。
