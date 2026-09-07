# ABI2 packed-image-only W8A8 整数参考模型

`tools/kws_abi2_reference.py` 是 ABI2 dense-CIM hybrid program 的独立整数执行模型。它的
运行时模型输入只有：

1. `model_image.bin`；
2. 与镜像 hash 绑定的 `manifest.json` sidecar。

参考模型不会读取 lowering IR、canonical graph、checkpoint 或 canonical 参数
文件。`PackedProgram.from_bytes()` 首先调用 generic banked-image packer 和生成的
ABI validator；验证成功后，再从四个 `WEIGHT_BANK`、四个 `PARAMETER_BANK`、
`LUT_BACKING` 和 `DESCRIPTOR` section 反解逻辑执行内容。生产镜像内嵌的
`MODEL_METADATA` 只用于 trace/source-map 等诊断，不参与算子数学计算。

## 执行数据流

输入支持 `int8 [1,C,H,W]` NCHW 或 `int8 [W,H,C]` WHC，batch 固定为 1。
激活按 ABI 的 C4 bank 规则存入 SPAD：

```text
bank  = c mod 4
entry = base + (w*H+h)*ceil(C/4) + floor(c/4)
```

`ACT_SRC/ACT_DST` 是逻辑角色；底层物理 A/B buffer 由当前 phase 决定。
descriptor 完成且 `swap_on_done=1` 时，只有在该 descriptor 的输出提交之后才
交换 A/B 角色。`F1_P0/F1_P1` 不随 phase 交换。参考模型顺序执行 descriptor，
因此 `phase_barrier` 不产生额外数值动作，但 `swap_on_done` 的效果与 RTL 相同。

`RESADD` 使用 ABI rev7 冻结的分支顺序：

```text
branch 0 = aux_sel + src_base，H=1 F1，沿 H 广播
branch 1 = src_sel + src_base，full-H spatial
branch 2 = ACT_SRC + src_base，full-H previous shortcut（仅 has_shortcut=1）
```

## 冻结数值语义

- activation 为 signed INT8，weight 为 `[-127,127]` signed INT8；
- CONV2D/PWCONV/FC 权重从物理 bank 还原为逻辑 OHWI，DWCONV 为 HWC；
- MAC 和 bias 后 architectural accumulator 必须落在 signed INT32；
- 普通 affine：`RNE((MAC+bias)*M / 2^S)`，再 ReLU（若使能），再饱和 INT8；
- SSN：bias 已由 compiler 折入 `offset'`，运行时使用
  `RNE((MAC*M+offset') / 2^S)`；`M` 可为负；
- SSN group 为 `min(floor(h*5/hout),4)`，参数记录为 `[g][c]` group-major；
- AVGPOOL_H/GAP_W 先求 INT32 sum，再执行一次 SCALE requant。SCALE 的
  multiplier 已包含 `1/divisor`，`divisor` 只是 audit metadata，运行时不会二次除；
- RESADD 先把各 branch 的 `ai*Mi` 左移到最大 shift 的共同分母，求和后只做
  一次 signed RNE；RESADD SCALE 的 `divisor` 必须为 1；
- signed RNE 对正负数均为 round-to-nearest, ties-to-even，不依赖语言的负数右移；
- 任意 ACC32/INT64 中间量越界都报错，禁止 wrap；
- fused SiLU 在 LUT 前先形成已 RNE、已饱和的 INT8 micro-boundary，地址为
  `pre_lut_a8 + 128`，LUT 输出直接作为 signed INT8；
- COPY 是 bit-exact INT8 搬运，不执行算术 post-op。

## Trace 与首错定位

每条 descriptor 默认输出：

- NCHW shape 和元素数；
- NCHW contiguous signed-INT8 bytes 的 SHA-256；
- min/max；
- 在该 descriptor architectural saturation boundary 上发生的饱和元素数。

fused SiLU 另外产生一条 `PRE_LUT_INT8` checkpoint trace。默认执行只保留 hash
和统计，不常驻全部中间 tensor。验证时可传 `capture_tensors=True`，保留 69 个
descriptor 输出和 12 个 pre-LUT tensor。`first_tensor_mismatch()` 返回第一个
row-major 元素的坐标/实测值/期望值；`first_trace_mismatch()` 返回第一条不同的
trace 字段。

## 使用方式

Python API：

```python
import numpy as np
from tools.kws_abi2_reference import PackedProgram

program = PackedProgram.from_files("model_image.bin", "manifest.json")
x = np.load("input.npy", allow_pickle=False).astype(np.int8)
result = program.run(x, layout="NCHW")
print(result.output_nchw)
print(result.trace_document())
```

命令行：

```powershell
python tools/kws_abi2_reference.py `
  --image model_image.bin `
  --manifest manifest.json `
  --input-npy input.npy `
  --input-layout NCHW `
  --output-npy output.npy `
  --trace-json trace.json
```

## 可复现验证

```powershell
python -m unittest tools.test_kws_abi2_reference -v
```

测试包含 14 个独立/小型 packed KAT，覆盖 CONV2D、PWCONV、DWCONV、
AVGPOOL_H、GAP_W、RESADD 2/3 branch、FC、COPY、五组 SSN、SiLU LUT、
正负 ties-even、饱和统计、broadcast 和 phase role swap。

若本机存在冻结的 canonical/golden bundle，还会执行真实集成测试：compiler 只
运行一次生成最终物理镜像；随后重新从该 `model_image.bin` 和 sidecar bytes
构造 `PackedProgram`。Golden bundle 此后只提供 8 个输入样本和期望 capture，
不提供执行参数。69 个 descriptor 输出对应每个 fusion 的末节点，12 个 pre-LUT
checkpoint 对应 fusion 的首节点，因此每个样本恰好比较全部 81 个逻辑节点，
总计 `8 * 81 = 648` 次逐元素 bit-exact 比对。

当前边界：执行冻结的 19-CIM/50-NFU engine 映射；dense descriptor 退回 NFU、
非 dense descriptor 错投 CIM、NOP、batch>1 和未来 ABI 数值版本都会
fail-fast。参考模型对两种 engine 使用相同的冻结整数算子语义，物理 Macro-CIM
的命令/延迟/握手正确性由 RTL E2E 单独签核。尚未冻结的 `lut_hash32` 不被当作数值语义，但 LUT section 本身已受
section SHA-256 和 manifest hash 保护。
