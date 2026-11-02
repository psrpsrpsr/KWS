# KWS V3 全 SoC CPU 流式联调 R1

## 身份与范围

- 起始源码：`2c644b285a9460000245fe20dcb19495a7711cf4`。
- 分支：`codex/kws-rtl-layout-r1`；本轮只做本地版本管理，没有新的远端推送授权。
- 产品仍为 V3，模型 VB31/VP31，N32/M4，STR1 ABI 1.1；不改变模型、调度或数值 ABI。
- Linux 修复工程：`/home/xxypro/xyxue/Members/srpeng/kws_v3_fullsoc_cpu_20261102`。
- 原交付 ZIP 和解压目录保留；不是覆盖原包或将诊断 overlay 冒充正式源码。
- 当前状态：本轮 CPU 完整 SoC 多帧推理及正常结束/主动 STOP 数字功能验收通过。
- 资产：`releases/kws-v3-fullsoc-cpu-r1-20261102/`，包含输入 fixture、失败日志、
  成功日志、固件、测试台和源码哈希；不是物理平台签核。

## 修复与原因

1. `soc_access_guard.v` 原先只允许 CPU 指令口访问 RAM/启动 ROM，因而阻止 JTAG
   halt/resume 所需的 Debug ROM 和抽象命令取指。现在仅给 SOURCE_ID=3 的对齐读
   放行 `0x1a110300`、`[0x1a110338,0x1a110380)`、`[0x1a110800,0x1a110898)`。
   边界对应当前 dm_mem/program buffer/debug_rom。其它外设取指、数据/标志窗口、
   写访问与 NPU/uDMA 权限保持原策略。没有新增 debug-mode 资格输入；这是现有
   bare-metal 调试模型的功能修复，不是调试授权或安全隔离的完整签核。
2. `udma_rx_channels.sv` 在首次使用前显式声明 `s_stream_valid`，消除 Questa 对
   隐式 net 声明顺序的编译错误；不改变连接与逻辑功能。
3. 实际 CPU 固件必须先开 I2S 时钟并等 ACK/support，才能 AUTHORIZE/OFFER。
   复位后的关钟状态导致状态同步不能完成，直接申请曾被拒绝；保持 RTL 的资源
   准入检查，在 BSP 初始化顺序解决。见 `sw/STR1_HOST_GUIDE.md`。
4. 新增 `scripts/fullsoc/` 及 `tb/v1/soc/fullsoc/`：完整清单编译、RV32I 固件、真实
   CPU 启动、串行音频源、逐记录检查和 LSF 提交入口。保留实际 fpnew/FPU。

## 验收流程

```text
复位 / JTAG halt -> 预装固件及只读表 -> 写 DPC / resume
  -> CPU 核对 NPU 身份 -> MMIO 装载并发布模型
  -> CPU 配置 pad mux / 开 I2S 时钟 / 等 ACK 与 support
  -> AUTHORIZE / OFFER -> 初始化 descriptor/control/ring -> mailbox START
  -> I2S 顶层串行引脚 -> FE -> 因果 NPU -> DMA 写 L2 ring
  -> CPU 检查序号/代次/窗口位置/标志/12 logits -> 更新 consumer
  -> sample_limit 或 CPU STOP -> 排空 / RELEASE / mailbox 完成
  -> CPU 核对终态和最终计数 -> ACK -> CPU 成功退出 / TB 检查全局 idle
```

原测试台 fastboot 路径只预装固件及数据；NPU 装载、资源命令、提交、消费和停止
均由真实 CPU 指令执行。没有以测试台总线 master 替代 CPU。

| 用例 | 检查内容 | 当前状态 |
|---|---|---|
| debug guard | 5 个源、21 个地址/读写用例、3 周期背压、拒绝时无下游请求 | PASS |
| 完整 sim.json | 80 组、798 条，含 fpnew/FPU | 编译和展开通过 |
| 正常样本上限 | 20000 PCM，窗口公式对应 124 帧，24 records，16 槽 ring 回绕 | LSF 943469 PASS，39999 个退休槽 |
| 持续监听主动停止 | sample_limit=0，CPU 消费 8 records 后 STOP | LSF 943470 PASS，最终 9 records、17545 PCM、35090 个退休槽 |

两项完整芯片测试均有 `FULLSOC_STREAM_CPU_PASS` 和 runner `passed=true`，
0 errors、288 warnings。第 9 条 STOP 结果是在途工作排空产生，CPU 继续消费并比较，
并非 STOP 丢失。所有结果的 12 个 signed A8 logits、seq、generation、window_end、
startup flag、reserved 均由 CPU 检查；结束后核对 STOPPED、error=0、最终计数、
resource release、mailbox ACK 及 DMA/control idle。

正常结束的仿真时间为 1.28997156444 s，模拟器墙钟 23 分 37 秒；STOP 为
1.13996701756 s、21 分 7 秒。正常用例 CPU 消费第 1/2 条结果的时刻分别为
1.059779188 s / 1.069779244 s，相隔约 10 ms；这是本测试配置的 CPU 可见结果，
不是板级启动时间或从第一 PCM 到内部 logits 的精确延迟。

本地 `tools/build_kws_soc_manifests.py --check` 通过（RTL 699、SIM 798）；
`git diff --check` 和新增 Python 入口的 Python 3.6 语法检查通过。
下载后核对 ZIP CRC、350 项文件 SHA 和成功报告中的本地源码 SHA；首次 guard TB
行尾差异及最终无差异结果均保存。参见 [归档与恢复](../../../releases/kws-v3-fullsoc-cpu-r1-20261102/README.md)。

## 环境与失败记录

工具为 Questa 2021.4_2 64 bit、Python 3.6.8；初始化脚本名含 2023p 不代表工具版本。
Linux 上保留 fpnew/FPU 可以展开，不等于 Linux XSim 2021.1 的问题已修复。

`admin` 在 LSF 中为 closed_Adm，MAX=0。已改为 `bsub -q normal -m asicskl33`，
每个作业 1 slot、请求 8192 MB、60 分钟上限，runner 超时 3300 秒。
此前登录节点进程被 SIGKILL 与集群使用方式不符的解释一致；没有系统终止日志，
无法确证策略杀进程还是 OOM/其它外部终止。后续应查看 LSF 终止原因和资源统计。

失败与取消尝试保留，包括：登录节点外部终止、遗留库锁、TB 声明顺序、32 位
启动器缺失依赖、csh CRLF、I2S 未开钟而拒绝申请、错误的时钟分频字段、音频源
将初始 Z 当作 WS 历史值、asicskl32 共享 HOME/CWD 不可达。fullsoc_lsf7 已正确接收
串行数据，随后为调整仿真时钟而主动取消；不能列为完整 PASS。

## 验收边界

输入是冻结的合成 PCM 和 ABI2 integer golden，不是语音识别准确率复测。
本轮两个整芯片用例均处于模型历史 warmup 标志仍置位的区间；验证了首窗和连续
多帧推理，但不能代替跨过全部历史 warmup 的 48000 PCM 长流用例。历史 48k
子系统证据保持原范围，不将其改称本轮完整 CPU/SoC 的长流结果。
仿真选择外部时钟 bypass：名义 12.288 MHz，I2S generator0 分频字段为 5，
产生名义 1.024 MHz BCLK、16 kHz 双声道 32-bit 槽；取左槽 low16，右槽填哨兵。
采用 1 ps 精度。未用的行为 FLL RET 固定为 retention，避免其无效模拟振荡开销；
不覆盖 FLL 锁定/模拟行为。CPU 和数字控制/数据通路未被此选项替换。

实体 Macro、真实麦克风、板级时钟、Flash 引导、通用 C 驱动的目标固件、STA/CDC/
功耗、长时间真实音频以及完整芯片的全部异常恢复场景仍不在本轮完成范围。
完整仿真仍有原工程 warning，不能将零 Error 解释为零 warning 或物理签核。
