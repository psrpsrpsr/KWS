# CAF1 / STR1 源码交付包 2026-10-26

用户要求打包当前最新版代码，并提供SoC改动、架构、验证问题及潜在问题说明。
本次新增根目录 `SOC_INTEGRATION_HANDOFF_20261026.md` 和可复用打包/校验脚本；
未修改生产RTL、模型、ROM、schema或已有release。

生产验收基线为`19504e26405e9d588c02cad6d681e98baaa9e78b`，
标签`kws-soc-str1-v0.5-r1-20261024`；后续文档提交不改变这些硬件验收结论。

交付路径：`output/delivery/kws_caf1_str1_soc_20261026.zip`。
完整导出打包时Git提交的受控文件，保留目录、历史文档/模型/release及8页PDF。
排除Git数据库、未跟踪旧草案、被忽略的实时构建目录和外部工具/数据集。
ZIP自身不纳入Git，以免形成递归或重复提交大体积历史归档。

ZIP根目录`PACKAGE_MANIFEST.json`记录实际源码提交及逐文件SHA-256；
ZIP旁的`.sha256`和`.verification.json`记录整体校验值和逐项校验结果。
这些是交付完整性检查，不是新硬件仿真；完整SoC展开仍保留失败状态。

复现命令（在包含本次打包工具和交接说明的干净Git提交中运行；使用新输出路径）：

```powershell
python tools/package_kws_source.py --output output/delivery/kws_caf1_str1_soc_20261026.zip --date 2026-10-26
python tools/package_kws_source.py --verify output/delivery/kws_caf1_str1_soc_20261026.zip
```

不覆盖已交付ZIP；重新生成须使用新文件名。打包时自动逐文件核对SHA、大小和ZIP条目集合。
解压后不需要Git即可运行校验模式。解压后的资产恢复与验证入口见根目录交接说明。
本次仅本地保存，不推送远端。

## 实际交付检查

ZIP固定提交`754c75a512b4016a5b3c1b93cc952b8e981b0d9f`：4530个受控文件，
另加根目录清单，共4531个ZIP条目。原始文件664633091 B，ZIP为552985020 B（527.37 MiB）。
SHA-256：`64f5c466723618eceb8c028dc9e2b4a9a1dfd9083ce232d2a6e5e1cb73d506c0`。

逐文件SHA/大小/CRC、ZIP条目集合、与完整Git树一致性检查通过；
正式RTL705/SIM804项及include目录均存在于包内，新交接说明10个文档链接均有效。
首次额外include检查把归一化后的仓库根目录`.`当作字面路径前缀，修正检查器后通过；ZIP无需修改。
详见[校验回执](../evidence/kws-source-delivery-20261026.json)。
本段及校验回执在生成ZIP之后追加提交，因此不在该已冻结ZIP内；代码、交接说明和打包工具均已随包交付。
