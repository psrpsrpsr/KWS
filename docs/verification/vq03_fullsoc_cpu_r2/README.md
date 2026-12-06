# VQ03 整机 CPU 上报与延迟

本次使用真实 CV32E40P、片上互连、I2S 引脚、FE、NPU、STR1 结果环与 IRQ16。Questa 2021.4 通过 JTAG fastboot 将 SREC 预装入 L2，再释放 CPU 执行固件。NPU 的 N32/M4 宏使用行为模型；时钟使用 12.288 MHz 参考时钟旁路。本测试覆盖功能整机仿真，不含 Flash 冷启动或板上物理时延。

## 验收结果

Linux Questa 作业 366059（验收）与 366060（持续监听）均通过。真实 CPU 只上报两次，依次为源帧 178 的 go 和静音恢复后源帧 321 的 stop，与独立 Python 解码在数目、顺序、词及帧号上完全相同。验收固件逐一核对原片段全部 229 条记录并正常结束，24 次中断处理，含 24 次结果通知和 1 次与结果通知合并的终端通知。持续监听版取完原片段 229 条记录后结束观察，24 次 CPU 中断应答。两个标签为 3 和 9。

| 持续监听固件 | 声学词尾至可确认分数发布 | 等待批量 IRQ | CPU 退出 WFI | 固件至上报 | 词尾至 CPU 上报 |
|---|---:|---:|---:|---:|---:|
| go，源帧 178 | −14.814 ms | 10.000 ms | 81.38 ns | 1.194 ms | −3.621 ms |
| stop，源帧 321 | −54.814 ms | 10.000 ms | 81.38 ns | 1.188 ms | −43.626 ms |

两条命令所需的最后一帧都位于其实际通知批次的第 9 条，故各等待约一个帧移。两次都是 IRQ 后 1 个 SYS 周期退出睡眠。若改以插入语音片段的最后一个样本为词尾，持续监听版分别提前 133.620 ms、113.626 ms 上报。有限验收版的固件处理分别为 1.337 ms、1.334 ms；相对声学词尾分别提前 3.478 ms、43.481 ms。逐帧 golden 核对发生在该版本的前台处理路径内。以上仅为本段两个事件，不代表用户延迟分布。[持续监听时间戳](live.json) · [验收固件时间戳](acceptance.json)

## 固件修订

首轮真实启动了 R1 固件。两个版本都在开始监听时触发 CPU 数据访问保护，地址 0x1C00FF9D，原因码 2。C 代码使用窄类型作为确认器状态和临时缓冲，编译器还为栈对象的初始化生成了 memset。修订后 FC 按对齐的 32 位字保存状态和临时分数，对来自结果环的 12 个 A8 分数逐个符号扩展。初始化用对齐的字写操作，第一次提示帧覆盖全部累加值。未修改模型、静音模板、确认规则或硬件。程序的 ELF/SREC 已换版。编译器生成的 main 及 ISR 汇编中，字节与半字访存从 6 处降为 0，memset 调用从 1 处降为 0。对 620 条既有录音回放得到 549 次相同事件，其中 488 次跨批。[首次运行故障](initial_live_failure.txt) · [编译核对](firmware_accesses.json) · [留出回放](holdout.json)

## 测量方法

- Python 从同一份真实 PCM 的独立软件 golden 重算延迟确认事件。CPU 上报取自实际获准的 L2 写事务。固件依次写入类别、源帧号，最后递增事件序号，以上一次写完整事件的序号递增作为终点。
- 主口径采用工程既有的干净录音能量支持区间。30 ms RMS 窗每 10 ms 测一次，门限为峰值 RMS 的 1/20 与 3 个 PCM 计数中的较大值；最后一个活跃 hop 的末端用作声学词尾估计。先核对原始 wav 的 SHA-256，再将末端映射到这段拼接 PCM。两词对应 29,120 和 52,640 个样本；另给出对应裁剪片段末采样的 31,200 和 53,760 两个参考点。两个词尾口径都使用该样本在整机 I2S 被接受时的时间戳。音频没有人工音素级标注，能量阈值和窗宽会影响声学词尾，时延保留正负号。[参考事件与词尾](reference.json)
- 第一段“词尾至可确认”截止于确认所需最后一帧分数发布至结果环。它包含音频帧的因果等待、FE 和 NPU 管线，也可能在词尾前结束。第二段从此帧发布至本批结果 IRQ 拉起。第三段从 IRQ 拉起至 CPU 的 core_sleep_o 下降。第四段到 CPU 递增事件计数，包含中断响应、ISR、按顺序消费在它之前的记录、C 判决以及事件写入。四段按同一仿真时间轴相加。
- 两个固件各使用完整的 55,360 样本。持续监听版的终端在原音频结束后补零，直到 CPU 取完原片段的 229 条结果；音频结束后的输入不参与已确认两个词的延迟测量。有限验收版还会在真实 CPU 上用 golden 核对每条记录的源帧号、启动标志和 12 路分数。两种模式的时延应分开报告。
## 重放方法

在项目根目录恢复第一阶段发布包，然后恢复本阶段发布包。前者提供冻结的 PCM、模型和模板，后者提供修订固件、两次正式运行的日志和机器可读报告。

```text
python tools/kws_revision_archive.py restore --archive-dir releases/kws-220-cpu-r1-20261203
python tools/kws_revision_archive.py restore --archive-dir releases/kws-vq03-fullsoc-cpu-r2-20261203
python scripts/fullsoc/prepare_vq03_fullsoc.py --mode live --firmware-root build/vq03_fullsoc2/r2_fw --out build/vq03_live_replay
```

将生成的独立工程作为工作目录，在实验室 Linux Questa 计算节点用其 `scripts/fullsoc/run_lsf.csh` 入口运行。向入口传入工程绝对路径，再传 `--out sim --fixture fixture --uvm-library <已编译的UVM库> --timeout 13800 --samples 55360 --prebuilt-vq03 --quiesce-bypassed-fll`。选择 `--mode acceptance` 可生成有限验收固件的工程。若需重编固件，使用第一阶段的 `scripts/fullsoc/build_vq03_firmware.py` 和 Zig 0.13.0，对新的 `sw/fullsoc/acceptance.c` 与确认头文件分别构建有限验收与 `--live` 两种目标。构建到新的输出目录，避免覆盖旧版固件。

取得完整的 `run.log` 及 `report.json` 后，使用 `scripts/fullsoc/measure_vq03_cpu.py <运行目录> --reference docs/verification/vq03_fullsoc_cpu_r2/reference.json --out <结果.json>`。解析器同时要求整机回归通过、日志摘要吻合、事件类别与源帧号逐项匹配。
