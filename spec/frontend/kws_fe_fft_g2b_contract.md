# G2-B：FFT512 本地 RTL 契约

后续范围说明：POWER/Mel 已在 [G2-C 扩展合同](kws_fe_energy_g2c_contract.md) 中实现；本文“属于后续阶段”等描述保留 G2-B 节点语境。

本阶段沿用 `hw_qat_e2e_w8a8/deploy_best.pth`，不重新训练、不更换前处理数值规则。实现位于独立的 `rtl/v1/frontend`，不修改 ABI2 NPU 或现有 UVM。

## 1. 输入、输出与存储布局

`kws_fe_fft512` 一次处理一帧。上层负责 101 帧循环和将来描述符译码。

- START：`cmd_valid_i/cmd_ready_o`，携带 `epoch_i[15:0]`、`frame_i[6:0]`（0～100）、`input_bank_i`。
- 输入：512 个复数 INT32，按 9-bit bit reversal 排列；FRAME_WIN 已提供这种排列。
- 每个 64-bit 存储字：低 32 位实部、高 32 位虚部。
- 输出：512 个自然顺序复数；仅在成功完成后 `result_bank_o` 有效，等于输入 bank 的另一侧。后续 POWER 使用 bin 0～256。
- 使用两个外部 512×64 同步 SRAM bank。端口 `mem_bank_o` 选择 bank，`mem_addr_o` 选择字；该模块不绑定宏单元、不实例化 FPGA IP。
- START 只能在 IDLE 接受；忙时不排队。DONE 为 ready/valid，背压时状态、epoch、frame、result_bank 保持稳定。

## 2. 严格数值语义

9 级 radix-2 DIT，length = 2, 4, …, 512；每级 256 个蝶形。Twiddle 来自冻结 bundle 的 256 对有符号 Q15 系数，而非另行生成的近似表。

```text
rr = RNE((br*wr - bi*wi), 15)
ri = RNE((br*wi + bi*wr), 15)
even_out = (sat32(ar+rr), sat32(ai+ri))
odd_out  = (sat32(ar-rr), sat32(ai-ri))
```

每个乘积保留完整精度；合并后只做一次 ties-to-even 舍入；`rr/ri` 不提前 sat32。最终加减之后才饱和到 INT32。各级不额外缩放；Q15 的正一为 32767，不允许绕过“乘以一”。四个 32×16 乘积分别不超过 48-bit 有符号范围，合并需要最多 49-bit；实现使用 64-bit 寄存器保存数值。

`kws_fe_fft_butterfly` 只有一个蝶形在途，使用一个 `kws_fe_mul32` 服务连续发出四个乘法 beat。这个乘法器内部仍是四个 16×16 部分积，不代表只有一个物理乘法单元。FRAME_WIN 和 FFT 目前分别实例化乘法服务，尚未跨算子共享硬件。

## 3. 蝶形边沿时序

E0 接受蝶形请求，输出无背压时 E15 接受响应；新蝶形最早 E16 接受（启动间隔 16 cycle，不是 II=1）。

| 边沿 | 动作 |
|---|---|
| E0 | 锁存 even、odd、wr、wi、tag |
| E1～E4 | 发出 br×wr、bi×wi、br×wi、bi×wr |
| E5～E8 | 接收四个带 slot tag 的乘积 |
| E9 | 实部减法、虚部加法，保存 numerator |
| E10 | numerator 转绝对值，保存符号 |
| E11 | 固定右移 15 位、ties-to-even 进位 |
| E12 | 恢复符号，保持 64-bit rotation |
| E13 | even ± rotation |
| E14 | sat32 并置响应有效 |
| E15 | 下游最早接收响应 |

保持响应时不会接收新请求；共同 flush 清除蝶形和内部乘法器 token。原有 G2-A 通用 RNE/sat 单元不用于复数旋转，避免错误地提前 sat32。

## 4. SRAM 握手、tag 与级间屏障

每个蝶形顺序执行 read-A → read-B → butterfly → write-A → write-B。所有操作单 outstanding。

40-bit memory tag：`{epoch[15:0], frame[6:0], stage[3:0], butterfly[7:0], slot, write, 3'b0}`；stage = 1～9，slot = 0/1。返回必须带同一个 tag，读、写响应都检查错误及 tag。

写请求接受表示写入可以已经提交；写响应接受才表示该操作已退休。**每一级 512 次写操作全部应答后** 才交换源/目的 bank；第九级最后一个写应答后才可完成。成功一帧必须恰好 4608 次读 + 4608 次写，以及 9216 个响应。

## 5. 取消、复位与异常

状态码沿用 G2-A：0 成功、1 中止、2 内存/响应 tag 错误、3 非法 frame。

- soft abort 不撤销已经展示的 ready/valid 请求；即使尚未被接受，也保持直到接受并应答。当前算术请求同样排空后退出。
- 在无在途工作的 ADDRESS/NEXT 状态，可以直接中止；其他响应检查中，error/tag mismatch 优先于 abort。
- soft abort 后两个 bank 都可能含部分结果，上层必须重新执行 FRAME_WIN/装载完整输入，不能恢复被中止的 FFT。
- RESULT 期间 late abort 不改变已经形成的完成状态。
- common flush/reset 必须同时送往 FFT、内部算术服务和外部 SRAM 响应适配器；它们丢弃 token，不擦除 SRAM，也不回滚已经提交的写入。flush 不产生 DONE。
- 非法 frame 在访存之前拒绝；存储服务若永不接受/返回响应，soft abort 也会等待。这里没有新增硬件 watchdog。

## 6. 验证及范围边界

`scripts/prepare_kws_fe_fft.py` 使用与 RTL magnitude 路径不同的有符号 floor quotient/remainder 标量 RNE，生成所有 9 级全 512 点 oracle；并对最终有效 257 bins 与原 tensor 前处理双向实虚部分比较。系数、源码、fixture 均有 hash。

`kws_fe_fft_butterfly_tb`：INT32 极值、舍入中点两侧、正负 ties-to-even、随机四操作数、提前饱和反例、tag、15-cycle 延迟、响应背压以及各状态 flush/reset。

`kws_fe_fft512_tb`：真实 FRAME_WIN RTL 写 SRAM → FFT RTL → 两 bank 同步 SRAM；逐次检查地址/tag/写数据、逐级屏障及最终 512 字读回。覆盖双输入 bank、232 个正常帧、有界随机背压、12 个调度状态的 abort/flush、算术及写应答处 reset、A/B 读写错误及错误 tag、非法 frame、忙时 START 和 held DONE。

错误注入后的恢复帧重新装入非零随机 PCM 对应的 window 输入。该部分不是重复 PCM→FRAME_WIN 流程；正常 232 帧才是两个 RTL 算子的完整串联。

独立自检 SV 不等于 UVM 功能覆盖率；功能仿真 10 ns 时钟不等于通过 100 MHz STA。当前没有 synthesis/PPA/STA 结论。POWER/Mel/log/requant、描述符执行器及 AXI 接入属于后续阶段。
