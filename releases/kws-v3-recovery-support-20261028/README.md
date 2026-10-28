# V3 独立恢复补充：旧工具回归的输入资产

不改变V3 RTL、模型或已有归档。保存3个早期stream schedule/ROM，供
`tools.test_kws_stream_causal`和`scripts.test_kws_runner_lifecycle`的旧配置回归读取。
首次独立恢复时未带这3项，73项测试中的7项因找不到文件报错；失败记录保留在
`docs/versioning/evidence/kws-v3-20261028/recovery_attempt1*`。

在已恢复G1及V3八个分卷之后追加：

```powershell
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-v3-recovery-support-20261028
python -B scripts/check_kws_v3.py --out build/kws_v3/new_checks --gcc gcc
```

`new_checks`必须是新目录。此补充只用于历史工具测试，生产默认仍为VB31/N32M4。
与V3 RTL fixture的功能复跑、准确率测试输入分开，不将这些旧模型资产装入V3产品。
