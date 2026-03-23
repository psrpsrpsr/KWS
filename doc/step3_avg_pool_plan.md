# Step 3: avg_pool_freq — Frequency-dimension Global Average Pooling

## 功能说明

`nn.AdaptiveAvgPool2d((1, None))`：对每个通道的每一列，在 H 维度上求平均。

```
input:  (C, H, W) — 有符号 24-bit, 来自 Step 2 dw_conv 输出
output: (C, 1, W) — 有符号 24-bit
计算:   out[ch][0][w] = round(sum_{h=0}^{H-1} in[ch][h][w] / H)
```

纯算术模块，无可训练参数，不需要从JSON提取。

## 数据流

**输入顺序**（来自 dw_conv 输出）：`for col=0..W-1: for row=0..H-1: for ch=0..C-1`

每列 w 的处理：接收 H*C 个值 → 累加 → 除以H → 输出 C 个平均值

**输出顺序**：`for col=0..W-1: for ch=0..C-1`（H 维消失）

## 设计方案

### 累加器
- C 个 32-bit signed 累加器（寄存器数组）
- 每拍接收1个通道值，累加到对应通道

### 除法：乘法近似
`x / H ≈ (x * M) >>> N`，其中 `M = round(2^N / H), N=16`

| H | M | 验证 |
|---|---|------|
| 20 | 3277 | 3277*20/65536 = 1.0003 |
| 10 | 6554 | 6554*10/65536 = 1.0003 |
| 5 | 13107 | 13107*5/65536 = 1.0001 |

32x16 乘法，在 always 块中做，综合器推断。

### FSM
```
S_RECV:   接收1个通道值，累加。计数 recv_cnt (0..C-1) 和 row_cnt (0..H-1)。
          收满 H 行后进入 S_DIV。
S_DIV:    对 C/2 轮，每轮计算 2 个通道的除法结果。
S_OUT_E:  输出 even 通道。
S_OUT_O:  输出 odd 通道。
S_NEXT:   下一轮或清零累加器、回到 S_RECV。
```

### 并行度=2
- 接收：逐通道串行（每拍1个）
- 输出：每轮2个通道（even+odd），C/2 轮

## IP 核需求

**无需额外 IP 核**。纯寄存器+组合逻辑。

## 文件清单

| 文件 | 说明 |
|------|------|
| `KWS_serial/src/avg_pool_freq.v` | RTL |
| `KWS_serial/tb/tb_avg_pool_freq.v` | Testbench |
| `KWS_serial/scripts/gen_avg_pool_test.py` | 测试向量（纯算术） |
| `KWS_serial/scripts/run_avg_pool.tcl` | Vivado 脚本 |

## 测试配置

Stage0.Block0: C=8, H=20, W=101
- 输入：随机 8x20x101 有符号 24-bit = 16160 值
- 输出：8x101 = 808 值
- Python reference 用相同的乘法近似（不是浮点除法）

## 延迟估算

每列：H*C 拍接收 + C/2*(1+2) 拍输出 = 160 + 12 = 172 拍
总计：101 x 172 ≈ 17K 周期 ≈ 0.17ms

## 关键注意事项

1. 有符号除法：`>>>` 算术右移对负数正确
2. Python reference 必须用 `(acc * M) >> N` 而不是 `acc // H`
3. 输出 24-bit signed，范围不超过输入
