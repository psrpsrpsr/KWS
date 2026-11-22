# STR1 49 位 I2S FIFO 验收证据

Linux Questa 两组作业 313234／313235 的仿真命令、日志、测试报告、哈希清单和对应源码保存在 `evidence.zip`。`manifest.json` 给出每个成员的 SHA256 与长度，`verification.json` 记录本地核对及通过标记。fixture 通过 `directed_r1/report.json` 的 SHA256 与前版冻结的真实 PCM 关联。

`windows_attempts/` 保存两次备用 XSim 启动记录，2019.2 和 2021.1 均在 `xvlog` 加载阶段退出，退出值 `0xc0000135`。正式仿真采用 Linux LSF 上的 Questa。

证据包 SHA256 `93965b5af9f94f5c2d94dc654fa2cd4df1e0b057b5a92ef003070f60ca46cc3f`，共 163 项。详见 [版本记录](../../docs/versioning/versions/kws-str1-fifo49-r1-20261122.md)。
