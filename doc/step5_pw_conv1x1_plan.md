# Step 5: conv1x1_pointwise — 子计划

## 概述
复用 Step 1 的 `conv1x1_serial` 模块，设 `BN_ENABLE=0`，实现 BCResBlock f1 路径中的纯 pointwise 1x1 卷积。

## 模型位置
```
BCResBlock.f1:
    f1.0 = DW Conv(1,3) + BN + SiLU  (Step 4)
    f1.1 = nn.Conv2d(C, C, 1, bias=False)  <-- 本 Step
    f1.2 = Dropout2d(0.1)  (推理忽略)
```

## 参数 key
- 权重: `BCBlocks.{S}.{B}.f1.1.weight`, shape [C_OUT, C_IN, 1, 1]
- 无 BN 参数

## Stage0.Block0 验证参数
- C_IN = C_OUT = 8 (S0 的 out_plane=8，f1 内部 C 不变)
- 输入维度: (8, 1, 101) — 来自 dw_conv1d_1x3_silu 的输出
- 输出维度: (8, 1, 101)
- 输出为有符号 24-bit (无 ReLU)

## 复用策略
- RTL: 直接用 `conv1x1_serial #(.C_IN(8), .C_OUT(8), .BN_ENABLE(0))`
- BN_ENABLE=0 时:
  - BN ROM 不实例化, scale=256 (=1.0 in Q8), bias=0
  - bn_mult 乘 256 再 >>>8 = 恒等变换
  - S_BN_W2 跳过 ReLU/clamp, 直接取低 24 bit
  - 输出 = 纯卷积 acc 的低 24 bit (signed passthrough)

## IP 核需求
- 权重 ROM: `pw_weight_rom`, distributed ROM, depth=64(=8*8 padded), 8-bit
  - 布局: [round0_even_cin0..cin7, round0_odd_cin0..cin7, round1_even_cin0..cin7, ...]
- bn_mult: 复用已有 IP (BN_ENABLE=0 时 scale=256 硬编码)
- 不需要 BN scale/bias ROM

## 测试方案
1. Python 生成随机 24-bit 输入 (8, 1, 101) = 808 值
2. 计算精确参考输出 (无 BN, 无 ReLU)
3. Vivado 仿真对比: 808/808 PASS

## 文件列表
| 文件 | 用途 |
|------|------|
| `scripts/gen_pw_conv1x1_params.py` | 提取 f1.1 权重, 生成 .coe/.hex + test vectors |
| `tb/tb_pw_conv1x1.v` | Testbench |
| `scripts/run_pw_conv1x1.tcl` | Vivado 批处理 |
| `pw_conv1x1_impl/` | Vivado 工程目录 |
