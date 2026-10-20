# 因果迁移的 FE 域差异与 G5 门禁

日期：2026-10-20。状态：**差异审计完成；未修改 FE 系数或 RTL，G5 未通过。**

本记录解释为何“特征域因果 RTL 逐位正确”不能直接推出“实际 PCM 识别率已闭环”。
源模型在 GSC v2 的浮点 LogMel 上训练；当前硬件前端有自己的固定点契约。
双方都输出 40×101 特征，不足以证明它们是同一输入分布。

## 1. 当前可核实的来源

- [源 LogMel 定义](../../algorithm/causal_review_1019/project/t/a/rtl/v1/research/qualcomm_bcresnet/utils.py)
  的 `LogMel` 只显式传入 sample_rate=16000、hop160、win480、FFT512、40 Mel bands；
  随后执行 `log(Mel + 1e-6)`。
- [源训练数据加载](../../algorithm/causal_review_1019/project/t/a/rtl/v1/research/bcresnet_setup/train_causal.py)
  使用 `torchaudio.load(..., backend='soundfile')`，检查单声道、16 kHz、长度不超过
  16000；不足一秒的 WAV 右侧补零到 16000，静音样例直接构造全零。
- [训练配置](../../algorithm/causal_review_1019/runtime/runs/gscv2_causal_full_seed0/config.json)
  记录 torch/torchaudio 2.7.1+cu118。
- [固定前端 manifest](../../kws-stream-eval-20261013/bundle/frontend_alternate/frontend/manifest.json)
  定义整数 FFT/Mel/log/quantization，完整文件和 tensor payload 均受哈希绑定。
- [连续前端契约](../../spec/frontend/kws_fe_continuous_contract.md)
  定义实际持续输入时的窗口、STOP 和样本归属。

本机实际可运行环境为 torch/torchaudio 2.10.0+cpu。使用与源代码相同的显式
构造参数，检查得到下表的“当前环境观测”。这不是对原 2.7.1 环境的完整恢复证明。
可复核观测及上述文件 SHA 位于
[fe_environment_probe_r1.json](../../build/kws_causal_v1/fe_environment_probe_r1.json)；
正式交接时应随父版本归档，不能仅依赖可清理的 build 目录。

## 2. 已识别差异

| 项目 | 源训练代码及当前环境观测 | 当前固定点/连续 FE | 迁移含义 |
|---|---|---|---|
| 采样率/步长/FFT/Mel | 16 kHz / 160 / 512 / 40 | 相同 | 只证明维度和节拍相符 |
| 窗函数 | 未显式设置；2.10 实例匹配 periodic Hann | symmetric Hamming，periodic=false，Q15 | 窗系数显著不同，不能用输出 scale 修复 |
| 窗在 FFT 帧的位置 | 2.10 STFT 将短于 FFT 的窗口两侧各补16个零 | 480点加窗后右侧补32个零 | 同一 f 的480样本窗位置相差16个样本 |
| 480点窗索引 | 按当前 STFT 规则推导为 `[160f−240,160f+239]` | `[160f−256,160f+223]` | 此为窗口索引推导；最小采样就绪条件还需单独证明 |
| center/padding | 当前环境 center=true、reflect | 连续路径仅 session 左边界 reflect；不补右尾 | finite clip 与 continuous STOP 不可直接逐帧等同 |
| power/归一化 | 当前环境 power=2、normalized=false、onesided=true | 未归一化512点DFT、257bins，整数中间舍入 | 概念相符，字节精确还需量化误差分析 |
| Mel | 当前环境 HTK、0–8000 Hz、norm=None | HTK、0–8000 Hz、无归一化、Q15系数 | 系数生成精度及逐项累加舍入仍可能不同 |
| log | `ln(Mel+1e-6)`，浮点 | Q45 Mel+整数epsilon，Q20近似log，4096-entry LUT | 需逐阶段误差报告 |
| PCM幅值 | loader 的浮点 waveform；源代码未显式设置 normalize | PCM16；float adapter 定义 sat16(RNE(waveform×32768)) | 必须验证 WAV dtype、峰值和截断，不能直接 reinterpret |
| 网络 A8 scale | 源因果 input scale约0.10878354921115665 | 当前FE约0.1087835505604744 | 接近不等于系数/窗口/最终A8一致 |

第一帧是否仍需257个已接收样本，必须由最终窗口和左反射实现重新推导，不能仅从
浮点 STFT 数学式复制 ready 条件。当前连续 FE 的257样本启动界维持不变。

## 3. 数据情况及可进行的测试

用户确认未找到原 GSC v2 WAV，并提供：

```text
E:\24212020150\kws soc\qualcomm-kws\bcresnet-main\data_2\speech_commands_v0.01\
```

该目录可用于独立标识的 PCM 联调、FE 差异测量和跨版本数据实验。
原960条校准列表中880条非静音，仅480条在此目录存在同名文件；源交付缺少
每条 WAV 内容哈希，不能凭同名认定这些是完整原校准数据，更不能把480条替代960条
并声称复现原 v2 校准。

当前因果 ABI 导出仅为 `characterization_not_accuracy_qualified`：

- 使用源模型已有可对应边界的训练 Q/DQ scales。
- 25个新增 ABI 专用边界采用解析范围，并未在测试样例上拟合。
- 随包8条输入全为 down，只有少量功能样例；不构成12类分类精度或连续检测评估。

## 4. 推荐下一阶段

1. 将训练 FE 的所有默认项转为显式参数；先恢复原环境或通过原始系数/输出证据证明
   候选定义一致。记录窗、Mel coefficients、输入归一化和软件版本的 SHA。
2. 从用户 v1 目录选择固定、有类标签的独立样本清单，保存 WAV SHA；
   标明其用途是跨前端差异实验，不用于替代原 v2 测试成绩。
3. 同一 PCM 分别通过冻结训练 FE 和当前固定 FE，逐阶段记录 frame/window/
   FFT/power/Mel/log/A8，以及网络各边界的误差、饱和比例和类别变化。
4. 先产出证据，再选择以下受控路径：
   - **前端匹配路径**：新建训练定义匹配的固定点 FE profile，同步 ROM、oracle、
     范围证明和模型绑定。原非因果 FE profile 保持可恢复。
   - **硬件前端适配路径**：保持现有固定 FE，以明确训练数据重新校准或微调模型，
     使用新模型版本。这涉及新的训练/精度目标，需要用户决定。
5. 用实际 DUT FE→DUT NPU 连线生成结果；finite 与 continuous 分别有独立期望，
   不通过直接灌入 golden 特征冒充 PCM 路径完成。

## 5. 已完成的有界 v1 PCM A/B 实验

执行工具：[compare_kws_causal_pcm_domains.py](../../tools/compare_kws_causal_pcm_domains.py)。
结果：[pcm_domain_ab_r1/report.json](../../build/kws_causal_v1/pcm_domain_ab_r1/report.json)。
完整 PCM、两路 log-Mel/A8 特征和 logits 保存于同目录 `comparison_arrays.npz`，
report 绑定其 SHA，并记录工具、oracle、模型 manifest、FE tables、类别索引及逐 WAV SHA。
这些证据需要随版本归档，不能依赖 build 永久存在。

本次在用户提供的 **Speech Commands v0.01** 中，对 down/go/left/no/off/on/right/
stop/up/yes 每类按文件名顺序选前两条满足单声道、16 kHz、PCM16、恰好16000样本的
WAV，共20条。选择规则在计算网络输出前确定；没有按结果挑选样例。
类别顺序来自源 `train.json`，其 SHA 已与模型 manifest 中的训练索引 SHA 核对。
它是有界域差异实验，不是测试集准确率；没有 unknown/silence 类样例，也不保证与
原训练集隔离。

两路输入都使用同一个未修改的因果 ABI 特征域整数网络和 finite 101帧定义：

- A：本机 torch/torchaudio **2.10.0+cpu**，显式 periodic Hann、center/reflect、
  HTK/no-normalization、`ln(Mel+1e-6)`，再使用因果 input scale 做 A8 RNE/saturation。
  这是源训练代码在当前环境下的候选前端，**不是原2.7.1环境的恢复证明**。
- B：当前固定点 Hamming FE 的现有表和整数 oracle，保留既有输出 requant。
  批量 oracle 的首条真实 PCM 还与 `FrontendExecutor` 微操作 oracle 核对，
  4040个 A8 值全部一致；此项不替代 DUT 仿真。

| 指标 | 本次20条结果 |
|---|---:|
| 输入 A8 比较值数 | 80,800 |
| 输入 A8 不同值 | 55,221（68.3428%） |
| 输入 A8 平均/最大绝对误差 | 1.477735 / 81 |
| log-Mel 平均/最大绝对误差 | 0.160810 / 8.802517 |
| logits A8 不同值 | 103 / 240 |
| logits A8 平均/最大绝对误差 | 0.479167 / 3 |
| 两路最终分类分歧 | 0 / 20 |
| 与目录类别相符的样例数 | 两路均19 / 20 |
| 输入 A8 裁剪或落在饱和端点的值 | 两路均0 |

同一条 `stop/0132a06d_nohash_0.wav` 在两路都判为 `_silence_`。
19/20只能描述这20条样例，不能换写成“模型准确率95%”，更不能据此确认 G5。

本次证据显示：固定 FE 与候选训练 FE 的输入域差异确实存在，即便这20条最终类别
相同，43%左右的 logit 元素已变化。因此不能把 FE 等价视作完成，也不能从这20条
推断必须重训。下一步仍应先冻结 FE 目标：若要延续原训练定义，应完成原环境身份
确认后建立匹配 FE profile；若要固定现有硬件 FE，应另行定义可用训练数据、校准和
精度目标，再决定校准或微调。此实验没有修改模型、FE 系数、RTL，也没有进行训练
或校准；finite 右反射结果不作为 continuous STOP、链路延迟或唤醒 FAR/FRR 的证据。

首次工具运行在取中间 capture 时遇到键名拼写错误，未产生数值结果；
修正为已有 oracle 的 `frontend.07.log_mel_q20_int64` 后，本节报告对应的运行完成。
失败记录保留在
[pcm_domain_ab_attempt1_failed.json](../../build/kws_causal_v1/pcm_domain_ab_attempt1_failed.json)。

## 6. 用户已选择的实施路线

2026-10-20，用户明确选择“保留现有 FE 硬件，用可用音频重新校准模型，必要时微调”。
因此后续以现有固定 FE 的系数、输出量化和精确 input scale 为输入合同；
不再等待用户在修改 Hann FE 与保持 Hamming FE 之间选择。
新 GSC v1 校准、验证和测试划分及模型资产另建版本，不覆盖本次 A/B 或原 v2 证据。
是否需要微调由校准后的独立验证结果决定；未获得新模型完整准确率之前不声明精度门禁通过。

本轮后续已完成固定FE校准：仅使用v0.01训练划分960条音频，重建81个边界scale及
全部硬件参数。3,093条validation上CAF1整数模型95.8940%、同FE浮点95.8293%；
冻结后3,081条test分别96.3648%、96.3973%。本轮不微调，源权重/BN/FE保持不动。
上述结果与本文件初步20条A/B实验属于不同模型版本，证据、数据划分限制和PCM状态见
[固定FE v0.2记录](../versioning/versions/kws-causal-fixed-fe-v0.2-20261020.md)。

## 7. 必须保留的门禁

| 门禁 | 当前状态 |
|---|---|
| 新因果 A8 特征域图与 packed 数值闭环 | 见对应 finite/continuous 数值报告；与FE无关 |
| 原 2.7.1 训练 FE 全部默认参数与系数身份 | 尚未完整冻结 |
| 新 ABI 边界的训练集校准 | v0.01训练划分完成；完整validation/test已测量，不借用v2成绩 |
| 原 v2 精度复现 | 缺原 v2 WAV，未通过；用户已选择可用v0.01适配路线 |
| 最终 PCM FE profile 选择、系数和 RTL | 已选择并保留现有固定FE；CAF1模型适配完成，实际链路验收见v0.2记录 |
| 实际 PCM DUT 链路逐位及有限识别评估 | v0.2另有完整validation/test及真实3秒PCM DUT证据；不由本20条审计代证 |
| 连续唤醒 FAR/FRR、阈值/迟滞/冷却 | 未定义，不沿用离线分类准确率 |

按用户选择，v0.2已完成固定FE适配和PCM功能闭环；原Hann/v2复现仍保留未完成状态，
不再作为所选固定FE路线的隐含前置。连续检测协议和产品精度门槛仍未设定，
不能写成“完整因果PCM唤醒产品已签核”或“保持了源模型96.237%准确率”。
