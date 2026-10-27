# V3 G0/G1 模型中间归档

使用 `tools/kws_revision_archive.py verify --archive-dir releases/kws-v3-model-g1-20261028` 校验。
使用相同命令的 `restore` 子命令将缺失资产恢复到 `build/`；不同内容的现有文件会被拒绝覆盖。
这是 G0/G1 数值验收资产，不能代替随后 RTL/SoC 验收。

原始模型包直接受 Git 跟踪。原固定 FE cache 的恢复沿用
`releases/kws-causal-fixed-fe-v0.2-20261020/README.md`；本归档保存对应索引和 cache 身份。
