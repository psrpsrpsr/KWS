# STR1 1.1 SoC 联合实现与验收归档

本目录为新版本归档；旧 release、标签及失败记录保持不变。
本轮生产实现提交：`e13d979fc9edd186c94fc5ed4ecc3e8e22a41b3b`。
完整交付定位标签：`kws-soc-str1-v0.5-20261024`。

8个互斥子包共14492个资产，原始524558896 B，ZIP合计121169484 B。
逐包大小及SHA见 `parts.json`；逐文件路径、原字节SHA见各包的 `assets_manifest.json`。
必须恢复全部8包，不能仅恢复最后通过的一次运行。

包含原始SoC快照、当天成功/失败/手动停止的源码与fixture、命令和报告、
模块/系统/驱动回归、PDF事实与渲染检查、RAM账本和本轮验收汇总。
不保存XSim工作库、波形或可执行程序；这些可由保留的源码和命令重新建立。
之前快照中已经被报告哈希引用的Python缓存原字节继续保留，不将其用于执行。

本轮7个模块top、7个SoC子系统场景通过。全SoC硬件源编译完成，但完整展开
受XSim 2021.1处理原fpnew_pkg的兼容问题阻断，最后报告仍为failed；
归档恢复成功不会把这项失败改成通过。SIM全表未运行，未执行CPU固件或物理签核。

请在独立检出目录恢复，以免覆盖其它迭代的build资料：

```powershell
git worktree add --detach ../kws-v05-recovery kws-soc-str1-v0.5-20261024
Set-Location ../kws-v05-recovery
Get-ChildItem releases/kws-soc-str1-v0.5-20261024/part-* -Directory | ForEach-Object {
    python -B tools/kws_revision_archive.py restore --archive-dir $_.FullName
    python -B tools/kws_revision_archive.py verify --archive-dir $_.FullName --check-worktree
}
```

完整自动恢复检查入口为
`docs/versioning/evidence/kws-soc-str1-v0.5-20261024/verify_recovery.py`。
它检查报告冻结内容、当前源码身份、schema/清单生成一致性，并运行C主机mock，
不重新运行EDA，也不代表CPU启动。C检查需本机GCC；仿真需另有兼容工具。

PDF在Git中的 `output/pdf/kws_str1_soc_architecture.pdf`，8页，SHA256：
`5702cc15ceca90ec4aea426a11fc3c6861d1899f8d0b0e10cf684f765140f549`。
实际验收与后续边界见 `docs/versioning/versions/kws-soc-str1-v0.5-20261024.md`。
