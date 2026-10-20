# KWS 前处理 G2-B：FFT512 RTL 与串联验证报告

日期：2026-09-25。结论：**FFT512 本地 RTL 节点完成，FRAME_WIN → FFT512 串联验证通过。**

继续固定 `hw_qat_e2e_w8a8/deploy_best.pth`，SHA256 `815afd99d834c040abd3ab9bd28f92502f63da058a11bd01aa5f896927febca2`。本次没有训练、替换模型或重新评估分类准确率。

## 1. 实际完成的实现

| 文件 | 作用 |
|---|---|
| `rtl/v1/frontend/kws_fe_fft_butterfly.sv` | 一个蝶形在途，四次乘法，复数乘积合并后 RNE15，最终加减后 sat32 |
| `rtl/v1/frontend/kws_fe_fft512.sv` | 单帧 512 点、9 级 radix-2 DIT、双 bank ping-pong、读写应答和 tag 检查 |
| `rtl/v1/frontend/kws_fe_twiddle_table.svh` | 冻结 bundle 的 256 对 Q15 系数 |
| `tb/v1/frontend/kws_fe_fft_butterfly_tb.sv` | 蝶形数值、时序、背压、flush/reset 自检 |
| `tb/v1/frontend/kws_fe_fft512_tb.sv` | FRAME_WIN 与 FFT 串联、全部级写结果、最终读回、异常恢复自检 |
| `scripts/prepare_kws_fe_fft.py` | 独立标量逐级参考，并与既有 tensor 前处理交叉核对 |
| `scripts/run_kws_fe_fft.py` | XSim 2021.1 回归、hash 保护、反例审计 |

详细接口、数值语义、逐边沿时序及取消规则见 [G2-B 合同](../spec/frontend/kws_fe_fft_g2b_contract.md)。目录总入口为 [frontend README](../rtl/v1/frontend/README.md)。

实现中重点保留了三个容易出错的条件：

1. 四个乘积先合并，再各做一次 RNE；旋转结果不能提前饱和成 INT32。
2. Twiddle 的 Q15 正一是 32767，不做“乘一直接旁路”。
3. 每一级所有 512 次目的 bank 写操作均收到应答后才交换 bank；最后一级写应答后才产生完成。

按流水设计和时序优化技能要求，乘积、numerator、绝对值、RNE、符号恢复、加减、饱和分别设置寄存器边界；payload、tag 和生命周期一起验证。没有使用 MCP/false-path 来替代实际流水切分。

## 2. 数值与串联验证结果

工具：XSim 2021.1；随机种子：1、7。这里是独立自检 SystemVerilog，不计作 UVM 覆盖率。

### 参考数据

- 延续 G2-A 的 12 条 PCM：8 类边界/合成信号 + 4 条真实语音。
- 随机 PCM 和第一条真实语音分别测试完整 101 帧；其他 10 条各测试第 0、50、100 帧，共 **232 帧**。
- 每帧保存 9 级 × 512 点完整复数参考，共 **1,069,056 个复数值**。
- 最终 257 个有效 bins 的实部、虚部逐值与既有 tensor 前处理比较：**119,248 个整数全部一致**。其余 FFT bins 使用完整标量算法参考，不声称 tensor 模型输出了完整 512 bins。
- 蝶形另有 **3,070 个独立输入向量**：INT32 极值、正负 ties-to-even、中点前后、随机操作数和“提前饱和会算错”的定向反例。

### 每个随机种子的结果

| 检查项 | 结果 |
|---|---|
| 蝶形数值比较 | 6,156 次通过（两轮向量 + 16 次取消后恢复） |
| 蝶形无背压延迟 | 输入接受 E0 → 输出接受 E15，全部符合 |
| 蝶形生命周期 | 8 个状态分别 flush、reset，通过 |
| 正常 FRAME_WIN → FFT512 串联 | 232 帧通过；两个输入 bank 均使用 |
| FFT 异常后恢复 | 35 帧通过；重新装载非零随机输入 |
| FFT 成功完成总数 | **267 帧通过** |
| FFT 每级数值 | 每个成功帧 4,608 个复数写入逐个比较 |
| FFT 最终 SRAM 读回 | **136,704 个 64-bit 复数存储字**通过 |
| FFT abort / common flush | 12 个活动调度状态逐一覆盖，各 12 次 |
| FFT reset | 算术在途、写应答在途，共 2 次 |
| 异常矩阵 | A/B 读写的总线错误、错误 tag，共 8 次；非法 frame 共 1 次 |
| 控制语义 | 错误优先于同时 abort、忙时 START 拒绝、DONE 背压稳定、late abort 不改结果 |
| 成功计数守恒 | 每帧 4,608 读 + 4,608 写 + 9,216 响应，无遗留 token |

两个种子合计 **534 个成功 FFT 帧**（464 个正常串联帧 + 70 个恢复帧）；不代表 534 条不同语音，也不是识别率统计。成功帧累计检查 **2,460,672 次复数写入**、**273,408 次最终 SRAM 读回**；异常中止帧的部分写检查另计。

有界随机背压实际命中：

| seed | 请求阻塞 cycle | 响应延迟 cycle | FFT 发令到观察完成的 cycle 范围 |
|---|---:|---:|---:|
| 1 | 602,946 | 975,763 | 59,905～66,139 |
| 7 | 602,158 | 977,407 | 59,905～66,106 |

统计周期区间使用测试台发令/观察口径，含起始观察边界；它不是组合路径延迟，也不包含 FRAME_WIN/AXI 时间。随机门控每 8 拍至少开放一次，取消测试额外使用显式 4 拍阻塞。**10 ns 仿真时钟不表示 100 MHz STA 已通过。**

## 3. 检查器反例与原有功能回归

通过三项故意破坏，仅修改独立 build 副本：

- 改错蝶形期望值，准确触发 `BF oracle mismatch`。
- 改错 FFT 第一级期望值，准确触发 `FFT stage oracle mismatch`。
- 将蝶形检查数改为零，准确触发 `invalid FFT counts`。

三项均有预期 Fatal、无 PASS，runner 正确接受其“应当失败”的审计结果；不会因为 XSim 的进程退出码仍为 0 而误报成功。

上一阶段原有 arithmetic / memory / FRAME_WIN 三套测试 × 两个 seed 共 **6 个回归通过**；FRAME_WIN 每 seed 仍完成 1,235 帧检查。部署合同 Python 单元测试 **4/4 通过**。

哈希核对结果：G2-A 原有被记录源码零变化；生产 ABI2 RTL、AXI wrapper、UVM 目录内 **283 个文件零变化**。本次未提交或推送 Git，也未更改原有 UVM 环境。

## 4. 可复查证据

- [FFT fixture 与 tensor 交叉检查](../build/kws-fe-fft-fixture-20260925-233345/report.json)
- [FFT 两 seed / 四个仿真运行 / 三个反例总报告](../build/kws-fe-fft-20260925-233855/report.json)
- [上一阶段六个回归运行总报告](../build/kws-fe-rtl-20260925-234050/report.json)
- [FFT seed 1 日志](../build/kws-fe-fft-20260925-233855/fft_1.log)
- [FFT seed 7 日志](../build/kws-fe-fft-20260925-233855/fft_7.log)

初次编译发现测试台中 `ticks` 声明顺序不符合 XSim 要求，已移至引用之前；失败记录保留于 `build/kws-fe-fft-20260925-233836/report.json`。修正后正常编译、展开日志没有 warning/error；没有掩盖数值不匹配或跳过测试。

复现命令（仓库根目录）：

```powershell
E:/miniconda/python.exe -B scripts/prepare_kws_fe_fft.py --base build/kws-fe-rtl-fixture-20260925-230718
E:/miniconda/python.exe -B scripts/run_kws_fe_fft.py --fixture build/kws-fe-fft-fixture-20260925-233345 --seeds 1 7 --audit
E:/miniconda/python.exe -B scripts/run_kws_fe_rtl.py --fixture build/kws-fe-rtl-fixture-20260925-230718 --seeds 1 7
E:/miniconda/python.exe -B -m unittest tools.test_kws_fe_deployment -v
```

重新生成 fixture 会创建新的时间戳目录；需将第二条命令的 fixture 参数换成新路径。报告含源码、工具、fixture hash 和命令，不将仅有 PASS 文本当作充分证据。

## 5. 明确尚未完成的部分与下一节点

本次完成的是前处理前两段 **FRAME_WIN 和 FFT512**，还不是完整 PCM→INT8 特征或 PCM→NPU 分类。

下一节点建议实现 **POWER + 稀疏 Mel 累加**：使用 FFT 的前 257 bins，保留平方及 Mel 累加的完整精度，复用现有乘法原语，继续用冻结 tensor 参考逐位比较。之后推进 log LUT、INT8 requant、完整 101 帧特征输出，最后接描述符总控和 AXI。

当前还没有跨 FRAME_WIN/FFT 的物理乘法器共享、ASIC SRAM 宏绑定、综合面积或 STA 结论。本阶段不改变模型资格判断，不扩展到 ASIC 集成，也不宣称现有 NPU 已直接接收 PCM。
