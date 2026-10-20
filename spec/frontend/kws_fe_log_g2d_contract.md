# G2-D：固定 log LUT、INT8 requant 与输出布局

后续进展：G2-E 已增加本地硬件描述符检查与 101 帧任务调度，见 [G2-E 合同](kws_fe_job_g2e_contract.md)。下文保留 G2-D 当时的实现/验证边界，不将其历史测试追溯改称硬件整任务验证。

冻结配置对应 `hw_qat_e2e_w8a8/deploy_best.pth`；没有更换 checkpoint，也没有变更已确定的前处理算式。

## 1. 标量数值契约

`kws_fe_log_quant` 每次处理一个非负 INT64 Mel 累加值。

```text
x = mel + 35184372
e = floor(log2(x))
index = (x >> (e-12)) - 4096
log_q20 = e*726817 + LUT[index] - 32706787
product = signed32(log_q20) * 1233805362
code = sat8(RNE(product, 47))
```

LUT 为冻结 bundle 的 4096 个整数，运行时无浮点计算。指数偏置表 `e*726817-32706787` 是固定整数恒等变换，不是重新近似 ln2 或 log。

合法标量输入：`0 <= mel <= 2^63-1-35184372`。加 epsilon 使用 **65-bit** 中间值；负数编码或相加达到/超过 2^63，返回 error=1、log/code/saturated=0，不访问 LUT。合法输入始终有 x>=35184372，因此指数范围是 25～62，只需要右归一化，无需低指数左移路径。

输出 log 为有符号 Q20 INT32，code 为 8-bit 二补码，zero point=0。保留既有 RNE ties-to-even、sat8 顺序，不能提前截断乘积。

本固定 profile 的有效标量代码范围为 -127～115，不会触发 sat8：冻结表单调且跨指数边界单调，合法输入端点对应 log_q20=-14486739 和 13082620。不能为追求“饱和命中”而放宽本模块数值合同。通用 RNE/sat 原语的正负饱和及舍入中点由原 G2-A 算术测试独立覆盖。

## 2. 流水结构及延迟

一个标量在途，无背压合法输入从 E0 接受到 E21 响应接受；非法输入最早 E2 响应接受。合法请求 II=22，非 II=1。结果背压时稳定，不能接受新请求。

| 边沿 | 操作 |
|---|---|
| E0 | 65-bit 加 epsilon、锁存符号与 tag |
| E1 | 检查输入/和的范围，初始化指数搜索 |
| E2～E7 | 按 32/16/8/4/2/1 六步寄存搜索指数 |
| E8 | 归一化右移，寄存 12-bit LUT 索引 |
| E9 | 同步读 mantissa LUT 和指数偏置表 |
| E10 | 相加得到 log_q20 |
| E11 | 向 mul32 发出 log×固定 M |
| E15 | 接受 64-bit 乘积 |
| E16 | 向既有 RNE/sat 单元发出 shift=47、width=8 请求 |
| E20 | 接受 INT8 结果，保存 code/saturated/error |
| E21 | 下游最早接受标量响应 |

指数搜索、归一化、ROM、log 合成、乘法和舍入各自隔离寄存器边界。这里没有 MCP/false-path 放宽，也没有综合面积或时序通过结论。ROM 是可综合常量表，不依赖运行目录中的 `$readmemh`。

## 3. 单帧访存接口

`kws_fe_log_frame` 一次处理 band 0～39；上层负责 101 帧循环及未来 canonical opcode 5 译码。命令带 epoch16、frame7，合法 frame=0～100，忙时不接收第二条命令。

本地单 outstanding memory 服务：

| space | write | 地址单位 | 数据含义 |
|---|---|---|---|
| 0 | 0 | **64-bit 字地址** 0～39 | 读一个 INT64 Mel 累加值 |
| 1 | 1 | **字节地址** `40*frame+band` | 写一个 INT8；写数据宽度 8 bit |

上层适配器不能把两种地址单位混用。写目的地址最大为 4039；输入 frame101 在访存前拒绝。首版每帧执行 40 次读、40 次写、80 个响应；byte address 在 START 预计算，之后每个成功 band 退休时递增。

40-bit tag：`{epoch[15:0], frame[6:0], band[5:0], write, 10'b0}`。返回读写 tag 都要匹配。共享存储端口所有权只有在前一算子 DONE 且响应排空后才允许切换。

40×101 特征按 **time-major / WHC** 存储：byte offset = 40*time + band。软件 tensor 是 `[N,1,40,101]`，不能直接按 tensor 的默认 band-major 内存顺序发送；参考生成器明确取 `tensor[0,0,:,time]`。

未来 AXI 打包需将这些字节组成 505 个 64-bit beat；本阶段不实现打包器、DDR DMA 或最后 B 响应收尾。本地 frame DONE 不能直接代替对外 FE_DONE；后者必须等待完整任务和最终 DMA/B 响应退休，遵守既定 AXI 生命周期规则。

## 4. 异常与完成

status=0 成功、1 abort、2 存储/tag/数值范围错误、3 非法 frame；不是对现有 NPU CSR 错误码的修改。

- 已经展示的 ready/valid 请求不因 soft abort 撤回；等待其接受及响应后停止。
- 标量算术在途时，soft abort 等待其响应；响应错误优先于同时 abort。
- 写应答后才推进 band；最后一个字节写应答后才可产生成功 DONE。
- 输出 SRAM 中先前已写字节不会回滚；中止/错误的帧不可当作有效特征。
- DONE 被背压时 epoch/frame/status 保持，busy START 不排队，late abort 不改已发布结果。
- common reset/flush 同时作用于帧控制器、log/乘法/RNE 单元及外部 SRAM 响应适配器。取消在途 token，不发旧完成、不擦 SRAM、不回滚已提交写。
- 不新增硬件 watchdog；存储无限阻塞时不保证 soft abort 有界返回。

## 5. 验证范围

| ID | 要求 | 测试与检查 |
|---|---|---|
| LD-01 | 整数 log 与固定 requant 一致 | 独立 Python bit_length + signed floor/remainder RNE，交叉比较冻结 tensor |
| LD-02 | ROM 和指数边界 | 全 4096 个 LUT 索引、指数 25～62；LUT 边界与二次幂前后 ±1 |
| LD-03 | 非法输入拒绝 | 负 INT64 编码、加 epsilon 后溢出、合法最大值 |
| LD-04 | 有效时序和取消 | 标量合法21/非法2 cycle；15 个非 IDLE 状态 flush/reset；响应背压 |
| LD-05 | 真正算子串联 | PCM SRAM→FRAME_WIN→FFT→POWER→Mel→log/requant→8-bit 特征 SRAM；232 帧 |
| LD-06 | 完整字节布局 | 随机 PCM、真实语音各一条完整101帧；各4040字节读回，跨样本覆盖旧值 |
| LD-07 | 帧控制和异常 | 7 个活动状态 abort/flush，算术/写应答 reset，读写 error/tag error，非法 frame |
| LD-08 | 检查器可信度 | 改错标量、Q20 log、INT8 期望值以及清零检查数，要求精准失败 |

算子链由 **测试台** 发令和切换 SRAM 所有权。该验证不能被表述为已实现硬件描述符 sequencer、AXI 完整任务或 PCM→NPU 分类；独立 SV 自检也不是 UVM 新增功能覆盖率。恢复场景用冻结 Mel 中间结果装载，不冒称重新执行了 PCM 全链。
