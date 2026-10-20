# KWS 前处理 G2-C：POWER + 稀疏 Mel RTL 阶段报告

日期：2026-09-26。**节点完成：FRAME_WIN → FFT512 → POWER → Mel 的本地 RTL 串联与异常恢复验证通过。**

保持用户选定的 `hw_qat_e2e_w8a8/deploy_best.pth`，SHA256 `815afd99d834c040abd3ab9bd28f92502f63da058a11bd01aa5f896927febca2`。没有重新训练、更换 checkpoint 或再做分类可靠性比较。

## 1. 本次实现

- [kws_fe_energy_mac.sv](../rtl/v1/frontend/kws_fe_energy_mac.sv)：两个 signed32 平方求和，或 unsigned64 power × Q15 系数 + INT64 累加。复用现有 mul32 原语，以两个乘法 beat 完成运算；乘积合并和累加使用 81-bit 寄存器。
- [kws_fe_power_mel.sv](../rtl/v1/frontend/kws_fe_power_mel.sv)：同一引擎执行两种本地命令；POWER 处理 257 个 bins，Mel 按 493 个非零项累加 40 个频带。
- [kws_fe_mel_table.svh](../rtl/v1/frontend/kws_fe_mel_table.svh)：冻结系数表的稀疏 ROM；493 项，每个 bin 最多两个非零 band。
- [G2-C 接口/数值/验证契约](../spec/frontend/kws_fe_energy_g2c_contract.md)：包含本地 op/space 与未来描述符的映射、tag、精度、逐边沿时序、取消及范围错误语义。

POWER 与 Mel 之间保留独立缓冲区和完成边界，为后续 opcode 3/4 译码接入做准备；本次没有实现描述符译码器。

按照流水设计与时序优化技能，乘法结果合并、累加、范围检查分别寄存；不把宽乘法、累加和写使能判断串成一个组合阶段。**这只是结构设计，不是已经验证的 Fmax/面积收益。**

## 2. 没有改变的数值规则

```text
power[k] = real[k]² + imag[k]²
mel[b] = Σ power[k] × mel_q15[k,b]
```

没有中间右移、RNE 或饱和。Mel 保留 Q15 系数对应的完整缩放，交给下一阶段 log 处理。64×15 乘法通过 low32/high32 分解，先扩位再移位，避免丢失高位能量。

两个算子的输出均限定在非负 INT64 范围。非 profile 的直接输入导致越界时，返回本地 status=2，不提交该次算术结果；之前的写入不回滚。测试覆盖两个 INT32_MIN 平方之和恰好为 2^63，以及 Mel 输入/乘加超范围。

既有固定系数范围证明对所有合法 PCM16 输入给出：

- 整个 FFT 能量和 ≤ 104,729,434,387,600。
- 单 band Mel 累加 ≤ 3,414,598,478,773,310,400，低于 2^63。

所以范围错误防护不会改变当前合法前处理的输出。没有新增既有 ABI2 CSR 错误码、硬件 checksum 或 watchdog。

## 3. 独立参考与实际串联

生成器 [prepare_kws_fe_energy.py](../scripts/prepare_kws_fe_energy.py) 用独立 dense 257×40 求和作为 Mel 参考，不复用 RTL 的稀疏调度算法。232 帧的 **68,904 个 power/Mel 整数值**，与冻结 tensor 前处理全部相等。

232 帧构成沿用 G2-B：12 条 PCM 中，随机 PCM 和一条真实语音各测试全部 101 帧，其余 10 条各测试首、中、末 3 帧；包含 8 类边界/合成信号和 4 条真实语音。

实际 RTL 流程：预装 PCM SRAM → FRAME_WIN 写 bit-reversed workspace → FFT 写自然顺序复数 → POWER 写 power SRAM → Mel 写 40 个 band。后两步读到的是前一级实际 RTL 写入的数据，期望值则来自独立参考文件。

测试入口：

- [算术自检 TB](../tb/v1/frontend/kws_fe_energy_mac_tb.sv)
- [四算子串联及异常 TB](../tb/v1/frontend/kws_fe_power_mel_tb.sv)
- [回归与检查器审计脚本](../scripts/run_kws_fe_energy.py)

## 4. XSim 2021.1 执行结果

种子 1、7 各执行一次算术测试和一次串联测试，共 4 个正常仿真运行，全部通过。编译、展开日志没有 warning/error。

| 项目 | 每个 seed 的结果 |
|---|---:|
| 算术向量种类 | 1,609 |
| 算术响应实际比较次数 | 3,228（两遍向量 + 10 次取消后恢复） |
| 算术延迟 | 无背压 E0 接受 → E10 响应接受，10 cycle |
| 算术 flush/reset | 5 个状态各一次，各 5 次 |
| 正常四算子串联帧 | 232 |
| 成功 POWER job | 239（232 正常 + 7 恢复） |
| 成功 Mel job | 261（232 正常 + 29 恢复） |
| POWER/Mel 输出写入比较及最终读回 | 各 71,863 个 INT64 字 |
| 控制器 abort / flush | Mel 遍历 11 个活动状态，各 11 次 |
| 控制器 reset | POWER 算术在途、Mel 写应答在途，共 2 次 |
| 错误测试 | 8 次读写错误/tag 错误 + 2 次范围错误 + 2 次非法 frame，共 12 次 |

每个异常/取消场景之后均重新装载有效上游数据并成功恢复；Mel 每个新 job 先清除全部 40 个累加槽。恢复测试主要从已有冻结 FFT/power 中间结果装载，不伪称重新跑了整个 PCM 链。

两 seed 合计：**464 个正常串联帧、1,000 个成功 POWER/Mel job、143,726 个 INT64 输出写入比较及同样数量的最终读回**。这些不是 464 条独立语音或分类 pass rate。

请求背压实际命中：seed 1 为 68,706 cycle，seed 7 为 69,135 cycle。检查了请求被阻塞时地址/data/tag 保持、单 outstanding、读写应答计数、忙时 START 拒绝、DONE 背压稳定、late abort 不改结果、错误优先于同时 abort。

成功 POWER job：257 次读 + 257 次写 = 514 个响应；成功 Mel job：493 次读 + 40 次写 = 533 个响应。没有完成时遗留 token。

## 5. 检查器反例及既有实现保护

独立 build 副本中故意做四种破坏，均按预期失败、无 PASS：

1. 改错算术期望值 → `ENERGY oracle mismatch`。
2. 改错 power 期望值 → `PM oracle mismatch`。
3. 改错 Mel 期望值 → `PM oracle mismatch`。
4. 将向量计数改为零 → `invalid ENERGY counts`。

runner 检查日志和精确非零计数，不因 XSim Fatal 时仍退出 0 而误报通过。

同时重跑 **G2-B 蝶形和 FFT 两 seed，共 4 个回归运行，全部通过**；每 seed FFT 仍为 232 个正常帧 + 35 个恢复帧。部署合同 Python 单元测试 4/4 通过。

对照原 G2-A/G2-B 证据，原有被记录源码哈希零变化。生产 NPU RTL、AXI wrapper 和 UVM 目录内 **283 个文件前后零变化**。本次没有 Git commit/push，也没有修改训练仓库。

## 6. 复查入口与复现

- [参考生成与范围证明](../build/kws-fe-energy-fixture-20260925-235404/report.json)
- [G2-C 正常回归与四个反例报告](../build/kws-fe-energy-20260925-235805/report.json)
- [串联 seed 1 日志](../build/kws-fe-energy-20260925-235805/chain_1.log)
- [串联 seed 7 日志](../build/kws-fe-energy-20260925-235805/chain_7.log)
- [本轮重跑的 G2-B 回归报告](../build/kws-fe-fft-20260926-000015/report.json)

```powershell
E:/miniconda/python.exe -B scripts/prepare_kws_fe_energy.py --base build/kws-fe-fft-fixture-20260925-233345
E:/miniconda/python.exe -B scripts/run_kws_fe_energy.py --fixture build/kws-fe-energy-fixture-20260925-235404 --seeds 1 7 --audit
E:/miniconda/python.exe -B scripts/run_kws_fe_fft.py --fixture build/kws-fe-fft-fixture-20260925-233345 --seeds 1 7
E:/miniconda/python.exe -B -m unittest tools.test_kws_fe_deployment -v
```

重新生成 fixture 会打印新的时间戳路径；第二条命令应换成该新路径。报告记录工具版本、命令、种子、源码/fixture hash、超时与退出状态。

## 7. 当前边界和下一节点

下一节点是 **log LUT + INT8 requant**，保持冻结 epsilon、ln2、LUT、M/S 和 ties-to-even/sat8 语义，最终核对整条 PCM→INT8 特征链。之后再接描述符总控、完整 101 帧任务及 AXI，不需要恢复模型重训。

当前没有完整 PCM→INT8、PCM→NPU 分类、UVM 新增覆盖率或综合/STA 结论。10 ns 仿真时钟不表示已经通过 100 MHz 时序。

实现取舍：Mel 当前每个非零项读一次 power，共 493 次，并未合并同 bin 的两次读；累加器是可综合 RTL 数组，未绑定 ASIC 宏。POWER/Mel 共用一个算术服务，但没有跨 FRAME_WIN/FFT/NPU 的物理乘法器共享。以上不影响本阶段数值验证结论。
