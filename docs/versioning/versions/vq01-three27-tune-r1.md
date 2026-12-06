# 三帧/27 首轮模型微调的复现

父版本 `3031441`。VQ01 的三帧/27 作为固定对照；软件权重和恢复模板的研究候选另行导出。模型从未用新测试段训练。先恢复父版本、R5 训练数据、VQ01 及原固定校准与测试缓存。本轮归档恢复两个检查点、新测试折与官方单段评估。

```powershell
python -B tools/kws_revision_archive.py restore --archive-dir releases/vq01-three27-tune-r1
python -B scripts/research/finetune_vq01_three27.py dev
python -B scripts/research/finetune_vq01_three27.py test
python -B scripts/research/summarize_vq01_three27_tune.py
```

若从头重建，在独立检出恢复父版本依赖和原版 Speech Commands v0.02 压缩包后，先运行同入口 `train` 与 `data`，再做 `dev` 和 `test`。训练只读训练折及 calibration 单段锚点。原始公开语音由 Pete Warden 及贡献者提供，CC BY 4.0，实施音量处理、拼接和合成稳态背景混合。[选型及计分协议](../../verification/vq01_three27_tune_r1/protocol.md) · [实验结果](../../verification/vq01_three27_tune_r1/README.md)
