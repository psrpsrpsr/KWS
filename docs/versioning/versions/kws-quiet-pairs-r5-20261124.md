# R5 全网与学习模板配对实验的复验

源基线提交为 `36d0e499abd9e59cdf521b565fc6effb11e9c7f6`。VQ01 镜像 SHA-256 为 `c81c8decb9983364ef1d70c817dc068f4fe4d989061c252073ec94c8e5407cb7`，R3 训练起点为 `f4f0cd809ee32f6b6f2aa7b3df6014868d85c48c3c2d28a21e02a705574abc50`。本轮新增的数据属于 Speech Commands v0.02，新录音排除 v0.01 的说话人。原始 tar.gz 的 SHA-256 为 `af14739ee7dc311471de98f5f9d2c9191b18aedfe957f4a6ff791c709868ff58`。

在独立检出目录，先按 [R3 恢复步骤](kws-quiet-frames-r3-20261124.md) 恢复基线、官方单段缓存、训练校准锚点及评分器的原始字节。若要从原始公开录音重新选择数据，再按 [R4 恢复步骤](kws-quiet-onset-r4-20261124.md) 恢复用于历史排除的资料。恢复本轮已冻结的会话、模型和逐帧分数使用以下命令。

```powershell
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-quiet-pairs-r5-20261124/experiment
python -B releases/kws-quiet-pairs-r5-20261124/folds.py restore
```

在 `build/kws_quiet_r5_data_20261124` 中，三个 NPZ 对应真实 PCM、整数特征、标签和时间信息。清单绑定每折的 SHA。原语料的许可、背景来源和 README 保存在 `build/kws_quiet_r5_source_notice_20261124`。

诊断主候选和同步数对照分别为 `paired_s97_240`、`unpaired_s97_240`，镜像 SHA-256 分别为 `2af8e6b3a68503c986d394ccd96b90ad9bed829e12905c9b4940a2ffe9789150`、`6d58614cf9654841a084230d9d14363d71b43699c6d5bd31baa2cf0407732b2b`。两者在独立盲测 705 次实际 B 唤醒中首词正确各 501、522 次；在 1,000 个目标窗内分别漏检 152、157 个；38,663 个有效 OOV 主体帧中分别有 2,836、2,202 个误词帧。官方有限基准正确数为 2,909、2,913，分母 3,081。

`experiment/assets.zip` 含 3,913 个文件，SHA-256 为 `fd41c8cf41d57e053bf28d1484ea3c3e822e95b0b95c6325204e3967a48421b8`。已逐项校验归档与工作区字节，并恢复到新的隔离目录。训练、开发、留出三个 NPZ 共五个分卷也已完成隔离恢复及整体摘要校验。过程保留 Windows 进程池首次启动的管道失败记录；随后用同一锁定清单重跑完成。8 个整数检查点在冷启动与恢复路径上共核对 14,400 个整数分数；四个锁定镜像另外在盲测首个真实恢复点各复算 768 个分数，全部逐值相符。R3–R5 专项单元测试 7 项通过。

重新训练的入口为 `scripts/research/train_kws_quiet_r5.py`，传入 `--arm paired` 或 `unpaired`、`--seed 31` 或 `97` 和新的 `--output` 目录。`scripts/research/evaluate_kws_quiet_r5.py` 依次执行每个输入模型的 dev 回放，再执行 lock 和 blind。原始逐例翻转及其分母见 `build/kws_quiet_r5_eval_20261124/blind/paired.json`；同一批官方有限录音的四模型对照见 `build/kws_quiet_r5_finite_20261124/comparison.json`。完整条件见[实验报告](../../verification/kws_quiet_r5_20261124/README.md)与[协议](../../verification/kws_quiet_r5_20261124/protocol.md)。
