# R4 首词专项训练与预算对照的复现

源版本为 `a68a924a950fb98d88a2d71e597dab0bf4ec77a7`。本轮从 R3 全网学习模板种子 97 的已导出整数镜像及其模板继续，镜像 SHA-256 为 `f4f0cd809ee32f6b6f2aa7b3df6014868d85c48c3c2d28a21e02a705574abc50`。VQ01 只作参照和训练时限的教师。候选均为软件身份。

在独立检出的项目根目录，先按 [R3 恢复说明](kws-quiet-frames-r3-20261124.md) 恢复 G1、VQ01、R2 及 R3 依赖，其中包括 R3 两个运行源文件的原始换行。然后运行以下命令。

```powershell
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-quiet-onset-r4-20261124/data
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-quiet-onset-r4-20261124/experiment
python -B scripts/research/analyze_kws_r4_first_losses.py --output build/kws_r4_replayed_cases.json
python -B scripts/research/prepare_kws_quiet_r4_data.py --audit-only
```

逐臂训练入口为 `scripts/research/train_kws_quiet_r4.py`。传入 `--objective rank` 或 `frame`、`--seed 31` 或 `97` 和新的 `--output` 路径，默认运行 720 步并保存三个检查点。`build/kws_quiet_r4_training_20261124/run.py` 记录此次实际并行调度。运行源数据生成和独立来源审计需要 Speech Commands v0.01 以及 G1、静音实验历史索引。

`scripts/research/evaluate_kws_quiet_r4.py dev --name NAME` 对指定候选或基线执行开发回放。用 `--output` 指向新的评估目录以保留已有证据。在所有开发回放完成后，对同一目录执行 `lock` 和 `blind`。锁绑定模型、模板、评分器、协议和分区的哈希。盲测记录包括全部 A8 分数、输出有效位、逐例指标、按说话人配对的估计区间及共同命中样本的延迟。

复验本轮补充对照时，把已恢复的 `build/kws_quiet_r4_eval_20261124/secondary_dev_nomination.json` 复制到新评估目录再锁定。该记录在盲测前由开发分数选出原式种子 31 的 720 步，主候选始终为专项种子 97 的 720 步。两组结果归档合计 5,817 项，逐项 SHA 校验并在空目录恢复。[结果报告](../../verification/kws_quiet_r4_20261124/README.md)
