# KWS_serial — BCResNet-1 关键词识别 FPGA 实现

面向 **Zynq-7020 (xc7z020clg400-2)** 的 12 类关键词识别（KWS）纯整数定点实现。
PyTorch 参考模型为 Qualcomm BCResNet-1（Interspeech 2021），权重经 QAT 量化到 int8。
项目状态、每个模块的仿真结果、资源与时序数据见 `doc/progress_2026_06_22.md`（唯一权威进度文档）。

## 目录结构

```
KWS_serial/
├── src/               模型 RTL：kws_top / body_engine_full(双引擎) / classifier / 计算原语(_rt 与普通两套)
│   └── preproc/       预处理 RTL：until_fft_top、reflect_paddding(文件名三个d,勿改)、hamming_window_top、
│                      fft_top、mel_filter_bank_top、axis_log2、legacy preprocessor(v1)
├── ip/                手工配置的 Vivado IP 定义(.xci)：audio_data_ram_16512_16bit、hamming_window_rom、
│   │                  mutiply_hamming_window(拼写如此)、fft512、mel_rom、mult_gen_0、cordic_energy(legacy v1)
│   └── coe/           ROM 系数(hamming_480.coe、mel_coeff_rom.coe)。两个 ROM 的 .xci 以绝对路径
│                      E:/vivado_pj/KWS/KWS_serial/ip/coe/<file>.coe 引用系数(2019.2 对相对
│                      coe 路径解析不可靠) —— 移动仓库位置时需同步改这两个 .xci
├── model/             QAT 权重检查点(qat_1205_true_quant_8bit.pth = 权重唯一来源)、float 基线、
│                      QAT/分析 python 脚本、训练日志
├── tb/                测试台(tb/preproc/ 为预处理链)
├── scripts/           TCL 构建/仿真/综合脚本 + Python 参数与测试向量生成器 + 生成的 .coe/.hex
├── doc/               设计文档(progress_2026_06_22.md / implementation_guide.md / design_improvements.md)
├── vitis_app/         PS 端裸机 C(kws_main.c；DMA 顺序:先 S2MM 后 MM2S)
└── constraints/       XDC 约束
```

## 工具链

- **Vivado 2019.2**（`E:\vivado\Vivado\2019.2\`）：RTL 仿真(xsim) 与综合。
- **Vivado/Vitis 2021.1**（`E:\vivado2021.1\`）：Block Design、PS 集成、比特流、Vitis 应用（`*_2021.tcl`）。

脚本内部使用绝对路径（`set kws_root "E:/vivado_pj/KWS"`），需在 Vivado shell 中从
`KWS_serial/scripts` 目录以 batch 模式运行。

## 常用命令（Vivado 2019.2，工作目录 scripts/）

```bat
vivado -mode batch -source run_kws_top.tcl        :: 全系统单样本仿真(模型部分)
vivado -mode batch -source resim_kws_top.tcl      :: 复用已有工程快速重跑 tb
vivado -mode batch -source run_kws_multi.tcl      :: 多样本回归(10类)
vivado -mode batch -source run_kws_system_v3.tcl  :: v3 全链路(预处理+模型)仿真
vivado -mode batch -source synth_kws_top.tcl      :: 综合 + 资源/时序报告
```

比特流与部署（2021.1）：`create_bd_2021.tcl` → `create_vitis_2021.tcl` → `run_board_test.tcl`
（JTAG 全流程）/ `run_board_elf_only.tcl`（只换 elf）。

## 权重 → 硬件参数流水线

`.pth`（`model/qat_1205_true_quant_8bit.pth`）→ `scripts/gen_all_coe_from_pth.py` 生成全部权重/BN
`.coe` → `scripts/integer_inference.py`（位精确 Python 参考）生成 `.hex` 期望向量 → 测试台自校验。
**严禁**从 JSON dump 解析权重（已知解析 bug，见 `doc/design_improvements.md` §5）。

## 版本管理约定

- 远程仓库：**https://github.com/psrpsrpsr/KWS**（全部分支+标签已推送）；基线分支
  `dual_engine_dev`，功能开发用 `feature/*` 分支。
- 稳定里程碑打 tag：`stable-1.0` … `stable_V6`。
- `E:/vivado_pj/KWS/` 根目录下的 `*_impl/` 等均为脚本自动重建的一次性 Vivado/Vitis 工程，
  **不入库**。根目录旧源码树已于 2026-07-14 全部收编进本仓库（`src/preproc/`、`ip/`、`model/`），
  并于 2026-07-15 归档到根目录 `_legacy_archive_2026-07-15.tar.gz`（仅源码，排除 Vivado 生成物）
  后删除原目录；同时清理了 ~104 GB 一次性工程残留。保留的仓库外产物：`kws_bd_2021*`、
  `flash_prov_bd_2021`、`kws_vitis_ws*`（部署产物 bit/XSA/ELF）、`test/`、`audio/`（数据集）、
  `27_audio_i2s_stream/`（ALINX I2S 例程，麦克风集成备用）。
