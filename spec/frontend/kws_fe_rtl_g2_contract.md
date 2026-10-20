# FE G2-A：已选定模型的本地 RTL 合同

范围说明：本文保留 G2-A 节点的合同和范围陈述；后续新增的 FFT512 实现及验证见 [G2-B 扩展合同](kws_fe_fft_g2b_contract.md)。下文“FFT 尚未实现”指 G2-A 当时的范围，不代表最新状态。

本文件覆盖 2026-09-24/25 FE 草案中“等待新模型重训”的推进前提：按用户决定，固定 `hw_qat_e2e_w8a8/deploy_best.pth`，不再推进重训或重复模型资格比较。旧报告是历史记录，不覆写其哈希与结论范围。

checkpoint SHA256：`815afd99d834c040abd3ab9bd28f92502f63da058a11bd01aa5f896927febca2`。
输入 scale=0.1087835505604744，zero point=0，M=1233805362，S=47；运行态只用整数。数值公式、ROM、舍入点沿用 `kws_fe_contract_v0_1.md`。

## 范围与实现入口

本节点实现 `rtl/v1/frontend/` 下的共享算术原语、同步存储适配、固定 Hamming ROM、单帧 FRAME_WIN 引擎。
这是未来 FE sequencer 使用的一个本地算子，不是完整 FE descriptor decoder；101 帧循环由上层调度，当前测试台逐帧发令。FFT/Power/Mel/log、CSR/AXI 和 PCM-to-logits 总控尚未实现。
目标为通用可综合 RTL，不依赖 Xilinx FFT/DSP IP。XSim 2021.1 仅用作仿真工具。未以 RTL 仿真宣称面积或 100 MHz 时序通过。

## 配置与内存

- `kws_fe_frame_win` 接受 epoch16 + frame7；frame=0..100 合法，101..127 返回 BAD_FRAME 且不访问存储。
- 输入 PCM 已由可信上层完整装载16000点；本算子不证明装载完整性。sample store 的 `locked_i` 在计算/持有结果期间禁止 loader 写。
- Hamming 480×16 是从已冻结 serialized ROM 导入的 RTL 常量表；不是运行时浮点生成。窗口输出后补32个零。
- 每帧写512×64 workspace，低32位是有符号扩展的 real，高32位 imag=0。目标地址为9位 bit reversal；禁止复用上一帧尾零。
- 同步 SRAM 接口一次一个在途请求，读/写/错误均返回带tag响应。请求接受边沿提交写入，随后响应确认；同步读取也在该边沿捕获数据。
- 已接受写入不因 abort/reset/flush 回滚。SRAM数据不复位；消费者仅可使用成功退休的帧，禁止读取未写入/已取消任务的数据。
- `kws_fe_sram_sp` 是可替换的便携单口存储实现，不是已选择的 ASIC SRAM macro；真实宏适配必须满足同样的响应协议。

## 逐边沿流水合同

乘法器与 RNE 单元都采用四个寄存边界。假设无背压，输入在 E0 接受，输出在 E3 后有效，可于 E4 接受，输入到输出接受相隔4个周期；流水可每周期接受一个新输入。

| 边沿 | `kws_fe_mul32` | `kws_fe_rne_sat` |
|---|---|---|
| E0 | signed/unsigned解释、幅值/符号/tag | INT64幅值/符号、shift、目的宽度/tag |
| E1 | 四个16×16无符号部分积 | 商、余数、half阈值 |
| E2 | 全精度64位部分积合并 | ties-to-even进位 |
| E3 | 符号恢复、输出寄存 | 符号恢复、sat8/16/32及错误输出 |

输出valid且ready=0时，全流水冻结，数据/tag保持；flush清valid，不要求复位每个数据寄存器。它是一个时分共享32×32算术服务，其实现用四个16×16部分积，不代表只占一个物理乘法单元。
RNE shift=0..63；width编码0/1/2为8/16/32，3返回error=1、data=0。负值按幅值舍入再恢复符号，覆盖INT64_MIN。

FRAME_WIN首版一次只发一个sample及其算术/写回链路，不承诺每周期一个窗点。每个点：sample request/response → multiply request/response → RNE request/response → workspace write/ack；最后一项写ack返回后才能退休。后续FFT可直接使用相同算术原语，但尚无FFT RTL调用者。

## 取消、错误和退休

tag={epoch[15:0],frame[6:0],index[8:0]}，每个响应校验tag。payload与tag只在valid&&ready接受时推进。
soft abort不撤回已对外呈现但被阻塞的请求：完成该请求/响应收尾后停止；因此依赖存储最终给予响应，不能在无限背压下保证有界退出。没有硬件watchdog。
返回status：0 OK、1 ABORTED、2 memory/tag error、3 BAD_FRAME。响应错误优先于同时取消；已发布的结果保持到done_ready，late abort不修改它。该本地status不是现有ABI2 CSR错误编码。
共同reset/flush必须同时作用于引擎、算术、sample store及workspace适配器。它取消所有本地在途响应，不发旧任务完成；下次任务用新epoch。不允许只flush引擎却让存储返回旧响应。

## 后续 AXI 接入约束收口

新的 `tools/kws_fe_deployment.py` 在历史host合同之上固定选定M/S，并采用已批准D05规则：`base+length <= 2^64-1`，不接受exclusive end=2^64。历史v0.1工具保留只为复现，不作为后续部署入口。
FE写505个完整beat，最后8字节都有效；现有DMA写8位总计数和末4字节padding规则需以后受控参数化，当前节点未修改DMA。
内部compute result与最终FE_DONE必须分离；最终FE_DONE等待最后B和owner收尾。AXI取消的keep=0,last=1终止token不是PCM数据。首版FE和NPU是DDR串联的两个job，不声称已实现单个硬件PCM-to-logits job。

## 本阶段检查与证据边界

- 算术：独立Python整数oracle、全部shift、signed/unsigned极值、正负ties、各目的宽度/非法宽度、无背压边沿延迟、随机背压、满流水flush/reset。
- 存储：地址边界、写确认、同步读、响应保持、flush/reset不回滚已提交写入。
- FRAME_WIN：8类合成边界+4条既有真实语音，全部101帧；检查reflect地址、ROM/PCM读数、所有512个写入及tag、首中末帧存储回读。
- 生命周期：9个处理状态分别soft abort和共同flush，随后不重载PCM完整恢复；在途reset；读/写错误和tag错误；非法帧；busy装载禁止；完成背压/late abort。
- 原ABI2 RTL和UVM文件前后哈希保护；独立build目录。以上是本地SV自检测试，不计作UVM覆盖率或完整FE/STA签核。
