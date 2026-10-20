# KWS FE v0.1：数值与 descriptor 准备合同

日期：2026-09-24。状态：**可执行 host 草案，不是已实现/冻结的硬件 ABI**。

本文件落实 `output/kws_frontend_review_and_rtl_plan_20260924.md` 的 G1 准备部分。
独立命名空间；不改变 ABI2 opcode、CSR、69-op 网络、DMA 或 UVM。
编解码和 preflight：`tools/kws_fe_contract.py`；测试：`scripts/test_kws_fe_preparation.py`。
机器可读字段表由 `schema()` 产生，审计脚本保存为 `descriptor_schema.json`。

## 1. 模型资格与数值 profile 分开管理

- 现有固定前处理候选仅作数值 bring-up，不能因旧测试集准确率高而视为独立数据集验收通过。
- 本 profile 的 ROM 来自既有 serialized frontend bundle；运行时不用 float 重建系数。
- ROM 哈希由 host/exporter 检查；本阶段不增加硬件 checksum/watchdog。
- 候选参数 `M=1233805362, S=47, input_scale=0.1087835505604744, zero_point=0` 不是未来新训练模型的强制量化参数。
- 新模型必须将 checkpoint、数据 manifest、网络 input_scale、FE M/S、ROM 和网络 image 的 SHA 一起绑定。硬件仅检查 M/S 数值合法，不能判断其是否与模型 scale 匹配。

## 2. 数值边界

输入是 little-endian 单声道 PCM16，16 kHz、恰好 16000 点。短音频补零/长音频截断由数据准备或 host 完成，不是 FE 隐式能力。

| 阶段 | 精确计算与输出 |
|---|---|
| framing | `t=0..100,k=0..479,j=160*t+k-256`；负数地址映射 `-j`，`j>=16000` 映射 `31998-j`，其余不变 |
| window | symmetric Hamming480（分母479）的固定 Q15 ROM；`sat16(RNE(pcm*h,15))`；尾部补32个零；写 FFT 时做9-bit bit-reverse |
| FFT512 | radix-2 DIT，9级，每级256蝶形；每级不缩放，输出自然序；保留0..256 bin |
| complex rotation | `rr=RNE(br*wr-bi*wi,15)`，`ri=RNE(br*wi+bi*wr,15)`；先全精度加减，再一次RNE，不对单项乘法分别舍入 |
| butterfly | `sat32(ar±rr)`、`sat32(ai±ri)`，每级各输出定义饱和；Q15的+1是32767，禁止直接当恒等旋转优化 |
| power | `re*re+im*im`，非负 INT64/Q30；不除512、不将单边频谱乘2 |
| Mel | 257×40 HTK、norm=None、非负Q15；固定表493个非零项，每bin最多2个；完整累加INT64/Q45，中途不舍入 |
| log | `v=mel+35184372`；`e=floor(log2(v))`；提取leading-one后12位，不足时左移补0，低位截断；`log_q20=e*726817+LUT[index]-32706787` |
| output | `sat8(RNE(log_q20*M,S))`；M为正signed32，S为0..63；zero_point=0 |

`32706787` 是独立量化的 `45*ln(2)`，不能替换为 `45*726817`。
RNE 是有符号 round-to-nearest ties-to-even；负数不是简单加偏置后算术右移。
没有 AGC、pre-emphasis、重采样、DCT/MFCC 或额外归一化。

输出 tensor 逻辑形状 `[1,1,40,101]`，传给 NPU 的 byte offset 为 `40*t+m`（WHC次序），共4040 B。
AXI64共505beat，最后一拍8字节均有效，允许末4字节非零；不能继承旧 logits 专用末4字节置零规则。

## 3. 位宽与全输入范围证明

共享原语采用32×32→64（显式有符号/无符号模式），加减/重组处保留 guard。
窗乘有符号32足够；复乘16×32单项signed48，双项加减signed49足够，统一64实现。
蝶形加减先扩展，饱和后写signed32。平方非负64。Mel64×16用两个unsigned32 limb乘法重组，保留80-bit临时值或等价carry校验后再存64；不得先截断。
log用signed32（由下面范围证明），log×M用signed64。不得根据真实语音观测最大值缩减位宽。

`range_proof()` 针对序列化ROM，以整数不等式覆盖**所有允许的 PCM16 输入**：

1. 每个窗后样本绝对值≤对应非负 Hamming Q15 系数，因此初始全512点复向量 L2 norm≤`ceil(sqrt(sum(h[k]^2)))=452105`。
2. ROM校验每个复twiddle norm≤32769/32768。每个旋转分量的RNE误差≤1/2，256个旋转两分量合计L2误差≤sqrt(128)。
3. 一蝶形级的整体变换得到 `B_next <= sqrt(2)*rho*B + 16`；使用 `sqrt(2)<=46341/32768` 并向上取整。饱和不会增大向量范数。
4. 9级后整体L2上界10233740，所有bin平方和≤104729434387600；任一分量远小于2^30，符合软件power保护条件。
5. 非负Mel系数最大值乘上述全频功率和，得到每band及软件保守overflow检查的上界3414598478773310400；加epsilon仍小于2^63。
6. 保守log绝对值≤32706787；即使M=2^31−1，乘积≤70237290228412189，小于2^63。

这是特定已校验ROM/profile的算术范围证明，不是RTL形式验证，不保证改变ROM后仍成立。改变表必须重新跑检查。

## 4. 128-bit descriptor 编码草案

每条16 B，little-endian。以下opcode仅在FE-v0.1中暂定；没有占用当前ABI2编码。

| bits | 字段 | 规则 |
|---|---|---|
| 7:0 | opcode | 1 FRAME_WIN，2 FFT512，3 POWER，4 MEL_SPARSE，5 LOG_RQ_PACK |
| 15:8 | profile | 1 |
| 23:16 | flags | bit0 LAST；仅最后一条为1，其余位0 |
| 27:24 / 31:28 | src / dst | buffer ID：0 PCM，1 complex ping-pong workspace，2 power，3 Mel，4 feature |
| 47:32 / 63:48 | src_base / dst_base | buffer内byte offset；第一版全部0，非0拒绝 |
| 79:64 | count | 下表固定值，含义由opcode指定，不是DMA byte count |
| 87:80 | table | 0无、1窗、2twiddle、3sparseMel、4log |
| 95:88 | param | 仅LOG为1，引用job快照M/S；其他0 |
| 127:96 | reserved | 必须0 |

| op | src→dst | count | table | param | flags |
|---|---|---:|---:|---:|---:|
| FRAME_WIN | 0→1 | 480 | 1 | 0 | 0 |
| FFT512 | 1→1 | 512 | 2 | 0 | 0 |
| POWER | 1→2 | 257 | 0 | 0 | 0 |
| MEL_SPARSE | 2→3 | 493 | 3 | 0 | 0 |
| LOG_RQ_PACK | 3→4 | 40 | 4 | 1 | 1 |

固定5条、80 B程序，内部重复101帧。buffer1的512×complex32双bank交替由FFT内部控制，不将每级bank暴露为descriptor。
PCM地址偏移使用framing公式，feature写偏移使用`40*t+m`。LAST只表示一帧程序末尾，不是整个AXI任务完成。
没有跳转、任意stride、可配置FFT长度、原地跨类型alias。强制canonical程序让第一版非法配置空间可穷举检查。

## 5. Job、预检查与退休

暂定独立FE CSR staging→COMMIT→generation→START快照；**尚未分配CSR地址、状态/error数值编码或完成RTL**。
快照包括程序、profile/ROM版本、M/S、PCM/feature地址、长度、frame_count、job identity/epoch。

DMA前拒绝：非80 B程序、任何字段不匹配、frame_count非101、PCM非32000 B、feature非4040 B、M/S超界、零地址、不满足8-byte对齐、64-bit地址区间回绕、源/目的区间重叠。
两个区间首尾相邻合法，end为exclusive，最后有效byte可为2^64−1。物理可访问性由系统集成额外检查，本host checker不代表已完成地址权限验证。

每个被接受微操作携带epoch/frame/op/stage/index，数据与tag同使能前进；valid&&ready为唯一接受事件；stall时payload/tag保持。
原语与SRAM实际延迟在G2微调度中逐边沿定义，本阶段不捏造已验证cycle表。
op退休条件为所有结果写确认、无pending乘法/SRAM token。最后Mel项必须进入sum后，LOG才能读取。
FE_DONE/FEATURE_VALID等待最后写B成功且owner排空；不是看到最后A8就完成。
ABORT/flush不擦全SRAM，清valid/epoch并按既有总线owner/drain规则收尾。写入DDR不回滚，失败buffer不可消费。
不新增硬件watchdog；missing-RLAST恢复限制继续保留：没有可确认结束的响应时，不能保证自主排空重用，必要时系统共同reset。

## 6. 验证追踪与阶段边界

| ID | 检查 | 本阶段状态 |
|---|---|---|
| FE-DATA-01 | 原始数据→官方split→speaker/PCM隔离、manifest固定与源hash复查 | 准备工具/独立审计执行，见阶段报告 |
| FE-CFG-01 | 编解码、80B程序、640位逐位突变全拒绝 | host单测，不是RTL非法配置测试 |
| FE-CFG-02 | 长度、保留位、M/S、地址回绕/相邻/重叠 | host单测 |
| FE-NUM-01 | 全101帧reflect，正负RNE ties | host单测 |
| FE-NUM-02 | ROM哈希、全输入算术范围证明、满幅/冲激/随机向量 | 审计脚本执行，见报告 |
| FE-NUM-03 | 9边界、descriptor驱动功能micro-op逐级等价 | 2026-09-25：40条输入、全部9边界通过；真实RTL逐周期微调度仍待完成 |
| FE-RTL-01 | 原语边沿延迟、随机stall、reset/abort、最后累加项 | G2待实现 |
| FE-AXI-01 | 4000/505beat守恒、4KiB、最后B、错误/owner/drain | G4待实现 |
| FE-E2E-01 | 干净数据新模型PCM→logits、旧ABI2回归 | G3/G5待实现 |

不将Python单测数量算作UVM覆盖率；不将新manifest生成成功算作新模型准确率验收。

2026-09-25补充证据：`tools/kws_fe_executor.py` 按descriptor解码执行固定frame loop，独立计算窗乘、ping-pong FFT、power、sparse Mel、log/requant与WHC打包。
验收报告见 `output/kws_clean_training_and_fe_executor_20260925.md`。蝶形在软件中是一条功能micro-op，内部统计4个32×32乘法，不表示RTL单cycle完成。
逻辑暂停只验证生成器暂停时不推进计算；取消发生在micro-op边界，未模拟总线排空或正在返回的SRAM/乘法流水事务。G2/G4相应检查继续保留。
