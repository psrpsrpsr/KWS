# G2-C：POWER 与稀疏 Mel 本地 RTL 契约

后续 log/requant 及 PCM→INT8 字节输出规则见 [G2-D 扩展合同](kws_fe_log_g2d_contract.md)。本文保留 G2-C 当时的实现范围。

固定模型与 G2-A/G2-B 相同：`hw_qat_e2e_w8a8/deploy_best.pth`；不改变表、舍入规则或模型参数。

## 算子及缓冲区

`kws_fe_power_mel` 是本地算子引擎。`op_i=0` 执行 POWER257，`op_i=1` 执行 MEL493。每次只接收一条命令，包含 `epoch[15:0]` 和 `frame[6:0]`（0～100）。没有描述符解码或 AXI 接口。

单 outstanding ready/valid 同步存储服务：`mem_space=0` 是上游 FFT 自然顺序复数，`1` 是 power，`2` 是 Mel。地址均为 **64-bit 字地址**，不是字节地址。FFT 的物理 ping-pong bank 由上层适配器选定，不属于本模块。

这里的 op/space 是本地接口编码，不是修改描述符 ABI：未来译码将 canonical opcode 3/4 分别映射为本地 op 0/1，并将本地 space 0/1/2 映射为 workspace/power/Mel 缓冲区。存储端口所有权必须在前一算子 DONE 且在途响应排空后切换。

| 命令 | 输入与读取次数 | 输出与写入次数 |
|---|---|---|
| POWER | FFT bin 0～256，共 257 次读；低 32 位实部、高 32 位虚部，均有符号 | 257 个非负 INT64 power，每 bin 1 个字，共 257 次写 |
| Mel | 固定 ROM 493 个非零项，每项读取一次对应 power，共 493 次读 | 40 个非负 INT64 Mel Q15 累加值，按 band 0～39 共 40 次写 |

本版使用按 bin、band 排序的平坦稀疏表，每项为 `{bin[8:0], band[5:0], coeff[14:0]}`。同一个 bin 对应最多两个 band；**当前不会将两项的 power 读取合并**，493 次读是明确的首版实现取舍，不声称已达到 257 次 Mel 读。

所有 Mel 系数非负，零系数不入 ROM。每次 Mel START 后逐拍清空 40 个本地累加槽；之后每项先同步读取目标 band 累加值，再发算术请求，算术结果成功接收后提交。493 项全完成之后才顺序输出 40 个 band。最后一项 COMMIT 在前一拍完成，NEXT 再读取累加值，不能遗漏最后贡献。

## 精度、范围与错误

```text
power[k] = signed32(real[k])² + signed32(imag[k])²
mel[b]   = Σ power[k] × coeff_q15[k,b]
```

这两个算子没有 RNE、截位或饱和。保持整数全精度；输出仍带系数 Q15 缩放，下一阶段 log 负责既定标度。不能在这里提前右移 15 位。

`kws_fe_energy_mac` 内部用一个现有 mul32 服务完成两次乘法：

- POWER：两个 signed32 平方，完整 64-bit 乘积相加。
- Mel：`lo32(power)*coeff + (hi32(power)*coeff << 32) + acc`。两次乘法均 unsigned32；乘积拼接先扩位，再进入 **81-bit** 合并和累加寄存器。
- 对 Mel，输入 power/acc 最高位为 1 会报范围错误；最终结果若不在 `[0, 2^63-1]` 也报错，算术响应值为 0。POWER 的两个分量同时为 INT32_MIN 时结果是 2^63，明确报错。
- 算子控制器收到范围错误，不写入该算术结果，返回 status=2。此前已确认的写入不回滚，任务整体结果不可用。

既有 `range_proof()` 对固定系数、任意合法 PCM16 输入给出的保守界：

| 数量 | 上界 |
|---|---:|
| 整个 FFT 的能量和 | 104,729,434,387,600 |
| 单个 Mel 累加值 | 3,414,598,478,773,310,400 |
| Mel + epsilon | 3,414,598,478,808,494,772 |

这些均满足所需 INT64 范围。范围错误是对脱离此 profile 的直接测试数据或损坏输入的本地防护，不意味着合法语音会被拒绝。这里没有新增已有 NPU CSR 错误码；未来 FE 外部错误码映射仍需集成时定义。

## 算术单元逐边沿时序

一个算术请求在途；无输出背压时，从 E0 输入接受到 E10 输出接受，延迟为 10 cycle，下一请求最早 E11 接受（II=11）。

| 边沿 | 操作 |
|---|---|
| E0 | 锁存 op、data、acc、coeff、tag |
| E1、E2 | 发出两个乘法 beat |
| E5、E6 | 接收两个完整乘积并检查 slot tag |
| E7 | 扩位后合并乘积（Mel 高部分左移 32 位） |
| E8 | 加入旧 acc；POWER 加零 |
| E9 | 范围检查并寄存响应 |
| E10 | 最早响应握手 |

结果背压时保持 payload/tag/error，新命令不被接受。POWER 和 Mel 共用本模块内部这一个乘法服务；没有与 FRAME_WIN、FFT 或 NPU 进行跨模块物理共享。延迟是功能仿真指标，不是 STA/Fmax 结论。

## 标识、取消及退休

40-bit tag 为 `{epoch[15:0], frame[6:0], op, index[8:0], write, 6'b0}`。

- POWER 的 index=bin 0～256。
- Mel 读取期间 index=稀疏项 0～492；输出期间 index=band 0～39。读写位区分复用的 index。
- status：0 成功，1 abort，2 存储/tag/算术范围错误，3 非法 frame。
- 每次写入应答接受后才推进；POWER 完成要求 514 个请求/响应，Mel 完成要求 533 个请求/响应。
- soft abort 保持已经展示的请求，不撤回；待存储响应或算术响应到达后停止。响应错误优先于同时 abort。
- CLEAR/LOOKUP/ACC_READ/COMMIT/NEXT 等无在途请求处可直接停止；已部分更新的累加槽不可继续使用，下次 Mel START 会全部重清。
- DONE 背压期间输出稳定，busy START 不排队，late abort 不改变已发布结果。
- common flush/reset 同时清除算子、算术单元及外部 SRAM 响应适配器的 token，不发完成、不清 SRAM、不回滚已提交写。不能只 flush 控制器而留旧响应。
- 不新增硬件 watchdog，任意永久存储阻塞下不保证 soft abort 有界完成。

## 验证映射

| ID | 要求 | 本地测试 |
|---|---|---|
| EC-01 | 两个平方、低/高 32 位乘积及范围检查 | `kws_fe_energy_mac_tb` 独立整数向量，包括 INT32_MIN、32-bit 边界、INT64 溢出 |
| EC-02 | 493 项精确累加、最后贡献和 band 顺序 | dense 257×40 参考生成器，对照 tensor 输出，逐次输出/读回检查 |
| EC-03 | 实际前级数值连接 | `kws_fe_power_mel_tb`：FRAME_WIN → FFT → POWER → Mel，共 232 正常帧 |
| EC-04 | ready/valid、tag、字地址与计数 | 接受事件监视、阻塞稳定性检查、单 outstanding、读写应答守恒 |
| EC-05 | 取消、复位与跨 job 残留 | 用 Mel 遍历全部 11 个活动状态 abort/flush；POWER 算术在途、Mel 写应答在途 reset；每次随后恢复 |
| EC-06 | 存储错误、错误 tag、数值错误、非法 frame | 两种 op 的读/写定向注错、范围错误及 frame101；错误优先于 abort |
| EC-07 | 检查器不空跑 | 修改算术、power、Mel 期望数据和零向量计数的独立副本，要求精准失败 |

源文件和 fixture hash、XSim 版本、种子、命令与结果均由 runner 记录。它们是独立 SV 自检，不等于新增 UVM UVC，也不等于完整 PCM→INT8/分类端到端验证。
