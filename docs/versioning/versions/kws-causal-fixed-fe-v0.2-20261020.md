# kws-causal-fixed-fe-v0.2-20261020

状态：**因果RTL、固定FE校准、完整验证/测试集、实时PCM功能、检查器负例、综合测量及独立恢复已完成**。
实施分支 `codex/causal-rtl-v1`；基于同轮v0.1因果RTL，未改旧release或源交付包。
本地交接标签为`kws-causal-fixed-fe-v0.2-20261020`；不包含产品触发指标或物理签核，
未推送远端。标签解析实际最终提交号；独立恢复的代码提交及证据见第7节。

## 1. 已批准路线和版本身份

用户明确选择保留现有FE硬件、使用可用音频重新校准模型，必要时微调。
本轮沿用固定点Hamming FE全部系数与输出requant，将网络input scale精确设为
`0.1087835505604744`。原full seed0 checkpoint权重及BN统计不变，未训练或微调。
模型ID=`0x43414631`（CAF1），program ID=`0x43465031`（CFP1），ABI2.1。

| 资产 | SHA-256 |
|---|---|
| canonical manifest | `0a08ced66af652da63d5cfa58b5e909d2057f7e46df3333be3454003ded6a77c` |
| golden manifest | `34b922c00bb15e9feac4121d695dd0cd29faf063868b4d968270007e0be850a1` |
| image | `471da8c85136cfe378605ca193ec355638417b87976414cd76b085f0c76af41f` |
| schedule | `500423b0d59b9b02c6f51ecd397f355fbf75f3b6149d0c26a22d2eb67a612be0` |
| sample0 fixture | `124a8b7b8aa437dc16c8a2daffe8509c92be817a138dfd1e4cf936f8e1d94d74` |

资产根目录 `build/kws_causal_fe_v1/`：`bundle_r1/`、`program_r1/`、
`model_fixture_r1/`、`stream_r1/`；lowering为`lowering_r1.json`。
exporter保留默认v0.1导出的逐字节行为，新校准必须显式传`--calibration`。

## 2. 数据与校准

数据来自用户提供的GSC v0.01目录，独立索引见`data_index/`。
64,727个WAV完成原文件/PCM SHA和格式审计；speech依官方列表划分，
跨划分说话者及重复语音PCM交集均为0。

| 用途 | 条数 | 规则 |
|---|---:|---|
| train | 22246 | 全部关键词；unknown固定分层抽样；silence纯零 |
| calibration | 960 | 仅train，80/类；关键词覆盖80位说话者 |
| validation | 3093 | 不参与scale选择，用于决定是否需要微调 |
| official_test | 3081 | 冻结模型后一次最终测量 |

主silence沿用源augment=False的纯零协议，重复条目只有一个独立波形；
背景诊断按源WAV分组4/1/1隔离，单独记录，不加入主准确率分母。
v1验证/测试与源v2训练无同名文件或说话者交集，但分别与源v2验证/测试有历史交集；
原checkpoint曾用v2验证集选优。因此这是本地v1适配协议，不称全新独立benchmark。
源v2 WAV缺失，不能证明同名历史文件的原始字节相同。

固定FE先产生真实A8，再以A8×固定scale输入原FP32因果模型，观察81个输出边界。
三遍训练数据分别统计范围、4096-bin直方图及选定scale的实际误差/裁剪；
按确定性MSE阈值搜索选scale，不用validation/test拟合。重新导出所有bias、
requant、SSN与LUT。12条每类首条训练样本仅生成数值golden。

## 3. 实际结果

| 项目 | 结果 |
|---|---|
| 校准 | 960条、81边界完成；`calibration_r1/calibration.json` |
| v0.1兼容性 | 不传calibration时canonical/golden manifest逐字节不变 |
| 新finite | 12条、5,023,056 descriptor A8、223,008 PRE_LUT、144 logits零差异 |
| continuous软件 | 360/173帧分别260/73判决，全列/PRE_LUT/GAP/logits零差异 |
| 边界软件 | 首判决100/full-context216、回绕、STOP/ABORT/重启/历史拒绝通过 |
| 快速评估器 | float64仅精确承载有范围证明的整数MAC；signed INT64后处理 |
| 独立交叉 | 新旧模型各12类样本、81节点、5,246,064值与任意精度oracle零差异 |

完整3093条validation使用相同固定FE A8输入：

| 网络 | 正确/总数 | 样本准确率 |
|---|---:|---:|
| v0.1 characterization | 2953/3093 | 95.4737% |
| v0.2固定FE校准 | 2966/3093 | 95.8940% |
| 原checkpoint FP32 | 2964/3093 | 95.8293% |

新旧整数模型与FP32的分类分歧分别20和42条。当前证据支持先冻结校准模型，
本轮不微调；不将2条样本差异宣称为统计显著优于浮点。
完整confusion、逐样本logits和发生requant的边界裁剪统计见
`validation_evaluation_r1/report.json`及`outputs.npz`。
这里不引用源模型96.237%的v2结果，也不声明连续唤醒FAR/FRR。

冻结上述模型后，对3,081条official_test进行一次最终测量；未用测试集重新选scale、
参数、checkpoint或训练轮次：

| 网络 | 正确/总数 | 样本准确率 |
|---|---:|---:|
| v0.1 characterization | 2967/3081 | 96.2999% |
| v0.2固定FE校准 | 2969/3081 | 96.3648% |
| 原checkpoint FP32 | 2970/3081 | 96.3973% |

新整数模型比FP32少正确1条，准确率差为0.0325个百分点；
与FP32分类不同22条，不能将正确数差当作逐条一致。
该比较支持本轮保留校准参数、不开展微调，不等于已获得用户产品精度门槛。
报告、完整confusion和逐样本输出为`test_evaluation_r1/report.json`与`outputs.npz`；
模型/source/cache/索引哈希均在报告中，执行期间源码未变。

独立NPU top使用新CAF1 ROM重新综合，报告为`sta_npu_r1/summary.json`：
40ns、xc7a100tcsg324-1，LUT primitive 24,129、寄存器11,944、
DSP 91、15 RAMB36 +16 RAMB18。setup WNS 17.995ns，
hold WHS -0.389ns（1,748端点），寄存器间hold slack 0.095ns。
零latch/blackbox；这是临时I/O预算下的布局布线前估计，不宣称物理时序收敛。

组合`kws_pcm_stream_top`同样使用CAF1 ROM和40ns约束完成综合：
25,014 Slice LUT（29,644 LUT primitive）、16,615寄存器、95 DSP、
18 RAMB36+21 RAMB18（28.5个36Kb等效块）。setup WNS 17.995ns，
hold WHS -0.389ns（1,746端点），寄存器间hold slack 0.090ns。
零latch/blackbox、零工具error/critical warning；输入源码执行期间未变。
报告为`sta_pcm_r1/summary.json`，已含FE，不含外部Macro模拟阵列；
临时I/O条件与未进行布局布线的限制同样适用，不能因setup为正就称物理时序通过。

真实PCM选取验证集的原始16kHz、单声道PCM16文件，按down→go→yes直接拼接，
各16,000采样，不重采样、不裁剪、不增益处理。`pcm_real_r2/source.json`记录来源与SHA；
生成的48,000采样输入SHA为
`40801e681bba32406fccf0836dda3dd8068951efa85d893c55a003f383072103`。
`stream_pcm_r2/`与`stream_r1/`具有相同CAF1模型和schedule，前者包含299帧、
199组logits的实际音频fixture。三秒输入用于越过n216完整历史边界；早期两秒r1输入
只有199帧、99组结果，均处于startup阶段，仍保留其生成记录。
连续混合词窗口用于数值及服务能力验收，不将每个滑窗强行赋予一个词标签作为准确率。

新G4首次尝试`rtl_feature_r1/`在启动EDA前失败：独立engine bench不包含profile头，
runner漏冻结显式选择的ROM，随后身份复核发现文件缺失。修复为无论bench是否引用
profile均冻结已认证ROM；新增此情形回归用例。`final_runner_tests_r1/report.json`
记录25项runner/campaign/PCM审计测试通过。原失败快照和日志保留，不计RTL成功或失败。

CAF1完整特征域RTL已实际通过，子run
`build/kws-stream-rtl-20261020-223125-d5b53ed2/report.json`：
360帧输出260组、重启后173帧输出73组、另8帧重启无结果。
比较2,263,212个descriptor A8、99,544个PRE_LUT值、17,312个GAP INT32及333组logits，
零差异；输出背压873周期，总周期27,261,747，最长每帧50,866周期。
第一段360帧实际Macro program=477,440、compute=59,920；
第二段173帧分别226,112与28,691。这是新CAF1模型的实际运行，不继承CAU1报告。
`rtl_feature_r2/campaign.json`六步全部通过：计算引擎、状态存储、控制器、
完整网络，以及实际命中的`COLUMN mismatch`和`PRE_LUT mismatch`数值故障注入。
PCM验收继续单独记录，特征域PASS不自动代替真实音频链路。

PCM MODE1实际通过，子run
`build/kws-stream-rtl-20261020-225545-6552fb20/report.json`：
7项会话边界、部分特征包abort与3个discarded beats；两次7帧重启及一次1帧短会话
合计比较62,640个列字节、480个GAP INT32。此模式有意没有logits，
不当作完整音频分类验收；已发布logits的abort和25MHz连续采样另跑MODE2/3。

MODE2也已通过，子run`build/kws-stream-rtl-20261020-225743-b1be98e4/report.json`：
仅输入16,224个采样，实际提交101帧并产生1组12字节logits；
在第一拍被背压保持时ABORT，再分别接受两拍，结果未撤回或改变。
比较421,788个列字节及3,232个GAP INT32；实际Macro program=129,344、
compute=16,667。该模式快速送样并主动施加背压，不能用其cycle时延替代16kHz实测。

最终检查器审查修复了`audit_negative`的验收漏洞：仅出现目标Fatal不足以通过，
还必须证明编译/展开正常、XSim完成且未超时/中断/崩溃、日志与进程记录SHA一致。
故意Fatal允许XSim返回0或1；其他异常退出不计预期失败。
原CAF1的COLUMN/PRE_LUT两条真实负例用新规则复核通过，原始冻结报告不改写。
`checker_audit_tests_r2/`记录相关27项通过。更早的组合测试22项中20项通过，
两项Windows进程清理因`taskkill`拒绝访问失败；只对这两项在允许清理测试自建PID
的权限下复测，`checker_audit_tests_r3/`记录2/2通过。失败、源码及复测记录均保留。
上述修订仅涉及测试工具，不改变DUT、已有TB或PCM运行的冻结源码。

MODE3实际通过，子run`build/kws-stream-rtl-20261020-230729-34b96346/report.json`；
外层`pcm_rtl_r1/report.json`三种模式全部通过。25MHz、绝对16kHz送样节拍，
48,000个采样不分段、不重启，产生299帧特征和199组logits，比较1,251,012列字节、
9,568个GAP INT32和2,388个logit字节，零差异。采样deadline miss=0，
最大采样等待1周期；startup结果116组、完整历史83组。
实际Macro program=395,456、compute=49,733，与逐descriptor静态计数一致。
这证明本次三秒用例的连续服务和数值正确性，不把有限演示写成无限时长证明。

| MODE3实测边沿（25MHz，40ns/cycle） | 周期 | 时间 |
|---|---:|---:|
| 首笔PCM接受→首组logits有效 | 25,480,189 | 1.01920756 s |
| 首笔PCM→第16,224个必需采样接受，按下两项分解 | 25,348,438 | 1.01393752 s |
| 必需采样前沿→第100帧最后feature beat接受 | 80,909 | 3.23636 ms |
| 最后feature beat→首logits有效 | 50,842 | 2.03368 ms |
| 首logits有效→首拍握手 | 1 | 40 ns |
| 首拍握手→结果包末拍握手 | 1 | 40 ns |
| 后续结果包末拍→末拍间隔范围 | 249,998～250,005 | 9.99992～10.00020 ms |
| 首笔PCM→首个完整历史结果包完成 | 54,480,197 | 2.17920788 s |
| NPU单帧最大执行周期 | 50,854 | 2.03416 ms |
| 特征提交间隔最大值 | 250,000 | 10 ms |

首PCM前的会话arming另为3,381周期；模型装载也不包含在首PCM延迟中。
输出间隔含本用例的有界输出背压，不能将末拍握手时间改写成每组首次valid时间。
完整可复查汇总为`acceptance_summary_r1/summary.json`，
SHA=`3b5a7f008f79abd968ef1bede86f1a663be5606b5c1f614ee9e96c8d8a3caff2`。
它核对原报告与日志SHA、48份共同STA/PCM DUT来源和当前源码；另有
`review_r1/git_source_byte_audit.json`确认47份Git源码blob与仿真逐字节相同，
第48份为独立冻结的CAF1 ROM。测试于北京时间2026-10-20 23:59:54结束，
归档与恢复跨至2026-10-21；版本名保留本轮启动日期。

第11.3节剩余检查器负例也已实际完成，`checker_negatives_r2/report.json`
SHA=`f1fc6eb1b12a8d6214a9f438404f4e7a29494da70c77873b444dd80acdab2ad5`：

| 故意破坏的观察值 | 实际命中的原检查器 | 子运行 |
|---|---|---|
| GAP首个预期INT32的bit0 | `GAP INT32 mismatch frame=0 channel=0` | `build/kws-stream-rtl-20261020-235958-cdf7de9c/` |
| 首logit预期字节的bit0 | `LOGIT mismatch decision=0 byte=0` | `build/kws-stream-rtl-20261021-000025-551f7d6c/` |
| 独立wrapper强制首输出window_end错误 | `output metadata mismatch beat=0 end=4294967295` | `build/kws-stream-rtl-20261021-000434-def50345/` |

三例均编译/展开/仿真实际完成，无超时或中断；子run保留故意失败状态，
外层只有在准确命中预期Fatal后才判通过。147份受保护源码和正常fixture末尾复核
全部不变；未修改生产DUT或原TB。最初r1在EDA前因审计修订被替代，
标记`superseded_before_simulation`并保留，不能计为真实失败/通过运行。

FE检查器沿用历史真实负例，子run
`build/kws-stream-rtl-20261015-023956-b2822c65/report.json`，
其19份FE/TB源码与当前完全相同，19源码和5个fixture归档SHA核对通过。
该证据明确是未改FE的历史同源码验证，不称本次CAF1重跑；
本次COLUMN/PRE_LUT及新增GAP/logit/window五类则均实际在CAF1上执行。

## 4. 复现

恢复对应release资产后，可用如下明确参数运行新模型：

```powershell
python tools/export_kws_causal_w8a8_bundle.py --calibration build/kws_causal_fe_v1/calibration_r1/calibration.json --out-dir build/causal-fixed-fe-export-rerun
python scripts/run_kws_causal_feature_validation.py --bundle build/kws_causal_fe_v1/bundle_r1 --image build/kws_causal_fe_v1/program_r1/model_image.bin --manifest build/kws_causal_fe_v1/program_r1/manifest.json --lowering build/kws_causal_fe_v1/lowering_r1.json --model-fixture build/kws_causal_fe_v1/model_fixture_r1 --stream-dir build/kws_causal_fe_v1/stream_r1 --stage G4
```

完整导出和软件闭环命令、日志与87项资产哈希见`asset_pipeline_r1/`。
所有重跑输出使用新目录；源音频在仓库外，不随模型release复制。

## 5. 容量、计算量和带宽口径

`review_r1/resource_ledger.json`逐项核对实例参数和25份来源文件SHA，
不能用state store模块的缺省8192 entries代替本次top传入的2635 entries。

| 项目 | 本版数值 |
|---|---:|
| NPU模型RAM banks容量 | 44,032 B，实际镜像有效数据37,136 B |
| NPU state RAM | 4×2635=10,540 B |
| 其中历史/最新列/C4补齐 | 5,712 / 4,228 / 600 B |
| CIM/NFU局部权重缓存 | 512 / 816 B |
| NPU RAM数组合计 | 55,900 B |
| FE PCM ring/scratch/Mel累加RAM | 2,048 / 4,096 / 320 B |
| FE+NPU RAM数组合计 | 62,364 B（60.9023 KiB） |
| 稳态网络名义MAC | 24,956/帧，100帧/s时2,495,600/s |
| 首判决前每帧网络名义MAC | 24,572（尚不执行384-MAC的FC） |
| 稳态Macro接口命令 | program 1,344/帧、compute 167/帧 |
| 稳态有效state写payload | 4,228 B/帧，422,800 B/s |

RAM数组合计排除ROM、packet/control寄存器与外部Macro阵列；GAP sum/work
各128 B寄存器另计。FPGA BRAM容量/粒度与逻辑数组字节不可互换。
MAC是网络数学计算量，不包括FE FFT/Mel、标量后处理，也不等于Macro命令数或耗能。
本版仍保留原网络通道和算子结构；不能把因果化等同于MAC数量减少。

在100帧/s的稳态，Macro program总线16 B/命令，compute输入64 B/命令、
结果24 B/命令，对应2,150,400 / 1,068,800 / 400,800 B/s；包含补齐lane。
这属于由接口宽度和命令数推导的总线payload，不代表内部SRAM读取量或模拟阵列带宽。
PCM输入32,000 B/s，FE→NPU有效特征4,000 B/s，输出有效logits1,200 B/s；
两拍64-bit结果包占用1,600 B/s总线payload。
尚无各state/model/parameter/LUT/FE SRAM端口的完整accepted byte计数，
因此本版不提供虚构的“总内部读写带宽”或功耗数字。

## 6. 完成范围和后续工作

本轮目标是现有网络的因果执行与固定FE适配，不新增SoC接口或触发策略：

- 明确选择CAF1 ROM、image和fixture后运行因果网络；仓库旧ROM默认路径继续支持回归。
- 模型精度结果是有限101帧分类；连续PCM用于逐位、生命周期和输入服务能力验收。
- 阈值、迟滞、冷却时间、FAR/FRR和误唤醒/小时需要后续独立检测协议及数据。
- CPU可控的流式SoC wrapper、CSR/IRQ/DMA/队列按其独立设计推进，未在本轮实现。
- SRAM/Macro物理接口、布局布线、hold修复和功耗测量仍需目标器件与实际边界条件。

原v2音频/训练环境复现与本次用户选定的v0.01固定FE适配是不同任务；
后者已经有完整validation/test，前者缺失的数据不会被这份成绩替代。
最终产品精度门槛尚未由用户设定，不据此扩大本版准确率结论。

## 7. 归档与恢复

正式归档为
[`releases/kws-causal-fixed-fe-v0.2-20261020/`](../../../releases/kws-causal-fixed-fe-v0.2-20261020/README.md)，
共3,753文件、617,532,829 B原始数据、171,033,092 B ZIP；
三份互斥清单的并集与顶层总清单一致，全部`verify --check-worktree`通过。

| 子包 | 文件数 | ZIP字节 | ZIP SHA-256 |
|---|---:|---:|---|
| model-assets | 860 | 66,824,158 | `ccd92e6d25113b702cd9e20b8706168a746f52fb2e7c9e53db6f14baa0e43108` |
| rtl-evidence | 1505 | 55,833,663 | `400c413399a2f00ae12275e9bd19cb6acd80f1e52fcb1461526f9c7570055876` |
| checker-evidence | 1388 | 48,375,271 | `4c76213fff1c59dd94a7a8332e72c3aeb5a5e8d4f0cc392bb93e8f58611e7b96` |

原始WAV集合在仓库外；校准/评估特征cache、两份生成PCM WAV、所有必要模型与
成功/失败日志及冻结源码均在归档中。四个被snapshot manifest明确绑定的`.pyc`
作为小量证据例外保留；模拟器缓存、波形和DCP不属于恢复输入。
先恢复v0.1参数来源，再依次恢复本版三个子包；命令见release README及版本管理说明。
v0.1历史归档及标签保持不动，CAF1使用独立release和新标签。

首次独立恢复基于`e1f43a39860bb8b2a2867f9b1bed414195aeb8ba`，四包
verify/restore/check-worktree、ABI生成检查、12条finite及3项比较器测试均通过；
历史源码身份审核发现`tb/v1/stream/pcm_files.f`被Git从CRLF转换为LF。
54项来源中仅此文件的原字节不同；47份DUT及CAF1 ROM均保持逐字节一致，
54项规范化LF后的内容也全部相同。首次[失败报告](../evidence/causal_v1/recovery_v02_20261021_4d1aca0fa582/report.json)
与[逐项诊断](../evidence/causal_v1/recovery_v02_line_endings_20261021.json)保留。

修复仅为该filelist增加精确的Git原字节保留属性，并将已经用于仿真的原始CRLF字节
纳入新提交；不修改文件内容语义、DUT、release或原报告，也不放宽恢复审核条件。
修复提交为`58beded14092255545767c26fd2daf3f5c44e707`。基于该提交新建
`build/recovery-causal-v0.2-r1-20261021`，严格复验25步全部通过：

- 四包合计6,241文件恢复，恢复前后全部归档及逐文件检查通过。
- ABI生成物检查通过；重新执行12条finite，5,023,056个descriptor A8、
  223,008个PRE_LUT值及144个logits零差异；byte-flip命中，3项比较器测试通过。
- 恢复后的MODE3历史记录54份来源全部原字节匹配；47份Git DUT blob、
  CAF1 ROM及STA共同48份DUT一致，三个补充checker负例重新审核通过。
- checkout初末clean，HEAD、所有release及3,284个tracked文件均未改变。

[第二轮恢复报告](../evidence/causal_v1/recovery_v02_20261021_0539419721c3/report.json)
SHA-256=`2a471fe797d0aaf307e281f10e4f7cb7c2a80cabd220f94865214c8132ac5c03`。
原驱动脚本及56份证据文件的字节大小/SHA一并保存。此轮重新执行的是有限样例及
软件检查；PCM、STA和RTL负例复核恢复出的历史证据，没有重跑EDA或准确率。
最终交接提交只补文档和恢复证据，生产RTL、模型与release保持上述已验证身份。
