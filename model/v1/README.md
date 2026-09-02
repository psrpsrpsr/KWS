# KWS-NPU v1.2 模型镜像

当前目录同时保存旧版 NFU/CIM Header、Header→Transition、Normal、Transition T-05 fixture，以及从冻结 QAT checkpoint 导出的生产宽度 Classifier、Transition blocks 2/4/8 和完整 69 条 NFU baseline。它们用于证明
`description -> AXI-Lite staging/COMMIT -> NPU START -> DMA/compute/IRQ` 链路。Weight/Parameter/LUT 是可复用的模型常量；Descriptor 是 CPU 下发的运行时命令，两者具有不同的装载路径和生命周期。

## 单一输入与生成命令

旧 fixture 由手写冻结 spec 驱动。v1.2 的五份真实模型 spec 由 `tools/export_kws_qat_specs.py` 直接读取 checkpoint，并校验 checkpoint、`bcresnet.py`、`subspectralnorm.py` 与 integer reference 的 hash 后生成；`tools/gen_npu_image.py` 再从任一 spec 编码 descriptor、权重、量化参数、激活 LUT 和独立整数 golden：

```text
python tools/gen_npu_image.py --spec model/v1/specs/header_w101_e2e.json --out model/v1/generated/header_w101_e2e
python tools/gen_npu_image.py --spec model/v1/specs/header_w101_cim_e2e.json --out model/v1/generated/header_w101_cim_e2e
python tools/gen_npu_image.py --spec model/v1/specs/header_transition_block0_w101_e2e.json --out model/v1/generated/header_transition_block0_w101_e2e
python tools/gen_npu_image.py --spec model/v1/specs/normal_block_e2e.json --out model/v1/generated/normal_block_e2e
python tools/gen_npu_image.py --spec model/v1/specs/transition_block0_t05_e2e.json --out model/v1/generated/transition_block0_t05_e2e
python tools/export_kws_qat_specs.py --checkpoint E:\vivado_pj\KWS\KWS_serial\model\qat_1205_true_quant_8bit.pth --source-root E:\vivado_pj\KWS\KWS_serial --output-dir model/v1/specs
python tools/gen_npu_image.py --spec model/v1/specs/classifier_w101_e2e.json --out model/v1/generated/classifier_w101_e2e
python tools/gen_npu_image.py --spec model/v1/specs/transition_block2_w101_e2e.json --out model/v1/generated/transition_block2_w101_e2e
python tools/gen_npu_image.py --spec model/v1/specs/transition_block4_w101_e2e.json --out model/v1/generated/transition_block4_w101_e2e
python tools/gen_npu_image.py --spec model/v1/specs/transition_block8_w101_e2e.json --out model/v1/generated/transition_block8_w101_e2e
python tools/gen_npu_image.py --spec model/v1/specs/kws_nfu69.json --out model/v1/generated/kws_nfu69
```

CI/回归使用只读检查模式。它重新计算所有内容并逐字节比较，不会更新时间戳：

```text
python tools/gen_npu_image.py --spec model/v1/specs/header_w101_e2e.json --out model/v1/generated/header_w101_e2e --check
python tools/gen_npu_image.py --spec model/v1/specs/header_w101_cim_e2e.json --out model/v1/generated/header_w101_cim_e2e --check
python tools/gen_npu_image.py --spec model/v1/specs/header_transition_block0_w101_e2e.json --out model/v1/generated/header_transition_block0_w101_e2e --check
python tools/gen_npu_image.py --spec model/v1/specs/normal_block_e2e.json --out model/v1/generated/normal_block_e2e --check
python tools/gen_npu_image.py --spec model/v1/specs/transition_block0_t05_e2e.json --out model/v1/generated/transition_block0_t05_e2e --check
python tools/export_kws_qat_specs.py --checkpoint E:\vivado_pj\KWS\KWS_serial\model\qat_1205_true_quant_8bit.pth --source-root E:\vivado_pj\KWS\KWS_serial --output-dir model/v1/specs --check
python tools/gen_npu_image.py --spec model/v1/specs/classifier_w101_e2e.json --out model/v1/generated/classifier_w101_e2e --check
python tools/gen_npu_image.py --spec model/v1/specs/transition_block2_w101_e2e.json --out model/v1/generated/transition_block2_w101_e2e --check
python tools/gen_npu_image.py --spec model/v1/specs/transition_block4_w101_e2e.json --out model/v1/generated/transition_block4_w101_e2e --check
python tools/gen_npu_image.py --spec model/v1/specs/transition_block8_w101_e2e.json --out model/v1/generated/transition_block8_w101_e2e --check
python tools/gen_npu_image.py --spec model/v1/specs/kws_nfu69.json --out model/v1/generated/kws_nfu69 --check
```

## 输出 ABI

- `descriptors.mem`：包含 1/4/5/6/7/69 行之一；每行一个 128-bit description，文本顺序为 `W3 W2 W1 W0`；它是 CPU/BFM 命令输入，不是 DUT descriptor ROM 初始化文件。
- `weight_bank[0..3].mem`：每 bank 512 行、每行 32 bit。线性 byte 地址按
  `bank=(addr>>2)&3, row=addr>>4, lane=addr&3` 分 bank，lane 在 32-bit word 中为 little-endian。
- `param_bank[0..3].mem`：每 bank 512 行、每行 128 bit，共 2,048 records/32 KiB；11-bit 参数序号按
  `bank=index&3, row=index[10:2]` 分 bank。
- `lut.mem`：256 行、每行 8 bit；RTL 将同一镜像装到四个 LUT bank。
- `input.mem`、`dma_output.mem`、`final_tensor.mem`：仅 v1.2 新 kind 生成；依次是逐元素 32-bit sign-extended A24 AXI 输入、12 个 24-bit DMA 输出和完整 24-bit 最终张量。公共顶层 TB 同时检查固定 DMA 接口与全部最终 SPAD 元素。
- `manifest.json`：descriptor/parameter ABI、模型标识、profile、内存容量/使用量、description raw、golden tensor/输出以及每个 RTL artifact 的 SHA-256。旧 kind 保持 v1.1/11 文件逐字节兼容；新 kind 使用 v1.2/14 文件。

生成器会检查枚举、算子/engine 配对、卷积几何、F1 高度、bank 容量、基址对齐、
权重/参数覆盖、重复写、`last/barrier/swap` 约束以及冻结的 Header/Normal/Transition 算子顺序。输出先写入同级
staging 目录并自校验，再原子替换目标目录；已有目录出现未知文件时会拒绝覆盖。

## 仿真接入

`scripts/run_v1_regression.py` 在运行相应顶层 E2E 前先执行对应镜像的
`--check`，再把完整生成目录 staging 为仿真工作目录中的 `model_image/`。testbench 读取
`descriptors.mem` 到本地数组，经公开 AXI-Lite 窗口逐 word 写 staging bank，配置 count/program ID/model ID/profile，执行原子 COMMIT 后再发 START。DUT 的 `$readmemh` 仅用于 Weight/Parameter/LUT 模型常量；testbench 不层次化写入 DUT 内部存储器。

当前镜像固定覆盖：

```text
DW3x1+SSN -> AVGPOOL_H -> DW1x3+BN+SiLU -> PW -> RESADD+shortcut+ReLU
```

冻结的 12 元素 DMA 输出为：

```text
0, 0, 8, 18, 0, 0, 11, 0, 0, 1, 13, 0
```

## QAT Classifier、Transition 与 69 条 baseline

- `classifier_w101_e2e`：四条 NFU descriptor，覆盖非对称 padding 的 DW5×5、PW+BN+ReLU、GAP_W 和 FC+bias；输入 `101×5×20=10,100`，输出 12 logits。
- `transition_block{2,4,8}_w101_e2e`：各六条 NFU descriptor，覆盖 stride-H2、Cout 12/16/20、dilation 2/4/8 和 block8 的 F1 `505/512` 行边界。独立 fixture 使用按 W/H/C elaboration 的公开 AXI DMA，并分别逐元素检查全部 `12,120/8,080/10,100` 个最终 A24；生产整网中输入来自前一 block。
- `kws_nfu69`：Header 1 + Transition 24 + Normal 40 + Classifier 4。descriptor `69/96`，Weight `6,864/8,192 B`，Parameter `1,621/2,048 records`，最大 ACT `8,080/8,192 rows/bank`，最大 F1 `505/512 rows/bank`。

69 条 image 的 byte-for-byte `--check`、整数 golden 和公共顶层 RTL 整图仿真均已完成；RTL E2E 使用冻结的单一确定性输入，因此仍不等同于真实音频/多 feature-vector 准确率签核，也不包含逐 descriptor tensor/hash compare。

## Header W101 生产尺寸镜像

`header_w101_e2e` 与 `header_w101_cim_e2e` 分别冻结 NFU 和 CIM Header descriptor：

```text
CONV2D 5x5 / SAME_ZERO / stride-H=2 / BN+ReLU
W101 x H40 x Cin1 -> W101 x H20 x Cout16
```

输入共有 `101*40*1=4040` 个 A24 元素；按 WHC 顺序，`index=(w*40+h)`，每个 row 仅
SPAD lane 0 有效，共占 4040 row。输出共有 `101*20*16=32320` 个 A24 元素；每个
四通道 group 占一个地址 row、四个 channel lane 横跨四个 bank，因此每个 bank 使用 8080 row，
低于 8192-row 容量。descriptor raw 为
NFU raw 为 `00000000_10000000_65528401_029453a1`，CIM raw 为
`00000000_10000000_65528401_029453c1`；权重范围均为 byte `[0,400)`，参数范围为 record
`[0,16)`。

镜像使用以下可由 SystemVerilog 独立复现的确定性公式：

```text
input(w,h,c) = ((17*w + 5*h + 3*c + 11) mod 127) - 63
weight(oc,tap,ic) = ((7*oc + 5*tap + 3*ic + 2) mod 13) - 6
post(acc) = ReLU(((3*acc) >>> 2) + 17), then A24 saturation
```

完整 32320 元素 golden 保存在 manifest 中，其 checksum 为 `6270149`，nonzero 为
`16515`，最小/最大值为 `0/1287`；固定 12 元素 output-writer 观察窗口为：

```text
14, 274, 0, 149, 0, 0, 0, 0, 170, 0, 377, 0
```

两份镜像共享同一权重与整数 golden。CIM 版本额外设置 `cim_pre_mult=1, cim_pre_shift=0`；确定性输入位于 `[-63,63]`，因此 A24→A8 转换零饱和且结果与 NFU 逐 bit 相同。它完成 spatial gather/Macro 调度的 RTL 门禁，但不替代真实 QAT checkpoint 的逐层 A8 准确率签核。

该镜像完成真实 W101 Header 的模型、容量和 description 冻结；顶层 E2E 必须同时逐元素检查
SPAD 中全部 32320 个结果，12 元素 DMA 窗口只能作为外部完成路径的附加检查。

## Header→Transition Block0 W101 七算子镜像

`header_transition_block0_w101_e2e` 从同一个 4040 元素原始输入连续执行：

```text
Header CONV5x5+BN+ReLU
  -> PW+BN+ReLU -> DW3x1+SSN -> AVGPOOL_H
  -> DW1x3+BN+SiLU -> PW -> RESADD(no shortcut)+ReLU
```

七条 descriptor 的输出元素数依次为
`[32320,16160,16160,808,808,808,16160]`，Barrier 位于 `0/1/2/5/6`，A/B role swap
位于 `0/1/6`。Header 输出的 32320 元素不会经外部 DMA 回写再读入，而是在 8080-row 的
ACT buffer 内直接交给 Transition；整个程序的最大 ACT 占用仍小于每 bank 8192 row。

为避免两个子图的常量重叠，Header 权重占 byte `[0,400)`，Transition 常量后移，整幅镜像共使用
656 weight bytes 和 136 parameter records。完整 16160 元素最终 golden 的 checksum 为
`3123227321`，全部非零，最小/最大值为 `65108/262754`；12 元素外部观察窗口为：

```text
65275, 66076, 65550, 65845, 65771, 65585,
65809, 65627, 131437, 131604, 131918, 131232
```

该镜像是 T-07 中 block0 的 NFU-only、生产宽度数值基线；blocks 2/4/8 现由各自真实 QAT standalone AXI fixture 覆盖。四种 NFU Transition 已完成，但仍不宣称完成 PW/CIM hybrid 的 T-08。

## Transition T-05 fixture 边界

`transition_block0_t05_e2e` 冻结以下 NFU-only 六算子拓扑：

```text
PW+BN+ReLU -> DW3x1+SSN -> AVGPOOL_H -> DW1x3+BN+SiLU -> PW -> RESADD(no shortcut)+ReLU
```

它保留 block0 的 `Cin16 -> Cout8`、`H20 -> H20`、stride 1 和 dilation 1；宽度由生产配置
`W=101` 缩为 `W=12`。这是旧 ABI v1.1 fixture 为固定 4040-element input DMA 做的保留设计；完整的
`12*20*16=3840` 个有效元素可完整容纳其中，剩余 200 个元素由 testbench 填入非零 poison。
顶层 E2E 同时断言 200 个 poison 元素确实经 DMA 传输、descriptor 0 的 SPAD 读地址始终小于
960 个有效 row，并逐元素比较全部 1920 个最终输出。因此该 fixture 完成的是 T-05 拓扑/缩宽
数值闭环，不代表 `W=101` 的 T-07 生产宽度签核，也不代表后续 T-08 CIM hybrid 路径。

QAT checkpoint/算子图前端、地址规划、69 条 NFU golden baseline 和公共顶层整图 E2E 已完成。下一步生产化需加入逐 descriptor tensor/hash compare，并将 Descriptor 额外交付为 CPU 可写的 binary/word stream 或 C array；Descriptor 与 Weight/Parameter/LUT 应由同一 versioned manifest、model ID/profile 和校验和绑定发布。
