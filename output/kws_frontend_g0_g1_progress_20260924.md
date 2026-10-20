# KWS 前处理 G0/G1 准备阶段报告

日期：2026-09-24。范围：按已批准方案，推进数据划分整改、teacher来源审查、FE数值/descriptor可执行草案。

## 1. 阶段结论

**数据划分候选已建立并复核，FE数值范围与host合同测试通过；尚未完成新模型训练，也没有修改/验证FE生产RTL。**

| 工作项 | 结果 | 限定 |
|---|---|---|
| 原始语音扫描 | 64721条 | 原始30类目录；不读旧train_12class作为训练集来源 |
| 新train/valid/test | 22056 / 3080 / 3035 | 共28171条，12类各集合均非空 |
| speaker跨集合重叠 | 0 | speech含unknown，按_nohash_前缀识别 |
| 有效PCM跨集合重叠 | 0 | mono16k PCM16，补零/截断后16000点的SHA |
| 同集合重复PCM | 421条进入quarantine | train328、valid20、test73；没有删原文件 |
| 最终manifest全量复核 | 28171/28171通过 | 重新读实际WAV或源噪声，重算有效PCM |
| 数据adapter冒烟 | 36/36通过 | 每个集合每个类别一个样本，返回[1,16000]和正确label |
| 准备层单元测试 | 18/18通过 | 含640位置逐位descriptor突变、RNE、地址、数据隔离、可重复构建 |
| FE边界向量 | 8类×101帧=808帧 | 使用现有integer frontend golden，未跑RTL |
| 独立scalar Mel/log/requant | 32320/32320 A8值一致 | 包括两个32-bit limb重组，不能称为独立FFT全链路验证 |
| 全PCM16输入位宽检查 | 通过 | 固定ROM的保守数学范围证明，不是RTL形式验证 |
| 新模型准确率/新teacher | 未完成/未建立 | 旧97.5657%不能当干净测试集准确率 |
| FE RTL/UVM | 本轮未修改 | G2及后续仍待实施 |

这是 **G0的数据准备子节点 + G1合同草案子节点**，不是G0/G1全部关闭。

## 2. 新数据策略与限制

源目录：`E:/24212020150/kws soc/qualcomm-kws/bcresnet-main/data/speech_commands_v0.01`。
只扫描原始30个word目录，使用当地随数据保存的 `validation_list.txt` / `testing_list.txt`；记录其SHA，没有声称本轮重新下载并验证官方压缩包。

1. speech按两个列表分配valid/test，剩余train。speaker跨集合或PCM跨集合/跨词冲突会整组隔离，绝不将eval样本搬回train。此次原始目录未发现这两类冲突；421条全是同集合同词PCM重复。
2. 同集合相同PCM保留按relative_path排序第一条，其他记录在quarantine.json；原文件保持不变。
3. 10个关键词全量保留去重后的样本；unknown取其余20词，按relative_path SHA稳定排序，每集合取`ceil(keyword_count/10)`。
4. silence同样取上述数量，使用固定背景录音、确定性1秒crop、Q15增益328..3277。生成过程保存来源/偏移/增益/PCM SHA，不另复制WAV。
5. 背景录音按source file隔离，以下分配是本轮**可复现候选策略**：

| 集合 | 仅可使用的噪声来源 |
|---|---|
| train | doing_the_dishes.wav、dude_miaowing.wav |
| valid | exercise_bike.wav、pink_noise.wav |
| test | running_tap.wav、white_noise.wav |

训练augmentation只能使用train的源噪声，不能枚举旧目录全部6个噪声文件。valid/test无随机augmentation。
该划分更强调noise-source隔离，但每集合只有2个背景源，噪声域/类别难度会不同；不能据此宣称广泛噪声鲁棒性。

**这是自定义source-disjoint 12类基准，不是原3081条test set。** 不允许将未来3035条test准确率与旧3081条数字直接当作同基准提升；报告必须标注manifest SHA、样本数及每类指标。

### 数据定位与固定身份

- [manifest.json](../build/kws-clean-data-20260924-173015/manifest.json)
- [source_inventory.json](../build/kws-clean-data-20260924-173015/source_inventory.json)
- [quarantine.json](../build/kws-clean-data-20260924-173015/quarantine.json)
- [生成报告](../build/kws-clean-data-20260924-173015/report.json)

manifest SHA256：`e965110818eae43a97fcefb3fa687346c759021a9d77988b773483c0daab9698`。
path字段是当前机器绝对路径，因此目录迁移需要显式重新发布manifest/哈希；不能静默改路径然后沿用旧SHA。

`tools/kws_clean_dataset.py::ManifestDataset` 在读取样本时检查源WAV SHA及有效PCM SHA。初始化要求传入expected manifest SHA、12类映射及完整counts匹配。
**adapter已经可用，但尚未接入原hw_qat/train_qat.py。** 直接运行旧训练命令仍可能使用旧目录和旧source checkpoint，不能认为已修复那个训练入口。

## 3. Teacher来源结论与新训练约束

现有源checkpoint：

`E:/24212020150/kws soc/qualcomm-kws/bcresnet-main/bcresnet_v1_tau1.0_best_1118.pth`

SHA256：`a11238ba0a6250195b1aa5cbb12169b72f6fd155a7f50b4219fc9b0a7bb28a77`。
本轮torch.load检查为OrderedDict，所有entry均为Tensor，没有训练配置、manifest或数据身份元数据。无法证明它从干净数据训练得到。

旧utils中的SplitDataset调用本身先分split再生成12class，并非能直接定性为“该调用把全部原始类复制到train”。另有保留已有目录、valid fallback copy等历史数据管理风险，但不能在没有历史运行记录时把某条代码定为污染原因。
确定证据仍是上一轮旧目录中的WAV SHA重叠，以及当前训练loader不做split过滤。**原因未完全溯源，不影响旧模型独立数据验收保持HOLD。**

默认后续路线：在新manifest上随机初始化新FP32 teacher，独立新输出目录；不加载旧source权重、不resume旧QAT、不用旧teacher logits蒸馏。随后新teacher→W8A8 QAT→固定FE适配→纯整数评估。
共享网络拓扑/算子代码是允许的，继承来源不清的learned weights不是。

新训练入口尚需实施的硬门槛：

- manifest SHA固定，train只能读train样本与train噪声；训练/校准/observer禁止访问test。
- FP32阶段从随机初始化，seed及初始化状态可追溯；QAT只接收新teacher对应的来源链。
- checkpoint保存数据manifest、源码、seed、超参、父checkpoint SHA与frontend profile身份。
- valid用于调参和best checkpoint选择；test仅在候选冻结后作最终评估，不据test分数择优。
- input_scale、M/S由新候选确定，旧M/S仅供硬件bring-up；新模型必须重新导出并通过81→69 lowering、packed oracle与RTL回归。

当前Python环境是PyTorch 2.10.0+cpu，本轮没有发起长时间训练，不存在新的准确率结果。

## 4. FE合同落地内容

主规范：[kws_fe_contract_v0_1.md](../spec/frontend/kws_fe_contract_v0_1.md)。

- PCM16→reflect/window→FFT512→power→sparseMel→log/requant→4040 B A8，固定每一级类型、RNE位置和饱和点。
- 独立128-bit descriptor，5条固定程序、内部101帧loop；count/table/param/buffer路由、保留位及byte offset规则已写成可执行host检查。
- preflight检查长度、canonical程序、M/S、64-bit地址回绕、8-byte对齐与源/目的重叠；合法相邻区间和最高地址边界有测试。
- 定义job快照、epoch/tag随valid同步、op必须等SRAM写完成退休、最后B后才能发布FEATURE_VALID；RTL状态编码/CSR地址与逐周期微调度尚未冻结。
- 保留无硬件watchdog/checksum和missing-RLAST恢复限制，不改变当前AXI协议约定。

位宽检查得到整体FFT L2上界10233740、全频power sum上界104729434387600、Mel上界3414598478773310400。即使所有输入点为允许的极端PCM16，signed64 Mel和log requant product仍有空间。
这支持32×32乘法器复用和64-bit状态存储，但并不允许截断64×16中间高位；具体流水边沿、吞吐、面积和STA留到G2验证。

## 5. 本轮证据与复现

最终审计：[report.json](../build/kws-fe-preparation-20260924-174147/report.json)。
原始单测日志：[unit_tests.log](../build/kws-fe-preparation-20260924-174147/unit_tests.log)。
机器字段表：[descriptor_schema.json](../build/kws-fe-preparation-20260924-174147/descriptor_schema.json)。
80-byte示例程序：[fe_program.bin](../build/kws-fe-preparation-20260924-174147/fe_program.bin)。

报告记录准备脚本/工具/规范、golden源码、12个ROM/参数tensor、manifest与descriptor program的SHA。完整重放扫描顺序颠倒后隔离结果相同；临时小数据集两次完整构建相同，且原始文件哈希不变。

```powershell
E:/miniconda/python.exe -B scripts/prepare_kws_clean_dataset.py
E:/miniconda/python.exe -B scripts/test_kws_fe_preparation.py
E:/miniconda/python.exe -B scripts/audit_kws_fe_preparation.py --manifest build/kws-clean-data-20260924-173015/manifest.json
```

prepare和audit每次默认建立独立时间戳build输出，不覆盖旧输出。若使用其他manifest，应替换最后一个命令的路径。generated build产物不是已上传GitHub的承诺。

## 6. 下一节点

先完成**新manifest接入的干净训练入口与随机初始化训练冒烟**，在完整训练前锁定增强/选择策略和来源记录；同时将5条FE descriptor接到独立micro-op软件执行器，补齐全部9个前端边界的逐级等价。
新模型尚未批准前，G2原语可用现有profile做bring-up，但不得宣称其准确率/系统端到端验证完成。

本轮遵循功能验证策略把source identity、负例和验收边界落为检查；流水设计策略促使明确全精度临时值、最后累加项、stall/tag与退休规则。没有修改生产RTL、既有UVM、旧WAV、checkpoint，也没有提交或推送Git。
