# VQ01 三帧门限细扫的复现

三帧/30 是本次偏重减少误报的候选，三帧/27 是偏重召回的候选。新集全负曝光 33.96 分钟，两者误动作分别为 7 次和 11 次。按分钟折算，30 和 27 的新集误动作率均超过其相应开发预算在同等时长下的比例。26 在新集按时正确 305/500，首错 2 次，负集误动作 11 次。该批构造录音不能证明自然环境的每日指标。

两套数据的 29 个门限均通过原有三帧标量事件实现的计分复核；另外，在真实模板恢复点连续 75 帧、900 个整数分数与独立打包推理逐值相符。版本归档 14 项逐 SHA 通过。ZIP SHA-256 为 `d202aad269f5914cff738f857a4e0a74bc89f5ccb5bfff10a7adbf03c84e03fc`。

父版本为本地研究分支 `codex/kws-quiet-events-r1` 的 `3879ef3`。使用 Python 3.13 和 NumPy 2.4.2。先按父版本恢复事件回放归档。以下步骤读取开发分数选点，随后验证新录音。新分数、时间戳、标签、PCM/FE 和选样依据位于本轮版本包。开发原始分数由父版本包提供。

```powershell
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-quiet-events-r1-20261129
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-vq01-three-sweep
python -B scripts/research/sweep_vq01_three.py dev
python -B scripts/research/sweep_vq01_three.py validate
python -B scripts/research/report_vq01_three.py
```

如从原始 WAV 重建，在独立检出中恢复 R5 实验、旧分区清单、VQ01 镜像和原始 GSC v0.02 tar.gz，再使用 `python -B scripts/research/sweep_vq01_three.py data`。本步骤使用固定软件模型推理。原始 GSC v0.02 的作者为 Pete Warden 和贡献者，按 CC BY 4.0 授权；样本经过增益调整、背景混合和连续拼接，噪声源沿用上一轮固定合成背景。原始语料署名、许可和来源说明随版本归档。[完整结果](../../verification/kws_vq01_three_sweep/README.md)
