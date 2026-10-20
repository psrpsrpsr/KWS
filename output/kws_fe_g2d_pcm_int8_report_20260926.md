# KWS 前处理 G2-D：log/requant 与 PCM→INT8 算子链验证

日期：2026-09-26。**节点完成：五个前处理 RTL 算子的 PCM→INT8 数值链已通过逐位比较。**

范围必须区分：本轮由测试台发令、循环帧并切换存储所有权；尚未实现硬件描述符/任务 sequencer，也未接入 AXI 或运行 NPU 分类。不是“一个硬件 START 已自动完成整个语音任务”。

继续使用 `hw_qat_e2e_w8a8/deploy_best.pth`，SHA256 `815afd99d834c040abd3ab9bd28f92502f63da058a11bd01aa5f896927febca2`。本次不重新训练、不更换 checkpoint、不重新评估分类准确率。

## 1. 已实现的 RTL

| 文件 | 实现 |
|---|---|
| [kws_fe_log_quant.sv](../rtl/v1/frontend/kws_fe_log_quant.sv) | 加 epsilon、六步指数搜索、归一化、log LUT、Q20 log、固定 M/S requant |
| [kws_fe_log_table.svh](../rtl/v1/frontend/kws_fe_log_table.svh) | 冻结的 4096 项 mantissa LUT 和 64 项整数指数偏置表 |
| [kws_fe_log_frame.sv](../rtl/v1/frontend/kws_fe_log_frame.sv) | 40 个 Mel 字读取、40 个 INT8 字节写入及应答退休 |

计算保持为：

```text
x = Mel + 35184372
e = floor(log2(x))
index = (x >> (e-12)) - 4096
log_q20 = e*726817 + LUT[index] - 32706787
INT8 = sat8(RNE(log_q20 * 1233805362, 47))
```

没有替换浮点近似、改变 LUT 或移动舍入点。指数偏置 ROM 是整数恒等预计算，减少运行时逻辑；指数搜索、归一化、ROM、加法、乘法和舍入按流水设计/时序优化技能分开寄存。没有通过 MCP 或放宽约束声称时序改善。

完整接口、数值范围、逐边沿时序、读写地址单位与生命周期规则见 [G2-D 合同](../spec/frontend/kws_fe_log_g2d_contract.md)。

## 2. 输出数据与布局

实际 RTL 路径为：

`PCM SRAM → FRAME_WIN → FFT512 → POWER → Mel → log/requant → INT8 SRAM`

后一级读取前一级真正写出的数据，不是将 golden 输入分别送入各模块后冒称串联。检查器的期望值独立生成，不读取 DUT 数值来构造答案。

最终存储是 **4040×8-bit SRAM**，不是把 INT8 放在 64-bit 字中假装已经紧凑打包。字节偏移为 `40*time + band`。参考 tensor 的 `[N,1,40,101]` 明确转换成 time-major / WHC 字节顺序。

未来 AXI 需要打包成 505 个 64-bit beat，并等待最终 B 应答后发布对外 FE_DONE；本地 frame DONE 不能直接替代它。本轮不修改原 AXI wrapper/DMA。

## 3. 冻结软件参考交叉检查

[prepare_kws_fe_log.py](../scripts/prepare_kws_fe_log.py) 用 Python `bit_length` 和有符号 floor quotient/remainder 实现独立整数参考，再与既有 tensor 前处理核对。

- 232 帧 × 40 band 的 Q20 log 和 INT8：共 **18,560 个值**，全部一致。
- **12,918 条**标量定向/随机输入向量，覆盖 4096 个 LUT cell、cell 边界、二次幂前后 ±1、合法最大输入、负编码及加 epsilon 后溢出。
- 实际 RTL ROM 访问命中 **全部 4096 个索引**和指数 **25～62 共 38 个值**，不是用计划覆盖率替代观测结果。
- 冻结表单调及跨指数边界单调；合法输入端点得到 log_q20=-14486739 / 13082620、INT8=-127 / 115。因此合法 profile 不触发 sat8，通用饱和测试单独保留，未为命中饱和而扩大合法输入范围。

## 4. XSim 2021.1 回归结果

种子 1、7，标量算术与五算子串联共 **4 个正常仿真运行，全部通过**；编译/展开日志无 warning/error。

| 项目 | 每个 seed 的实际结果 |
|---|---:|
| 标量响应比较 | 25,866 次（两遍向量 + 30 次取消后恢复） |
| 标量输出握手延迟 | 合法 21 cycle，非法范围 2 cycle |
| 标量 flush/reset | 各覆盖 15 个非 IDLE 状态 |
| 正常 PCM→INT8 串联 | 232 帧 |
| log 帧控制异常后恢复 | 23 帧 |
| 成功 log frame job | 255 |
| 每帧 INT8 写入比较与读回 | 各 10,200 字节（含恢复帧） |
| 完整 101 帧布局额外读回 | 2×4040 = 8,080 字节 |
| 帧控制 abort / flush | 各覆盖 7 个活动状态 |
| 帧控制 reset | 算术在途、写应答在途，共 2 次 |
| 帧控制错误 | 读写 error/tag error 4 次，非法 Mel 2 次，非法 frame 1 次 |

232 正常帧沿用 12 条 PCM：8 类边界/合成输入 + 4 条真实语音；其中随机 PCM 和一条真实语音各跑全部 101 帧，其余 10 条各跑首/中/末帧。**完整布局检查是两个不同输入（一条真实语音、一条随机 PCM），不是两条真实语音。**

两个种子合计：

- **464 个正常 PCM→INT8 帧**，另有 46 个从冻结 Mel 输入启动的恢复帧。
- **51,732 次标量响应比较**。
- **20,400 个 INT8 输出字节写入比较及逐帧读回**。
- 额外 **16,160 字节完整布局读回**；两个输入各在两个 seed 下重复验证。

检查涵盖 read/write/tag/address、背压稳定、单 outstanding、每帧 40 读 + 40 写 + 80 响应守恒、最后写应答后完成、忙时 START 拒绝、DONE 保持、late abort 不改结果，以及错误优先于同时 abort。帧请求背压命中 seed 1：5,242 cycle，seed 7：5,169 cycle。完成时无遗留 token。

两个 seed 是不同仿真进程，不将它们相加宣称跨进程的连续任务执行。上述字节/帧数也不是分类准确率。

## 5. 检查器反例与原有代码保护

四个独立 build 副本的故意破坏都被准确拒绝：

| 破坏 | 预期 Fatal |
|---|---|
| 标量期望值 | `LOG oracle mismatch` |
| 帧 Q20 log 期望值 | `FRAME LOG oracle mismatch` |
| 最终 INT8 期望字节 | `FEATURE oracle mismatch` |
| 标量检查数置零 | `invalid LOG counts` |

均无 PASS，不依赖 XSim 的进程退出码判定成功。对 Q20 log 单独比对也防止“中间值错了，但恰巧量化成同一个字节”被掩盖。

本轮还重跑原 G2-A 乘法/RNE 两 seed：每轮 4,794 次乘法、24,336 次 RNE 比较及 flush/reset 通过，保留了全部 shift、正负舍入中点和饱和等通用算术覆盖。部署合同 Python 测试 4/4 通过。

原 G2-A/G2-B/G2-C 被记录源码哈希均未改变；原有全部 UVM 不重跑、不改动。生产 NPU RTL、AXI wrapper、UVM 共 **283 个文件前后哈希一致**。本次未提交或推送 Git。

## 6. 证据与复现

- [fixture / tensor 对齐报告](../build/kws-fe-log-fixture-20260926-001741/report.json)
- [G2-D 四个正常运行和四个反例报告](../build/kws-fe-log-20260926-002117/report.json)
- [PCM→INT8 seed 1 日志](../build/kws-fe-log-20260926-002117/chain_1.log)
- [PCM→INT8 seed 7 日志](../build/kws-fe-log-20260926-002117/chain_7.log)
- [原乘法/RNE 本轮回归报告](../build/kws-fe-rtl-20260926-002353/report.json)
- [标量自检 TB](../tb/v1/frontend/kws_fe_log_quant_tb.sv)
- [PCM→INT8 串联 TB](../tb/v1/frontend/kws_fe_pcm_int8_tb.sv)
- [回归脚本](../scripts/run_kws_fe_log.py)

```powershell
E:/miniconda/python.exe -B scripts/prepare_kws_fe_log.py --base build/kws-fe-energy-fixture-20260925-235404
E:/miniconda/python.exe -B scripts/run_kws_fe_log.py --fixture build/kws-fe-log-fixture-20260926-001741 --seeds 1 7 --audit
E:/miniconda/python.exe -B scripts/run_kws_fe_rtl.py --fixture build/kws-fe-rtl-fixture-20260925-230718 --suite arithmetic --seeds 1 7
E:/miniconda/python.exe -B -m unittest tools.test_kws_fe_deployment -v
```

生成器创建新时间戳目录，重新生成后第二条命令应使用新路径。runner 记录工具版本、命令、种子、源码/fixture hash、超时、计数和日志。

## 7. 下一节点

下一步应实现 **本地 FE 任务总控/描述符译码与 101 帧调度**，将现在测试台中的算子顺序、存储所有权切换和 frame 循环移入可综合 RTL。验收目标：一次 START 自动生成 4,040 个正确 INT8 字节，任务级 abort/flush/error 不泄漏旧完成或跨帧数据。

随后再连接 AXI 读 PCM、打包/写回 INT8 以及完整任务完成边界，最后与选定 checkpoint 的 NPU 模型镜像闭环。本阶段没有硬件 descriptor sequencer、AXI 任务、PCM→分类或 UVM 新增覆盖率结果，也没有综合/STA/PPA 结论；10 ns 仿真时钟不是 100 MHz 时序签核。
