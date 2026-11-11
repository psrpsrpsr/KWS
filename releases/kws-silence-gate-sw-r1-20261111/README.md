# KWS 静音门控软件研究 R1 证据

本目录是新的不可变证据归档，不是新模型或硬件版本。`index.json`列出各分卷、文件数、字节数和ZIP SHA；各分卷保存标准asset_selection、assets.zip、assets_manifest。

保存范围包括 `build/silence_gate_r1_20261111/` 的全部研究记录（含失败/弃用/早期pilot）、300条选择语音和4个背景源、原音频许可/出处、逐例特征及预测、模型和源码SHA、定向软件测试、当前V3 canonical/compile_r2镜像及原clean选择清单。旧部署模型字节不变。

在项目根目录，逐part运行 `python -B tools/kws_revision_archive.py verify --archive-dir <part>`，再将子命令改为`restore`恢复缺失文件。不同内容的已有文件会被拒绝覆盖。NebulaCore需先进入 `targets/nc_a0_single_macro/`。

`stream_r1`、FE系数与研究脚本由同一Git树提供；完整模型无需重新训练即可进行软件重放。研究只证明构造条件下的软件行为；没有硬件、电源门控、SRAM能耗或产品FAR结论。数据与方法限制见 [研究报告](../../docs/verification/kws_silence_gate_sw_r1_20261111/README.md)。

GSC v0.01选择数据的原CC BY4.0许可和README恢复于 `build/silence_gate_r1_20261111/data/selection_r1/`，音频变换由研究脚本记录。没有覆盖任何旧release或移动旧tag。
