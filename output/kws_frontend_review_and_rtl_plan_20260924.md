# KWS 定点前处理：训练审查与 descriptor 驱动 RTL 方案

日期：2026-09-24。状态：**数值复现通过；模型独立泛化验收 HOLD；硬件方案为待评审设计，未实现 RTL。**

## 1. 结论与首要问题

可以将现有 `FixedPointLogMelFrontend` 用作前处理 RTL 的候选数值参考，但目前不能将配套模型的 97.565725% 当作独立测试集泛化成绩并冻结发布。

本次新执行了完整 3081 条软件复评、22 项专项测试、导出包验签、20 条逐级 golden 重算和独立标量微调度验证。均支持“计算与既有结果可复现”。同时发现当前训练/验证/测试数据发生实际文件重叠，独立数据划分门槛不通过。

建议的计算架构是：**独立 FE descriptor 程序 + 小型宽整数运算核 + FE 本地 SRAM/ROM + 原有 W8A8 NPU**。控制、握手、数值规则及部分模块可复用，但不能把现有 A8/W8 NFU/CIM 不经扩展就当成通用 FFT/Mel 引擎。

第一版保持现有网络 69-op 程序、A8 入口和 16-byte logits 出口，不将 PCM16 假装成原有 A8 输入。暂不设计在线流式音频、AGC、重采样或新的硬件 watchdog。

## 2. 新执行的审查结果

### 2.1 数值与训练配置

| 审查项 | 本轮结果 | 结论边界 |
|---|---|---|
| frozen checkpoint | `phase=frozen`，global epoch=4；deploy_best 与 last 字节一致 | 不代表四轮都在本次历史续训中重新执行 |
| checkpoint SHA-256 | `815afd99d834c040abd3ab9bd28f92502f63da058a11bd01aa5f896927febca2` | 与导出 summary 绑定一致 |
| 前端/network/golden bundle 与 mem | 传递验签通过 | 证明资产一致，不证明数据集独立 |
| 4 个专项测试文件 | 22/22，无跳过、错误或失败 | 并非重跑历史全部 91 项 |
| PCM16 → 定点前端 → INT8 网络 | 3006/3081，97.565725% | 与历史完整混淆矩阵相同 |
| 相同定点输入的 frozen fake-QAT | 3010/3081，97.695553% | 差 -0.129828 个百分点 |
| 整数/fake 预测一致 | 3065/3081，99.480688% | 16 条预测不同，不要求两种模型 bit-exact |
| 导出 golden 重新计算 | 20 条，9 个前端边界、81 个网络边界和 logits 全相等 | 当前软件参考与导出包一致 |
| 独立标量微调度 | 4 条语音 × 首/中/末帧，共 12 帧；27648 个蝶形与 480 个 A8 输出匹配 | 校验地址、复乘舍入、稀疏 Mel 与分片乘法；不是 RTL 仿真 |
| 候选网络 lowering | 仍为 69 个 descriptor | 仅说明拓扑可降低，不等于新 ABI2 镜像编译/RTL 已通过 |

训练方法本身合理：固定点前端没有可学习参数，学生使用真实定点前端 A8 code 的 `q*s` 表示训练，教师使用浮点 log-Mel；梯度只更新网络。固定前端模式锁住入口 scale，禁止 observer 漂移。训练 master weight 与 STE/fake-quant 仍使用浮点，不与整数部署矛盾。

历史文档所称续训收益仅为 3005→3006，即 1 条样本，不能作为显著精度提升的证据。历史 resume 源被同目录 best 覆盖，无法完整恢复启动 checkpoint provenance。

### 2.2 数据划分发现：发布前必须处理

审查按实际 `DeterministicSpeechCommands` seed=0 构建 27390/3093/3081 条 train/valid/test 清单。使用 **类别 + 文件名匹配后逐文件 SHA-256**，没有把不同类别的同名说话人录音混为同一条。

| 两个集合 | 同类别同文件名且文件字节相同 | 其中关键词音频 | 后一个集合关键词总数 |
|---|---:|---:|---:|
| train / valid | 2580 | 2577 | 2577 |
| train / test | 2363 | 2363 | 2567 |
| valid / test | 0 | 0 | 2567 |

这是已确认的当前文件重叠，不只是文件名碰撞。例：两个目录的 `down/022cd682_nohash_0.wav` 均为 SHA-256 `c96897347fbb87c8246bb2fefb438f14dffad3ddca2c1228db4d531f5bf19d8f`。

`train_qat.py` 将配置中的 train_root 直接交给上述 dataset，再增加训练 augmentation，没有再次按官方 valid/test 清单排除文件。checkpoint 保存的训练路径与样本数也与当前目录相符。因此现有数据划分不能支持独立泛化验收。没有历史逐 WAV 哈希，不能断言磁盘从训练日到今天从未变化；这不构成继续认可独立准确率的理由。

本检查尚未全量排查：改名重复、不同 WAV 封装但相同 PCM、同一说话人跨集合、unknown 的源类别/来源、silence 与背景噪声片段共享。因此表中测试重复数是已确认下界。

修复方向（本次未执行）：

1. 不修改旧数据与 checkpoint，另建干净、只读、带 hash 的 split manifest。
2. 使用官方 split 列表并审查 speaker 分组；对音频按 PCM 内容去重，unknown/silence/background 也独立划分。
3. 追查原始 FP32 teacher/source checkpoint 的训练数据。若它也见过这些测试样本，不能仅“清理数据后继续微调旧权重”就声称测试独立；需要干净来源或从头训练。
4. 只用 train 更新权重、valid 选择 checkpoint/方案；test 保留最终评估，另留真实噪声/设备录音验证集。
5. 新模型重新导出 ABI2 镜像与 golden，再跑网络 RTL/UVM。旧 100 条 PASS 仍是旧模型的位精确证据，不升级为新模型结果。

### 2.3 浮点/定点前端差异与位宽

本轮完整测试集比较了同一波形、同一入口 scale 下的浮点前端量化值与定点前端输出：12,447,240 个 A8 值中，10,530,404 个相等（84.600313%），最大差 11 个 code。原测试中“某个随机信号误差不超过 1 code”不能推广到全真实数据。定点版本是确定的独立数值合同，RTL 应逐位匹配它，而非要求与浮点前端全相等。

本轮实测 Mel 最大值为 967,019,456,217,442,996，超过旧文档列举的合成向量约 4.9e17，但仍在 INT64 内。不能靠几个合成样本的最大值把 Mel 缩成较窄数据通路。FFT 实部观测范围约 -5.15e6～5.13e6，log Q20 为 -14,486,739～10,717,919；这些是观测，不是全输入域范围证明。

## 3. 候选前处理的精确步骤

边界：mono PCM16，16 kHz，恰好 16000 samples。短/长 WAV 补零/裁剪属于当前软件装载流程，不隐含新增硬件支持。

| 阶段 | 精确操作 | 输出及重要约束 |
|---|---|---|
| 分帧 | 左右 reflect 256 点，窗长 480，hop 160，共 101 帧 | 边缘点不重复，不使用零 padding 替代 reflect |
| Hamming | PCM16 × 对称 Hamming Q15，RNE 右移 15，sat16 | 窗公式分母 479，不是 periodic window |
| 补零/重排 | 窗后右补 32 个 0；按 9-bit bit reverse 写 FFT 输入 | 补零发生在窗后 |
| FFT | 512 点、9 级 radix-2 DIT，每帧 2304 蝶形 | 每个复乘加完成后 RNE15；每级不缩放；状态 sat32 |
| 功率 | 保留 bin 0～256，`re²+im²` | INT64 Q30；单边谱不乘 2，无除 N 或归一化 |
| Mel | 257-bin 功率乘 40-band HTK Q15 系数，完整累加 | INT64 Q45；norm=None；无额外右移 |
| ln | 加 epsilon Q45，leading exponent + 4096 项 mantissa LUT | 自然对数 Q20，不是 dB/log10/MFCC |
| A8 量化与打包 | `RNE(log_q20 * M, S)`，sat8 | 4040 个 A8；与网络入口 scale/zero-point 绑定 |

没有预加重、AGC、DCT、MFCC、CMVN 等额外算子，不能按常见音频模板擅自加入。

### 3.1 边界地址

帧 `t=0..100` 的窗内位置 `k=0..479`，未映射索引 `j=160*t+k-256`：

```
j < 0          : read PCM[-j]
0 <= j < 16000 : read PCM[j]
j >= 16000    : read PCM[31998-j]
```

首帧读 x[256] 开始的左反射序列；末帧有效窗索引范围为 15744..16223。不能换成另一种库的居中 STFT 窗定位，虽然它也可能输出 101 帧。

### 3.2 不能移动的舍入点

FFT 的四个乘积先组成：`br*wr-bi*wi`、`br*wi+bi*wr`，分别只做一次 RNE15。禁止四个乘积各自舍入后再相加。

twiddle 的 +1 表示为 Q15 的 32767，不是 32768。即使 `k=0`，也不能直接将复乘替换成无损直通，否则会改变现有 golden。

固定常量：epsilon=35184372，ln2_q20=726817，denominator_q20=32706787，M=1233805362，S=47。`denominator_q20` 是独立舍入的 `45*ln(2)*2^20`，不能用 `45*ln2_q20` 代替。

系数/常量在软件导出阶段生成；硬件只读固定整数 ROM。当前浮点 input scale 是绑定元数据，不进入运行时运算。

清理数据后若重训导致入口 scale 改变，应重新生成输出 M/S 和相关模型绑定；Hamming/FFT/Mel/log 的主体仍可保持。因此建议将 M/S 作为受 profile 校验的配置参数，而不是把当前数值永久写死在 RTL 中。

### 3.3 接入现有 NPU 的布局

软件张量为 `[N,1,40,101]`，当前 NPU 的输入流为 WHC：W=101 时间帧、H=40 Mel、C=1。原始特征流 byte offset 为 `t*40+m`。逐帧产生 40 个 A8 正好是 5 个完整 64-bit beat，总计 505 beat，KEEP 全 1，仅最后一拍 LAST。

此处是外部输入流的 packed bytes；不能直接当成 SPAD 物理四 bank 的布局。仍由已有 `abi2_input_loader` 完成 A8/C4 写入。

## 4. 现有资源的可复用程度

| 资源 | 能复用什么 | 不能直接套用什么 |
|---|---|---|
| descriptor/store/preflight/sequencer 思路 | staging/COMMIT、快照、合法性检查、发令、退休、取消规则 | 当前 opcode、engine policy、参数记录/几何不支持 FE；现有网络配置窗口仍固定 full69 |
| AXI-Lite adapter | 原有协议模块的独立实例 | FE 要自己的 CSR decode；不占用现有 reserved hole 而不定义 ABI |
| AXI DMA | burst/4KiB 拆分、单 outstanding、drain、RID/BID 规则的实现 | 只修改长度不够；需要修正下面两个固定 profile 假设 |
| NFU | W8A8 操作继续保留，RNE/异常等设计方法可用 | A8×W8、ACC32 不能直接算 FFT32×Q15 或 Power64×Q15 |
| Macro-CIM | 继续处理网络 dense 运算 | W8/A8/ACC24 不适合精确 FFT32 或 Mel64；拆字节代价与符号/累加语义需要另证明 |
| shared post-op | `log_q20 × M → RNE47 → sat8` 的数值形式兼容 ACC32 输入 | 原实例与网络 command、parameter fetch、SPAD commit/retire 紧耦合；不是裸 64-bit 算术服务 |
| A8 SPAD/input loader | 保留特征输入到网络的成熟路径 | 不把 I32 FFT、I64 Mel 塞入 A8 bank 后期待现有 engine 正确处理 |
| LUT memory | 可复用 ROM 访问规范/模块设计 | 现有 3072 B 已被网络使用；前端 log LUT 本身就需 16384 B |

**DMA 源码已确认的两个限制**：`write_remaining_q` 仅 8 bit，容纳不了 FE 的 505 个输出 beat；`write_padding_fault` 对末拍高 32 bit 强制为零。FE 模式应完整写出特征，不能清零末尾 4 个 A8。

若复用 DMA，建议增加显式输出尾部零 padding profile 参数（网络默认保持 4，FE 为 0），将写总拍计数按容量扩展至至少 9 bit（建议统一 32 bit），并补大小/整拍长度断言。INPUT_BYTES=32000、OUTPUT_BYTES=4040 分别为 4000/505 beat；默认 4040/16 网络实例必须全部回归。这个改动是后续实现事项，本轮没改 RTL。

### 为什么不优先改造 NFU 为所有位宽通用的 ALU

将 FE 并入现有 NFU 会同时牵动 8-bit 数据接口、SPAD、runtime command、packet checker、post-op 和退休计数，大幅扩大验证范围。复用控制架构，不等于必须物理复用每个窄乘法器。

主方案新增一个小型宽整数运算核，在前端所有算子之间时分复用。可复用现有 RNE 算法与检查用例，但第一版不侵入正在稳定运行的 post-op 实例。若后续面积报告确实要求物理共享，可抽取公共 arithmetic service 再由 FE/network 分时使用；需独立验证仲裁、tag、flush 和网络回归。不能预先宣称它会节省面积或提高频率。

## 5. 建议计算微架构

### 5.1 一个共享算术核

- 一路可流水的 32×32→64-bit multiplier，显式支持 signed/unsigned 操作；具体延迟由实现决定，初始微调度以 2-cycle latency、II=1 为目标。
- 64-bit 加减、带 guard 的 overflow 检查；复乘合并临时值保留额外进位位。
- signed RNE shifter，sat16/sat32/sat8 三种明确写回边界。
- log 的 leading-one/规格化/ROM 地址管线，独立小 ROM 服务。
- 所有算子结果均带 job/frame/op/stage/index tag；按 accepted handshake 推进计数。

该配置是 ASIC 友好的时分微架构建议，不是要求使用 FPGA DSP IP。RTL 先保留可综合流水算术接口，综合后再选择标准单元或项目乘法宏。

### 5.2 分算子调度

**FRAME_WIN**：PCM SRAM 读地址产生、乘窗、RNE15/sat16、bitreverse 写 FFT SRAM。32 个零明确写入，不读取上一次任务残留。地址递增/反射由专用 AGU 完成，不每拍通用乘法算地址。

**FFT512**：两个 512×64-bit complex bank set 交替充当源/目的（每个 complex 为 I32 real+I32 imag）。先串行完整执行一个蝶形，再推进下一蝶形；stage 结束并确认全部目的写入后交换 bank。每级 256 蝶形、9 级。避免多蝶形在途时引入复杂 SRAM 冲突和阶段反馈冒险。

单蝶形初始时序预算（同步 SRAM 读 1-cycle、乘法 2-cycle 的假设）：

| 周期范围 | 操作 |
|---|---|
| 0–2 | 两个 complex operand 与 twiddle 请求/接收，锁存 tag |
| 3–6 | 依次发出 4 个乘法，记录独立 product slot |
| 5–8 | 接收乘积，禁止覆盖未消费 slot |
| 9 | 两个复乘 numerator 加减与 guard 检查 |
| 10–11 | RNE15 分级处理 |
| 12–13 | even ± rotated、sat32，锁存两个输出 |
| 14–15 | 写回两个 complex 值 |
| 16–19 | 写完成确认与下一蝶形准备预算 |

这是无背压条件的目标表，不是已测量的 latency。请求未接受或响应等待时，相关 token/地址保持，不能仅靠固定拍号对齐数据。

**POWER**：每个 bin 分两次平方，再做 full-precision 加法，保留 INT64。取 natural-order bin 0..256，不计算额外单边谱倍数。

**MEL_SPARSE**：将固定 257×40 Q15 矩阵转换为按 bin 索引的 `(band, coefficient)` 表，每个 bin 最多两项。只省略数值恰为 0 的项，不近似系数。每帧从 10280 次乘法降为 493 次，40 个累加器保持 INT64，不做中途舍入。单 multiplier 时依次更新两项，不要求双写端口。

Power 的 64-bit 值与 16-bit 正系数可用两次 unsigned32×32 分片：`p=p_lo + (p_hi<<32)`，完整合并 `p_lo*c + ((p_hi*c)<<32)`。合并临时值需要覆盖理论 80-bit 结果或等价高位溢出检查，不能先截 64 bit 再检查。输入高低半字不能误当 signed32。最终允许的 I64 范围必须证明或检测，与软件 overflow 合同一致。

**LOG_RQ_PACK**：对 Mel 加 epsilon，leading exponent、规范化 mantissa、查 4096×32 ROM、求 `e*ln2_q20 + LUT - denominator`；`e*ln2_q20` 可用精确小常量表。log Q20 在缩为 ACC32 前检查高位符号扩展（理论正 I64 域给出远小于 I32 的 log 范围），再复用 multiplier 做 M/S 输出量化，按 frame-major 写特征 buffer。

已有独立标量检查在 12 个真实帧上验证了完整 FFT 舍入顺序、Mel 零项压缩、两半字乘积合并和最终 A8 输出，作为 RTL 微调度的起点；全输入域范围与 RTL 位精确仍需后续门槛。

### 5.3 存储预算

| 存储 | 第一版建议容量 |
|---|---:|
| PCM16 utterance buffer | 16000×2 = 32000 B |
| FFT complex ping/pong | 2×512×8 = 8192 B |
| power buffer（可后续融合省掉） | 257×8 = 2056 B |
| Mel accumulator | 40×8 = 320 B |
| feature buffer | 4040 B |
| 小计数据存储 | 46608 B，约 45.5 KiB |
| Hamming ROM | 960 B |
| twiddle real/imag ROM | 1024 B |
| log LUT | 16384 B |
| 稀疏 Mel ROM | 例如 257×2×24 bit = 1542 B，含 valid/band/coef |

ROM 约 19.5 KiB，另计 descriptor、小常量与 SRAM macro 的粒度/端口开销。不是芯片面积估计。9-bit bit reverse 用接线/地址变换，不需要复制软件 INT64 索引表。

先整段 PCM 缓存，再做 101 帧，利于固定 reflect 规则和错误恢复。后续可用 overlap ring 降 SRAM，但启动/结束 padding 与流式窗口必须另行定义；不在第一版隐式改变算法。

## 6. FE descriptor 方案

采用独立 `FE_PROFILE_PCM16_LOGMEL_V1`，不冒用当前网络 `W8A8_SYM_RNE` 的算子/地址语义。**下述只是逻辑格式提案，尚不分配正式 opcode/CSR 地址。**

FE 程序由固定有界 frame loop 重复以下 5 条 descriptor：

| descriptor | 输入 | 输出 | 内部循环 |
|---|---|---|---|
| FRAME_WIN | PCM16 + Hamming | FFT input | 480 multiply + 32 zero |
| FFT512 | bitreversed complex input | natural-order complex output | 9×256 butterfly |
| POWER | FFT bin 0..256 | power64 | 257 bin |
| MEL_SPARSE | power64 + sparse Q15 table | Mel40×I64 | 493 terms |
| LOG_RQ_PACK | Mel40 + log ROM + M/S | A8 feature40 | 40 bands |

frame_count=101 在 job header 中指定，第一版仅接受该值。PCM LOAD、FEATURE WRITEBACK、DONE 是 job controller 阶段，不需要生成 505 条主机指令。

建议每条 128-bit descriptor：opcode/profile/flags、src/dst buffer、src/dst base、count、coef table ID、parameter record ID、reserved。位域分配待 spec 评审；FE 地址用自己的显式 byte/word 单位，禁止沿用 A8 per-bank address 后改变解释。实际 FFT 512/9-stage 和 RNE15 等由 profile 固定，不允许软件关闭舍入/任意配置越界。

只支持有界线性程序，不支持任意跳转。独立 FE staging/COMMIT/generation；START 冻结程序、ROM/table version、M/S、PCM/output 地址及 job identity。preflight 在发出 PCM DMA 前验证所有 stage 顺序、类型、容量、长度、依赖和地址不重叠。

ROM/模型的 SHA 绑定由 host/exporter/验证完成；第一版硬件只校验可信装载下的版本、容量与配置一致性，不因本方案新增硬件 CRC/SHA 引擎。

每条 op 必须等全部 SRAM 写确认、队列清空后退休。frame 100 的最后 40 个 feature 完成也不等于总线完成；FEATURE_VALID/FE_DONE 在最后写 B 成功且没有遗留 owner 后发布。

此方案复用了 NPU 的“配置描述、硬件内部迭代、共享资源、原子退休”机制，但保持 FE 程序与原有 69-op 程序的 ABI 分离，降低返工范围。

## 7. 与当前 NPU 的分阶段集成

### 第一版：独立 FE job，保留 NPU top 不变

软件提交 FE：DDR PCM16 32000 B，经 FE 运算写 DDR A8 4040 B。FE 的最后 B 与成功完成后，软件将该 A8 地址传给原 `abi2_kws_axi_top`，执行新模型对应的 69-op 网络。两个子任务由 host 记录同一应用 utterance identity，但不伪装成已存在的单一硬件 PCM-to-logits job。

优点：输入接口、错误归属清楚，可先分别验证。额外中间流量是 4040 B 写 + 4040 B 读，且没有网络计算并发资源冲突。FE 使用 AXI-Lite adapter 的新实例及自己的 CSR；DMA 采用前述明确 profile 扩展，默认网络行为必须保留。

### 第二版（独立评审）：片内 A8 交接

去除中间 DDR 往返，将 FE feature buffer 的 505 个 beat 接到既有 core `abi2_input_loader` 的协议中性流接口。需要新 composite wrapper：输入来源选择、PCM read DMA、core START/preflight 与 FE 调度、最终 logits DMA、统一 completion join/abort/flush。

此模式不能只在当前 AXI 顶层接一个 mux 后仍让原 DMA 再读一次 4040 B；也不能让 PCM DMA 和网络 DMA 在同一 ID=0 主接口上无 owner 仲裁地同时 outstanding。推荐整任务串行 owner，FE 读流完全收尾后才交接给网络输出阶段。

### 错误与恢复

- 缺/多 PCM beat、RRESP/RID/RLAST 错误：停止新计算，按既有 owner/drain 规则收尾，不发布可用 feature。
- FE 中途 ABORT：停止发新微操作，排空已接受本地和总线事务，丢弃本任务 feature_valid；不能把部分特征交给 NPU。
- 写错误/BID 错误：已有 DDR 写不回滚，输出 buffer 标记无效，错误只发布一次。
- 共同 reset/flush：清理 FE、DMA、存储接口所有在途 token；不要求擦除整块 SRAM，依靠 epoch/valid 隔离旧数据。
- 不新增 DUT watchdog，missing-RLAST/BID 的共同恢复限制保持；TB 设置有界测试超时。
- 本轮不重新定义现有 D01–D12，也不保证任意跨任务同 ID 陈旧响应可识别。

## 8. 工作量与性能预算

每一秒 utterance 的静态工作量：48480 个窗乘、232704 个蝶形、25957 个 power bin、49793 个非零 Mel 项、4040 个 log/requant。

若四乘法复乘、power 两次平方、Mel 每项两次 32-bit limb 乘法，每次 log 输出一次乘法，共约 **1,134,836 次共享乘法发射**（exponent 常量乘法用精确小表）。这不是总周期，更不是频率保证。

初步预算：FFT 每蝶形 20 cycle，共 4,654,080 cycle；窗/功率/Mel/log、SRAM/控制及搬运余量后，第一版以 **不计任意外部 AXI stall 的约 6M cycle FE 预算**作为微调度目标。100 MHz 仅作换算基准时约 60 ms；没有 STA，不承诺该频率已经收敛。真实一秒语音采集时间、NPU 执行时间、host 开销另计。

用户尚未指定持续音频窗口更新率、允许延迟和面积预算，故这里按“一秒 utterance 离线输入、单任务串行、非 FPGA 专用”设计。若要求每 10 ms 完成新一秒滑窗或持续多路音频，需要重评缓存与并行度。

## 9. 实施与验收顺序

| 阶段 | 工作 | 验收点 |
|---|---|---|
| G0 数据/模型可信度 | 修复 split，审查 teacher 来源，必要时重训 | speaker/PCM/样本无泄漏；独立 valid/test；固定 checkpoint/source hashes |
| G1 数值/FE ABI | 冻结 framing、ROM、舍入、类型、M/S 绑定；descriptor spec | Python/micro-op 每级一致，拒绝非法配置；保留旧候选仅作 bring-up |
| G2 本地 RTL | window、FFT、power、sparse Mel、log/requant 与 SRAM | 所有 9 个前端边界 bit-exact；边界向量、RNE ties、随机 stall、reset/abort |
| G3 模型兼容 | 将新 checkpoint 导出网络 bundle、ABI2 image 与 fixtures | 81→69 lowering、容量/参数/range 审核、packed reference 相等，随后 sample0 深度 RTL |
| G4 FE AXI/系统 | FE DMA/CSR、DDR A8 与现有 NPU 串联 | 32000/4040/16 B 守恒、4KiB、高地址、DMA faults、owner、最终 B/IRQ、跨任务污染 |
| G5 端到端 | 干净数据的 PCM→logits，必要时实现片内交接 | 正常/背压/异常恢复、多个输入连续任务、完整软件集合与分层 RTL 集合 |

G2 必需角落：全零、满幅正负、交替满幅、首/末样本冲激、多频/近静音；首/中/末帧 reflect；twiddle 32767/-32768；复乘负数 half-way；Mel 累加不截断；log 的 2^k 与相邻值、最低 epsilon；feature 最后 4 bytes 非零合法；每一级 backpressure 与 flush 清除旧 valid。

回归要求：改变公共 DMA 后重跑旧网络定向异常/背压以及默认 100-audio；新模型重建自己的 oracle，不能复用旧 logits。FE 的源码/ROM/descriptor/输入/golden、工具版本和结果分别固化。数据集准确率验证与硬件位精确验证分开签核。

**下一步优先建议 G0 + G1。** 先修复模型验收的可信度问题，硬件架构可按本提案继续评审；不因当前污染测试集的准确率通过就启动大规模 RTL 实现或冻结新模型。

## 10. 本轮文件与复现

只新增只读审查脚本和本方案，未修改 RTL、训练数据、checkpoint、既有规范或 UVM。

- 数值复评：[report.json](../build/frontend-review-20260924-154111/report.json)，含环境/源码 SHA、22 项测试、3081 条结果、前端范围；同目录有原始测试日志、逐样本 logits 和数据清单。
- 结构与逐级检查：[report.json](../build/frontend-structure-20260924-154536/report.json)。该报告的 passed 仅表示算术/导出结构检查，不覆盖独立数据集资格。
- 数据重叠：[report.json](../build/frontend-data-split-audit-20260924-154614/report.json)，`independent_split_gate_passed=false`，含每对重复文件的路径和 SHA。
- 候选降低结果：[candidate_lowering.json](../build/frontend-review-20260924-154111/candidate_lowering.json)。
- 脚本：[audit_kws_frontend_candidate.py](../scripts/audit_kws_frontend_candidate.py)、[audit_kws_frontend_structure.py](../scripts/audit_kws_frontend_structure.py)、[audit_kws_dataset_overlap.py](../scripts/audit_kws_dataset_overlap.py)。都使用独立时间戳 build 输出，不覆盖训练资产。

```
E:/miniconda/python.exe -B scripts/audit_kws_frontend_candidate.py
E:/miniconda/python.exe -B scripts/audit_kws_frontend_structure.py
E:/miniconda/python.exe -B scripts/audit_kws_dataset_overlap.py
```

资料根目录 `E:/24212020150/kws soc/qualcomm-kws/bcresnet-main`：`hw_qat/integer_frontend.py`、`train_qat.py`、`data.py`、`evaluate_integer.py`、`docs/kws_e2e_fixed_qat_deployment.md`。当前 NPU 约束来自本仓库 `spec/abi2/kws_npu_abi2.json`、`rtl/v1/abi2_axi/abi2_axi_dma.sv`、`rtl/v1/abi2/abi2_input_loader.sv`、`abi2_nfu_engine.sv`、`abi2_shared_postop.sv` 及当前验证报告。
