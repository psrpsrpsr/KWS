# kws-causal-fixed-fe-v0.2-20261020

状态：**校准、完整验证/测试集测量及综合已完成，新模型RTL/PCM验收进行中**。
实施分支 `codex/causal-rtl-v1`；基于同轮v0.1因果RTL，未改旧release或源交付包。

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

## 4. 复现

恢复对应release资产后，可用如下明确参数运行新模型：

```powershell
python tools/export_kws_causal_w8a8_bundle.py --calibration build/kws_causal_fe_v1/calibration_r1/calibration.json --out-dir build/causal-fixed-fe-export-rerun
python scripts/run_kws_causal_feature_validation.py --bundle build/kws_causal_fe_v1/bundle_r1 --image build/kws_causal_fe_v1/program_r1/model_image.bin --manifest build/kws_causal_fe_v1/program_r1/manifest.json --lowering build/kws_causal_fe_v1/lowering_r1.json --model-fixture build/kws_causal_fe_v1/model_fixture_r1 --stream-dir build/kws_causal_fe_v1/stream_r1 --stage G4
```

完整导出和软件闭环命令、日志与87项资产哈希见`asset_pipeline_r1/`。
所有重跑输出使用新目录；源音频在仓库外，不随模型release复制。

## 5. 尚待记录

新模型的实际RTL、真实PCM、25MHz节拍及综合结果需要各自报告，不继承v0.1数值证明。
最终精度门槛、连续检测策略和Macro/物理签核与网络逐位正确性分开记录。
本条目会在本轮结束前补入实际结果与恢复信息，不预填完成。
