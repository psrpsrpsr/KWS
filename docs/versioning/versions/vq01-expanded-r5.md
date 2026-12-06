# GSC 扩充训练与十命令首报

父研究提交 cf42ec7。实际权重继承配对微调 +60 步整数镜像 179f98fa0afaca2b480b3b8692ca6a38e3713dc54ad3cabd2b1a4b0a160ffa18。训练使用固定 FE 输出、部署量化约束和可学习静音模板；每步八条目标、一条普通词表外录音。门控阈值、十帧延迟确认门限与重新允许上报条件沿用 R4。独立流式验收采用此前未用的录音；本轮专门保留最后一个录音后至少 1.05 秒，其他历史版本仍按其原先的 0.75 秒构造参数复验。

恢复 R4 及其依赖、GSC v0.02 原语料后，从干净目录运行：

```powershell
$script = 'scripts/research/expanded_firstword.py'
python -B $script expand
python -B $script dataset
python -B $script train
foreach ($step in 100,300,600) { python -B $script dev $step }
python -B scripts/research/context_expanded_firstword.py
python -B $script lock
$step = (Get-Content -Raw docs/verification/vq01_expanded_r5/lock.json | ConvertFrom-Json).step
python -B $script holdout parent
python -B $script holdout $step
python -B scripts/research/report_expanded_firstword.py finite
python -B scripts/research/report_expanded_firstword.py report
```

资产归档包含训练特征、全部导出检查点、新会话验证特征与单段测试输出。WAV 来源为 Speech Commands v0.02（Pete Warden 及贡献者，CC BY 4.0），添加确定性增益和合成背景。已有归档时可跳过前三步与 finite。[实验报告](../../verification/vq01_expanded_r5/README.md) · [公开市场指标](../../verification/vq01_expanded_r5/benchmarks.md)。

独立集候选为 338/400，父模型 331/400；未达到 85%。单段整数候选为 2918/3081。六项原有确认器单元测试通过。资产归档 SHA-256 为 `d781623c26452435b8c168e1b5c58d7d5e22720a64c30d69b2d966b475b91ec4`。220 步补充分支在看到 100 步开发分数后、独立集开封前加入，重点监督历史训练折首次报错的窗口。
