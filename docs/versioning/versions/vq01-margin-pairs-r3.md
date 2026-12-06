# 低分差漏报与词表外录音配对续训

父提交为 `74efea5`，父模型为 R2 偏召回 360 步，整数镜像 SHA-256 为 `7043bf168ab5b379effac58b2e01c5973e3f19a0ca56adb3f7aba148828f51b0`。恢复父版本依赖后执行以下命令。训练读取 R5 训练折，验证集构建需要原版 Speech Commands v0.02。新留出集归档包含特征与清单。

```powershell
python -B scripts/research/train_vq01_margin_pairs.py mine
python -B scripts/research/train_vq01_margin_pairs.py data
python -B scripts/research/train_vq01_margin_pairs.py train
foreach ($step in 60,150,300) { python -B scripts/research/train_vq01_margin_pairs.py dev $step }
python -B scripts/research/train_vq01_margin_pairs.py lock
$step = (Get-Content -Raw docs/verification/vq01_margin_pairs_r3/lock.json | ConvertFrom-Json).step
python -B scripts/research/train_vq01_margin_pairs.py holdout parent
python -B scripts/research/train_vq01_margin_pairs.py holdout $step
python -B scripts/research/report_vq01_margin_pairs.py
```

训练使用全网参数和可学习的静音模板。先用父模型定位每条漏报正确类别的最佳三帧，并为其匹配会产生同一关键词分数的词表外片段。损失分别提升正例三帧最小分差、压低负例分差，并直接约束正负例分差之差；每步回放一个原本正确的目标并加入单段校准监督。按追加 60、150、300 步保存。以历次开发折固定阈值比较，按词表外误报超额、按时首次正确数、首错数、词表外误报数和步数依次选点。归档恢复可跳过前三步。

验证录音来自 Pete Warden 等贡献者的 Speech Commands（CC BY 4.0），经过音量调整和合成稳态背景混音。记录包含独立目标词与词表外录音。范围为纯软件整数模型。[结果](../../verification/vq01_margin_pairs_r3/README.md)。

开发集锁定追加 60 步。独立录音挽回 3 条低分差漏报，损失 5 条原正确命令，词表外新增 1 段误报、消除 4 段误报。候选不足以作为提高首次认对率的替代版本。归档 SHA-256 为 `5f7fcf7363dcbe2ecf67182d32732f333e238cb8c58d28cdd8dc8d00c26c68ac`，1,428 项资产哈希与工作区一致，三项事件读出单元测试通过。
