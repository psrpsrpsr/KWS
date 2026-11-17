# 静音门控软件公平对照 R2 归档

日期：2026-11-16。本版只保存软件实验；部署仍为V3 VB31/VP31、BN/ReLU 8/8/16/16、整数Hamming FE与ABI2 W8A8。没有微调、RTL修改或远端推送。

本版由21个独立校验分卷组成，共5521项资产，原始618789409 B，ZIP合计439151452 B；完整数量、分卷SHA与恢复数量见[index.json](index.json)。每卷的`asset_selection.json`、`assets_manifest.json`和`assets.zip`共同构成冻结记录，不得原地替换。

保存内容：

- `build/silence_gate_fair_r2_20261116/`全部研究输入、FE轨迹、正式与事后H51协议、逐例NN结果、验证123条中断及177条恢复、分析与图、测试、运行日志和源快照。弃用的721条原始增益构造也保留，未计入正式NN结论。
- 当前`build/kws_v3/model_r1/canonical/`与`build/kws_v3/compile_r2/image/`；认证镜像SHA为`855328fb6ecd5e43c7ed2d75d1f4e83b9f477aa84a031dbe6796af72f3b08f22`。
- R1选择的源音频及原始LICENSE/README，路径为`build/silence_gate_r1_20261111/data/selection_r1/`。源GSC v0.01按CC BY4.0许可，数据脚本记录本轮响度校准、噪声混合及拼接变换。

研究代码、报告、计划、版本记录及最终closure由同次Git提交保存。`stream_r1`调度和FE系数来自Git树。完整源库重新选样仍依赖原GSC目录；重放本版选样不要求该源库。

从项目根目录执行；在NebulaCore中先进入`targets/nc_a0_single_macro/`。推荐新检出目录；恢复会拒绝覆盖不同字节，不要清理已有用户工作：

```powershell
Get-ChildItem releases/kws-silence-gate-fair-r2-20261116 -Directory -Filter part-* | Sort-Object Name | ForEach-Object {
  python -B tools/kws_revision_archive.py verify --archive-dir $_.FullName
  python -B tools/kws_revision_archive.py restore --archive-dir $_.FullName
}
python -B -m unittest tools.test_kws_silence_fair tools.test_kws_silence_cost tools.test_kws_silence_fair_analysis -v
python -B tools/kws_silence_fair.py --manifest build/silence_gate_fair_r2_20261116/data_r2/test_manifest.json --split test --output build/kws_silence_fair_replay_new
```

原协议/输出目录不可覆盖，重放使用新输出目录。正式25路径矩阵与H51事后边界检查是两套独立结果，不可混成预注册实验。测试1000例重用200条B，不是1000段独立录音；也不是新的盲测集。理想边界结果不代表实际FE门控或部署准确率，逻辑数据量不等于物理SRAM能量。

详见[研究报告](../../docs/verification/kws_silence_gate_fair_r2_20261116/README.md)、[版本记录](../../docs/versioning/versions/kws-silence-gate-fair-r2-20261116.md)与[恢复重放回执](../../docs/versioning/evidence/kws-silence-gate-fair-r2-20261116/closure.json)。旧版本与tags未改动。
