# KWS 静音模板微调与 RTL 落地交接 R2

日期：2026-11-22。R2重新组织交接目标和输入，不改写历史研究结论，不覆盖R1包。本次实际工作为任务书、文件打包与隔离校验；训练、RTL实现、EDA与物理能耗属于接手后的阶段，尚未执行。

## 目标与新增内容

主线是“模板加约半秒收尾”的具体软件微调与公平选型，再从软件策略推进到RTL可运行实现。模板是优先投入的主候选，需与同初始化、数据、优化预算和种子的冻结等策略比较，按质量/误触发/延迟约束选能效方案，而非预先宣布最优。

- [当前任务书](../../plans/kws_quiet_template_sw_to_rtl_20261122.md)：S0基线与训练准备、S1主候选微调、S2软件选型、H0状态/接口合同、H1 RTL实现、H2验证与能耗。历史“仅软件”描述已完成范围，不限制本次目标。
- [研究配置草案](../../../configs/kws_quiet_template_research_r1.json)：完整50低帧、必要对照、69部署边界、学习率建议与预算待定字段；明确不是已实现的可执行训练配置。
- 新增37项模型源和best.pth，checkpoint SHA为`8c7f4a5a7f47d2dd33bad4328209b4bdec7cdc9c83a526dc633c89b53af09613`；旧81边界QAT与当前69边界部署需显式适配，可微流式trainer尚待实现。
- 补入G1校准/导出证据与固定FE 960/3093/3081缓存，便于基线桥接；源训练PCM与新holdout仍需准备，旧Q20/CAF1模型不冒充VB31。
- 补入生产rtl/kws全56项、相关generated/schema/TB及filelist支持；生产SoC和独立PCM两条FE路径均列入后续计划。原V3归档46项PCM fixture按原SHA提取进新runtime_fixture子包，不带入无关大SoC树。

## 交付与实际校验

- ZIP：`output/delivery/kws-silence-handoff-r2-20261122.zip`，613224516 B，508成员（507个payload和根MANIFEST）。
- SHA-256：`0fa198921eb56c4639d351e84782d5a43c544165e75ec4e19e910dc4c7432600`。
- 新入口为包内`START_HERE.md`及[release说明](../../../releases/kws-silence-handoff-r2-20261122/README.md)，不把旧软件复现包的说明当作当前任务终点。
- 507个payload逐SHA和路径集合通过；新解压目录恢复created=9704、identical=1302，共11006条分卷记录。模型镜像仍为认证VB31 SHA。
- 从包内加载QAT模型通过：6380参数、14个因果卷积、BN/ReLU、输出8×12；只是加载/前向检查，优化器训练步为0。
- 核对固定FE缓存形状960/3093/3081×1×40×101及校准SHA；没有重新计算完整准确率。
- 包内29项R1/R2定向软件检查通过，耗时101.762秒；11个带入filelist的直接源依赖均存在。filelist闭包不是RTL编译、CDC或时序签核。
- 训练与RTL两项独立只读审稿通过，未发现阻断问题。睡眠仍保持模型锁，未来模型重装须按原拒绝/终止排空语义，不是任意热换窗口。
- 只用解压包的源和清单重建ZIP，SHA与交付包相同。验证日志、源选择及清单见新release的`validation.json`、`selection.json`和`payload_manifest.json`。

## 版本与恢复

旧R1交接ZIP、旧模型、原release和标签不改。本版文件按逐项manifest和原字节副本保存；生产RTL以采集源SHA为准，不继承历史报告作为新静音门控实现证据。新的README、任务书和配置均已进入包内；之后的验证回执在同版本release中外置，避免ZIP自身SHA循环引用。

外层ZIP按既有约定位于忽略目录`output/delivery/`，全部所需源、原分卷、任务书、打包器、原字节副本与清单受Git管理。可从相应Git版本重建到新路径：

```powershell
python -B scripts/package_kws_silence_sw_to_rtl_20261122.py build --output output/delivery/kws-silence-handoff-r2-20261122-rebuilt.zip
```

脚本校验全部冻结输入并拒绝覆盖已有ZIP。解压后使用同一脚本的`verify`及`restore`；原始源码/数据不同则拒绝恢复，不删除用户工作。本版不包含完整CPU/外设SoC、EDA安装、工艺库或完整新训练数据，不据此宣称已开箱完成微调或RTL落地。未推送远端。
