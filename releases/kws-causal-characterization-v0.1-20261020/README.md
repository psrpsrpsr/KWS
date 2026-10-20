# kws-causal-characterization-v0.1-20261020

这是 CAU1/CPG1 全因果模型的 **characterization 资产与证据冻结包**。
特征域 RTL 整数闭环已通过，但此模型 **未通过准确率资格验收**；
八条 down 样例、连续整数 fixture 和小样本 FE A/B 实验均不能替代 GSC 准确率评估。
后续固定 FE 校准的 CAF1/CFP1 属于另一个模型版本，不在本包中。

最终源码提交/标签以 `docs/versioning/versions/kws-causal-characterization-v0.1-20261020.md`
和实际版本记录为准。本文件不预写尚未产生的提交号。ZIP 中保存历史原字节；
源码本体由对应 Git 版本保存，运行时源码快照另外保留在 build 路径下。

## 身份与大小

| 项目 | 值 |
|---|---|
| 模型 / 程序 ID | `0x43415531` / `0x43504731` |
| 源 checkpoint SHA256 | `74696afb9df4e457e16d8df24bc14ad7c008d35f2afef150bebbfdc05311fc11` |
| 模型 image SHA256 | `fb57a0f0784c13b5603b0a8ec734c3f2bd7c1afea8555b7e9b1232263bebcee8` |
| schedule semantic SHA256 | `d3c6f330f7fa707321abc9c5da5f806a00192db08eec9f722570d1039e11fdda` |
| 文件数 | 2,488 |
| 原始字节 | 177,975,158 B |
| ZIP 字节 | 41,257,675 B |
| ZIP SHA256 | `afbf359cb0ab7ece8deaf25c486bd50ab3a0722e190309d623e471df33eb1b89` |

`asset_selection.json` 指定原始相对路径；`assets_manifest.json` 提供每个文件的
大小与 SHA256。`archive_statistics.json` 保存分组统计，`excluded_files.json`
记录有意省略的文件，`verification.json` 与 `verification.log` 保存本包校验结果。
旧 release 保持不变；本包不得覆盖或就地更新，任何改动使用新版本目录。

## 保存的内容

- `build/kws_causal_v1/` 下的 bundle、program、lowering、model_fixture、stream、
  finite 与 boundary 报告、FE 环境探测及 A/B 数组、Python 综合回归、
  source_characterization、runner 修改前快照和生命周期测试。
- `sta_npu_r1` 的失败与 `sta_npu_r2` 的完成证据：保留报告、约束、日志和源码，
  不保存 DCP。它们是 FPGA OOC 综合估计，不能据此宣称布线后时序、ASIC 面积或功耗签核。
- 因果 campaign `build/kws-causal-feature-validation-20261020-214032-ec29c9dc/`
  及六个子 run 的完整 report、日志、命令记录、源码与必需 fixture：
  `214033-dcbbef02`、`214058-728f7cc5`、`214111-d3265f25`、
  `214336-88b4c091`、`215925-e4442c07`、`215952-46c4cdd8`
  （均位于 `build/kws-stream-rtl-20261020-<上述后缀>/`）。
- `build/kws_causal_v1/legacy_compat_d022ef5a3c534e92bfda8af23b5c8a9c/`
  中的总览、原始输入副本和源码快照，以及其 compatibility_summary.json 引用的
  两个 ABI run 和两次旧 ROM 控制 run。
- 初次 exporter RNE 失败、FE A/B 首次失败、STA r1 失败、旧控制 180 秒超时、
  早期 unit 用户中断的证据均保留。预期 COLUMN/PRE_LUT 故障注入是检查器负例，
  不能计为普通正例数值通过。

因果网络测试比较了 2,263,212 个 descriptor A8 值、99,544 个 PRE_LUT 值、
17,312 个 GAP INT32 值和 333 组 logits。360/173 帧两个会话分别输出 260/73 组结果，
另有 8 帧重启段。这是特征域证据，不是本模型的实时 PCM 或准确率验收。

旧 ABI 共覆盖 32 项（先前 5 项加本轮 27 项，同一 DUT 哈希）；full69 比较
418,588 个 A8 值、执行 16,667 次 Macro 计算。旧控制成功覆盖 89 会话，
18 abort、18 flush、16 negative、2 stop_drain、889,819 cycles。
首次旧控制在 180 秒超时，同一源码/fixture 重跑在 123.85 秒通过；首次超时
原因未由现有证据确定，不能把它删去或解释成已经证明的 RTL 缺陷。

`modified_unit_source_snapshot/` 是按先前通过报告的 SHA 重建的 34 文件源码集合；
它不是另一次执行。`interrupted_unit_logs/` 保存早期中断 run 的 7 份内核日志/Tcl
原字节副本，其 manifest 明确记录原路径。这样可保留诊断文本而不保存 xsim.dir。
原中断 metadata 位于 `build/abi2-rtl-regression-fedc0a1984474dd98c6513e0b6f32785/`。

## 恢复与校验

先在独立检出目录准备对应源码版本，在该项目根目录执行：

```powershell
python -B tools/kws_revision_archive.py verify --archive-dir releases/kws-causal-characterization-v0.1-20261020
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-causal-characterization-v0.1-20261020
python -B tools/kws_revision_archive.py verify --archive-dir releases/kws-causal-characterization-v0.1-20261020 --check-worktree
```

恢复工具先校验全部文件和路径，再只创建缺失文件；相同文件保留，任何不同字节
或父路径冲突都报错。遇到冲突请使用另一个干净检出目录，不清理或覆盖当前工作。
这些命令只恢复并核对资产，不会自动重新运行 RTL、STA 或准确率测试。
历史报告中原有的绝对路径和时间戳保持不变；新运行应使用新目录。

需要按原默认路径重跑旧模型 ABI/stream 测试时，还应在干净检出中先恢复已有的
非因果 baseline release（本包的 legacy_fixture 是原始输入副本，保存位置不同）：

```powershell
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-noncausal-baseline-20261020
```

## 未包括的依赖与限制

- 资产检查/恢复只需 Python 标准库。重新生成模型/参考结果需要对应 Git 版本的
  工具和研究代码、NumPy/PyTorch 等环境；模型导出来源在
  `algorithm/causal_review_1019/`，包括 full seed0 checkpoint、量化来源与数据索引。
  这些受版本管理的源资料不在本 build 资产 ZIP 内重复存放。
- Vivado/XSim 2021.1 安装与许可证不包含在 ZIP 中；历史 Windows 安装位于
  `E:/vivado2021.1/Vivado/2021.1/bin`。EDA 日志不等于可搬迁的 EDA 工作库。
- 原 GSC v2 WAV 不在当前环境中，也未纳入归档。FE A/B 使用的 v0.01 音频目录
  `E:/24212020150/kws soc/qualcomm-kws/bcresnet-main/data_2/speech_commands_v0.01`
  是外部数据，ZIP 仅保存选样、哈希和比较数组，不能据此重建原 WAV。
- FE 环境探测是当前 torch/torchaudio 2.10.0 CPU 的观察，不能冒充原训练环境
  2.7.1+cu118 的复现。小样本 A/B 排除了 unknown/silence，不构成泛化准确率结论。
- 不保存 xsim.dir、.Xil、DCP、波形、EDA/Python 二进制缓存，以及重复的
  export_tests/test_runs。旧控制报告中的全目录 fixture 哈希清单保持原样，
  其中历史 test_runs 条目按要求不归档；不要把裁剪后的目录称为整目录原样恢复。
  六个因果 G4 子 run 的源码和 fixture 文件均完整纳入。
- 模型准确率、此 v0.1 模型的 PCM 闭环、Macro 模拟阵列、SoC wrapper、
  布线后时序与物理功耗不因本次归档而变为已验收。
