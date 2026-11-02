# V3 全 SoC CPU 联调 R1 证据

本目录是新建的数字功能验收归档；历史 release 不变。
版本说明见 [CPU 联调记录](../../docs/versioning/versions/kws-v3-fullsoc-cpu-r1-20261102.md)。

- `assets.zip`：350 个文件，3,588,554 B。
- SHA-256：`87a3276631ef736e2a84b1979d2dd792255dac85d9d196d06ed5e9950ec67c49`。
- `assets_manifest.json`：逐项字节数/SHA、原交付 ZIP SHA、收集时显式源及 include SHA。
- `asset_selection.json`：归档路径列表。
- `verification.json`：下载后 ZIP CRC、全部文件 SHA 和实际运行源码与本地的核对结果。
- 首次核验发现 guard TB 最后一行 LF/CRLF 差异，保留在
  `verification_initial_newline_mismatch.json`；已将本地 TB 恢复成实际测试字节，
  HDL 内容没有改变。重新核对无差异。

归档内：

| 路径 | 用途 |
|---|---|
| `build/fullsoc_pcm_12288/` | 20k PCM / 24 records，完整 CPU/SoC PASS |
| `build/fullsoc_stop_12288/` | CPU STOP 后 17545 PCM / 9 records，完整 CPU/SoC PASS |
| `build/guard_run2/` | 21 用例 / 5 sources / 背压权限回归 PASS |
| `build/fullsoc_lsf3/` | 本轮正式 RTL 的完整 80 组编译库来源；该次功能运行因固件未开 I2S 时钟失败 |
| 其它 `fullsoc_*` / `guard_run1` | 原始失败、取消或中断尝试，不能视为 PASS |
| `build/kws_v3/stream_pcm_r2/` | 实际使用的冻结模型/合成 PCM/integer golden |
| `scheduler/` | 本任务 LSF job 记录及节点状态，无其它用户作业 |
| `scripts/`、`tb/`、部分 `soc/`、`sw/` | 收集时的修复、测试入口与绑定快照 |

两项成功运行复用 `fullsoc_lsf3` 的编译库，runner 比较全部显式源 SHA 后才允许复用；
每次重新生成固件/TB 并重新展开仿真。SIM 有 798 条清单项，对应 797 个不同源码路径。
修改过的本地源码与成功报告逐项匹配。显式依赖和收集时头文件哈希分开记录，
不将收集时的快照伪称每个历史失败尝试的输入。

不保存 Questa 编译库、波形和大体积 CPU trace。可在**独立检出**中仅恢复
`build/kws_v3/stream_pcm_r2/`，然后使用 `scripts/fullsoc/README.md` 的 LSF 入口
从头编译。不要向已有同名验收目录覆盖解压；新运行必须使用新输出名。
需要站点的 Questa 2021.4_2、UVM1.2、LSF 和 Python 3.6+，并配置相应路径。

原交付 ZIP SHA 为
`eb5a39f6f78d7f05c3fb5d6c8ab14504369e854233a3965e55605346cebc261a`。
本轮 remote 工程独立于原交付解压目录；远端证据同时保存在
`/home/xxypro/xyxue/Members/srpeng/kws_v3_fullsoc_cpu_evidence_20261102/`。

不含实体 Macro/板级/物理签核；完整 SoC 用例未越过全部因果历史 warmup。
保留 288 warnings，不将 0 errors 当作所有静态/时序问题已排除。
