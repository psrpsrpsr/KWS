# KWS FPGA 量化与 RTL 设计改进总结

本文档记录 BCResNet-1 KWS 系统 FPGA 部署过程中的关键设计改进措施。

---

## 1. ACT_SCALE 统一定点表示

**问题**：模型 .pth 文件只量化了权重（int8），未量化激活值。硬件全链路使用整数运算，需要自定义激活值的定点表示。若不引入统一 scale，BN 的 fused_bias（浮点小数）在转为整数时会被截断为 0，导致 BN 层失效。

**方案**：引入 `ACT_SCALE = 4096 (2^12)`，等价于 Q12 定点格式。所有层的激活值统一表示为：

```
int_value = round(float_value * 4096)
```

**效果**：
- BN bias 精度从整数级（误差 ~100%）提升到 1/4096 ≈ 0.00024 级
- 残差加法 `aux_2d + f1_out + shortcut` 三项尺度一致，直接整数相加即可
- BN 融合公式：`bn_out = (acc * bn_mult_q) >>> BN_SHIFT + bn_add_q`，其中 `bn_mult_q = round(fused_scale / weight_scale * 2^16)`，`bn_add_q = round(fused_bias * 4096)`

**涉及文件**：所有 BN 参数生成脚本、`integer_inference.py`、`gen_all_coe_from_pth.py`

---

## 2. BN_SHIFT 从 8 提升到 16

**问题**：原始 `BN_FR = 8` 意味着 BN 乘法只有 8 位小数精度（1/256），对于某些 BN scale 值较小的层（如 `fused_scale / weight_scale < 0.01`），量化后 `bn_mult_q` 会变成 0 或 1，精度严重不足。

**方案**：将所有模块的 `localparam BN_FR` 从 8 改为 16，即 `bn_mult_q` 使用 16 位小数精度（1/65536）。

**涉及文件**：
- `conv1x1_serial.v`（line 49）
- `dw_conv2d_3x1_serial.v`（line 50）
- `dw_conv1d_1x3_silu.v`（line 34）
- `header_conv2d_v2.v`（line 38）

**注意**：BN_SHIFT=16 要求乘法器输出至少 34+16=50 位，硬件使用 `mult_gen` IP（LUT-based, PipeStages=4）来保证位宽。

---

## 3. PW Conv 去掉 BN 恒等路径，改为运行时右移

**问题**：Pointwise Conv1x1（`pw_conv1x1_core.v`）没有 BN 层，原设计中 `BN_ENABLE=0` 分支直接截断累加器，不消除权重 scale 的放大效应，导致输出值被放大 256~512 倍。

**方案**：
- 去掉 `bn_mult` IP 的恒等路径
- 改为 `out = acc >>> output_shift`
- 用运行时输入端口 `pw_shift[4:0]` 替代编译时参数，支持不同 block 使用不同的 shift 值（9 或 8）

**涉及文件**：`pw_conv1x1_core.v`（新增 `output_shift` 端口，去掉 `bn_mult` 实例化）

---

## 4. DW5x5 和 FC 层加入 OUTPUT_SHIFT

**问题**：Classifier 中的 DW Conv 5x5 和 FC 层同样没有 BN，累加器结果包含权重 scale 的放大。

**方案**：
- `dw_conv2d_5x5.v`：S_SAT 状态中加入 `acc >>> OUTPUT_SHIFT` 后再饱和截断
- `conv1x1_bias.v`：S_BIAS 状态中 `acc` 先右移再加 bias 再饱和

**参数值**（从 .pth 的 weight scale 计算）：
- DW5x5: `OUTPUT_SHIFT = 9`（scale=512）
- FC: `OUTPUT_SHIFT = 6`（scale=64）

**涉及文件**：`dw_conv2d_5x5.v`、`conv1x1_bias.v`

---

## 5. 参数源统一为 .pth 文件

**问题**：原参数生成脚本从 JSON 文件解析权重，`get_tensor()` 函数使用 `re.findall(r'-?\d+', sd[idx:end])` 提取数字，但搜索范围从 key 名称起始位置开始（而非 `tensor(` 之后），导致 key 名中的数字（如 `BCBlocks.0.0.f2.0.block.0` 中的 `0,0,2,0,0`）被混入权重数组。

**具体 bug**：
```python
# 搜索范围包含 key 名
arr = re.findall(r'-?\d+', sd[idx:end+1])
# 结果: ['0', '0', '2', '0', '0', '-3', '32', ...]  ← 前5个来自key名
# 期望: ['-3', '32', ...]
```

虽然 `arr[-n:]` 尝试取最后 n 个修复，但对 BN 参数等 n 不精确的情况仍会出错。

**方案**：新建 `gen_all_coe_from_pth.py`，统一从 .pth 的 `quantized_state_dict`（`torch.int8` tensor）直接读取，零解析风险。同时 `integer_inference.py` 也从 .pth 读取，确保 Python 参考和硬件使用完全相同的参数源。

**涉及文件**：`gen_all_coe_from_pth.py`（新建）、`integer_inference.py`、`debug_isolate_layers.py`

---

## 6. Shortcut（残差连接）支持

**问题**：BCResNet 的非 transition block 需要将输入直接加到输出上（shortcut/skip connection）。初始实现未包含 shortcut，导致模型精度严重下降。

**方案**：
- `bcresblock_engine.v`：新增 `sc_tdata/sc_tvalid/sc_tready` AXI-Stream 端口
- `body_engine_full.v`：实现 shortcut reader，在 S_DRAIN 阶段从源 BRAM 读取 shortcut 数据，通过 `sc_tdata` 端口送入当前 engine
- 非 transition block（block 1,3,5,6,7,9,10,11）的 `HAS_SHORTCUT=1`

**涉及文件**：`bcresblock_engine.v`、`body_engine_full.v`、`residual_add_relu.v`

---

## 7. DW Conv(3,1) 的 Stride 和 tlast 修正

**问题**：
1. `dw_conv2d_3x1_serial.v` 的 `STRIDE_H` 参数未实际生效——模块始终对每个输入行产生输出（等效 stride=1）
2. `m_axis_tlast` 条件使用 `in_row == H_IN - 1` 几何匹配，在 stride>1 时不正确

**方案**：
1. 实现 stride 逻辑：`wire produce_output = (in_row >= 1) && ((in_row - 1) % STRIDE_H == 0);`
2. 将 `m_axis_tlast` 改为依赖 `in_last_frame`（基于帧计数而非行号）
3. 添加 `NEED_BOT_PAD` 逻辑处理 stride>1 时的底部 padding

**涉及文件**：`dw_conv2d_3x1_serial.v`

---

## 8. AVG_DIV_M 参数正确传递

**问题**：`bcresblock_engine.v` 未显式传递 `DIV_M` 参数给 `avg_pool_freq`，导致所有 block 都使用默认值（基于 H=20 计算的 3277），但 Stage 1 的 H_OUT=10（DIV_M 应为 6554）、Stage 2/3 的 H_OUT=5（DIV_M 应为 13107）。

**方案**：在 `bcresblock_engine.v` 中计算 `localparam AVG_DIV_M = (65536 + H_OUT / 2) / H_OUT;` 并传递给 `avg_pool_freq` 实例。

**涉及文件**：`bcresblock_engine.v`

---

## 9. Body Engine 防死锁改进

**问题**：`body_engine_full.v` 在多 block 调度中出现多种死锁：
1. 多个 `always` 块写同一 `reg`（multi-driver）
2. 动态数组索引 `es_tr[eid]` 在某些仿真器中行为不确定
3. 依赖 `m_axis_tlast` 判断写完成，但某些 block 的 tlast 不可靠

**方案**：
1. 合并所有顺序逻辑到单一 `always @(posedge aclk)` 块
2. 用 `case` 语句显式 mux 替代动态数组索引
3. 用计数器 `wr_cnt >= wr_target` 判断写完成，不依赖 tlast

**涉及文件**：`body_engine_full.v`

---

## 10. BCResBlock FIFO 解耦

**问题**：`avg_pool_freq` 输出被 `residual_add_relu` 的 f1 输入阻塞（f1 路径还在处理中），通过 `stream_fork` 反压到上游，造成死锁。

**方案**：在 `avg_pool_freq` 和 `dw_conv1d_1x3_silu` 之间插入 `axis_fifo_simple`（深度 1024 或 2048），解耦 f1 路径和 f2 路径的时序依赖。

**涉及文件**：`bcresblock_engine.v`、`axis_fifo_simple.v`

---

## Offset LUT（body_engine_full.v 中的参数查找表）

| Block | Stage.Block | C_in->C_out | trans_w | trans_bn | dw_w | ssn | dw1d_w | dw1d_bn | pw_w | pw_shift |
|-------|-------------|-------------|---------|----------|------|-----|--------|---------|------|----------|
| 0 | 0.0 | 16->8 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 9 |
| 1 | 0.1 | 8->8 | 128 | 8 | 24 | 40 | 24 | 8 | 64 | 9 |
| 2 | 1.0 | 8->12 | 128 | 8 | 48 | 80 | 48 | 16 | 128 | 9 |
| 3 | 1.1 | 12->12 | 224 | 20 | 84 | 140 | 84 | 28 | 272 | 9 |
| 4 | 2.0 | 12->16 | 224 | 20 | 120 | 200 | 120 | 40 | 416 | 8 |
| 5 | 2.1 | 16->16 | 416 | 36 | 168 | 280 | 168 | 56 | 672 | 9 |
| 6 | 2.2 | 16->16 | 416 | 36 | 216 | 360 | 216 | 72 | 928 | 9 |
| 7 | 2.3 | 16->16 | 416 | 36 | 264 | 440 | 264 | 88 | 1184 | 8 |
| 8 | 3.0 | 16->20 | 416 | 36 | 312 | 520 | 312 | 104 | 1440 | 8 |
| 9 | 3.1 | 20->20 | 736 | 56 | 372 | 620 | 372 | 124 | 1840 | 8 |
| 10 | 3.2 | 20->20 | 736 | 56 | 432 | 720 | 432 | 144 | 2240 | 8 |
| 11 | 3.3 | 20->20 | 736 | 56 | 492 | 820 | 492 | 164 | 2640 | 8 |
