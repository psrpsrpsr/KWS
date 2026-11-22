# KWS 静音门控软件研究交接包 R1

日期：2026-11-22。仅组织既有研究交付与隔离恢复检查，产品模型仍为VB31/VP31。没有训练、全量矩阵重跑、RTL修改或远端发布。

## 交付与范围

- 单个ZIP：`output/delivery/kws-silence-handoff-r1-20261122.zip`，530235172 B，322项ZIP成员（321项payload加根MANIFEST）。
- SHA-256：`dda9cc695cc2bb1f2f47b3ced8268c203cd80bd9543451b3b191b7765de03204`。
- [交接摘要与入口](../../../releases/kws-silence-handoff-r1-20261122/README.md)；[冻结逐项清单](../../../releases/kws-silence-handoff-r1-20261122/payload_manifest.json)；[校验回执](../../../releases/kws-silence-handoff-r1-20261122/validation.json)。
- 范围包括R1/R2核心代码与5个测试模块、本地导入闭包、FE动态包与14项系数、ABI schema/生成绑定、四份只读成本RTL及配置、stream_r1全93项、九页Word及原始报告/证据，两轮原release共26卷。
- 模型/输入/预测/失败与弃用记录从包内原分卷恢复；保留音频原许可和变换记录。不纳入完整GSC、原3081条验收全部输入、9月不同teacher模型的静音增强训练、未跟踪VAD/和其他用户在研改动。
- 采集时源基线为`cb9c492bba89f4149822c21d286062c1ead2ee7b`；研究/总结锚点分别为`ea8c582`与`1c610ac`。并行编辑中的架构文档使用独立`frozen_reference`历史拷贝，SHA与`git show 1c610ac:<path>`一致，原文件未触碰。每项实际字节由清单绑定。

## 实际检查

- 创建前核对成本账本全部7项源SHA，未改变研究的模型、schedule、Macro和成本依据。
- 外层ZIP路径集合、CRC及321个payload大小/SHA通过；解压到全新目录后再次验证全部SHA。
- 只用解压内容，校验并恢复R1五卷与R2二十一卷，created=8763、identical=767（两轮重叠数据），总9530项分卷记录。模型镜像SHA仍为`855328fb6ecd5e43c7ed2d75d1f4e83b9f477aa84a031dbe6796af72f3b08f22`。
- 从解压目录运行R1执行器/门控与R2公平/成本/分析测试，29项通过，耗时83.174s。这是软件定向回归，不是重跑全部1000case或新增硬件实验。
- 解压目录中的打包脚本可独立重建ZIP，SHA与原包相同；不会依赖原工作区中未携带的代码。
- 另外复核Git文本规范化，发现12项历史文本的工作区原字节与Git换行不同。仅在新交接release中补存这些原字节副本，旧release不改；隔离重建助手用副本还原源身份，避免新Git检出后因换行产生SHA漂移。
- 独立只读范围审计确认核心依赖、动态FE、schema、四份RTL、93项fixture、26卷及排除范围完整，摘要无无损部署或物理节能夸大。
- 测试及恢复日志保存于本版release；构建和完整解压过程保留于`build/kws_silence_handoff_r1_20261122/`，没有清理旧版本、标签或用户文件。

## 保存与重建

外层ZIP与其SHA回执位于仓库既有忽略目录`output/delivery/`，避免把已受控的两轮大分卷重复提交为超大单文件。所有构建所需源文件、原分卷、选择清单和新说明均受Git管理。原release保持原字节；本版是新的交接版本。

```powershell
python -B scripts/rebuild_kws_silence_handoff_20261122.py --output output/delivery/kws-silence-handoff-r1-20261122-rebuilt.zip
```

Git重建助手先验证全部冻结输入并复制到新隔离目录，拒绝覆盖已有目录或ZIP；旧原始元数据仅从本版原字节副本读取，不覆盖工作区。解压后的包已含正确字节，进入根目录使用`package_kws_silence_handoff_20261122.py`的`verify`及`restore`子命令即可。恢复拒绝覆盖不同字节。详见包内README。新release元数据在Git中保持原字节，以免换行规范化破坏SHA绑定。
