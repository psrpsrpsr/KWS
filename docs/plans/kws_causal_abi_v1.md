# KWS causal ABI 2.1 决策记录 v1

日期：2026-10-20。适用范围：全因果网络迁移 G1 的二进制、译码和有限张量时间寻址。
实施总计划见 [迁移计划](kws_causal_rtl_migration_v1.md)；生产二进制唯一权威源是
[ABI schema](../../spec/abi2/kws_npu_abi2.json)。本记录不代表 G2 数值精度、完整网络 RTL、
PCM 前端或物理时序门禁已经通过。

## 1. 编码和向后兼容

采用显式 `causal_w`，位置为 descriptor W0[26]。W0[31:27] 仍为零保留位。
`pad_mode` 原编码不变：0=VALID、1=SAME_ZERO、2=VALID_H_SAME_W、3=ILLEGAL。
禁止把原非法值 3 重新定义为 causal。

schema revision 从 7 升为 8；本版 schema SHA256：
`a42ce535663699895b324ba24a35d9a6fe212e72b58b3fa4bae2bbc101c2995b`。
descriptor major 2、parameter major 2、parameter record version 0 及 W8A8 数值 profile 2
保持不变。已有 descriptor 缺省 `causal_w=0`，其他字段和生成出的旧 descriptor 字节保持原语义。
新增 bool 字段只接受 `0/1/False/True`。

镜像版本为 ABI 2.0 或 2.1，按 descriptor 所需能力选择：

- 没有 causal descriptor：header minor=0，`CAUSAL_W_REQUIRED=0`。
- 至少一个 causal descriptor：header minor=1，header flags bit1 `CAUSAL_W_REQUIRED=1`。
- 原 flags bit0 `ACC24_PROVEN` 不变。其他 flags 位继续拒绝。
- minor=1 而无 causal descriptor、minor=0 却含 causal descriptor，均拒绝。
  header minor 与 capability flag 不一致也拒绝，不能仅依赖 metadata 文本声明。

镜像打包器从实际 descriptor 自动选择 minor 和 capability；校验器解析全部 descriptor，
在装载之前检查 header、manifest、section hash、参数及能力是否相符。
旧 revision 7 sidecar 仅在 SHA 精确匹配保留的基线 schema、minor=0 且无 causal descriptor 时兼容。
不得接受任意旧 SHA，也不得通过更新旧资产 manifest 的 SHA 绕过校验。

| 执行端/reader | 旧 2.0 镜像与无 causal descriptor | 新 2.1 镜像与合法 causal descriptor | 错配版本/flag/descriptor |
|---|---|---|---|
| 冻结的旧 host reader | 接受原基线 | 拒绝 minor=1 | 拒绝 |
| 新 host reader | 接受经核验的旧 schema 或当前 schema | 接受完整验证通过的镜像 | 拒绝 |
| 冻结的旧 RTL decoder | 按原语义处理 | bit26 属于 reserved，拒绝 | 不解析镜像 header；仍执行旧 descriptor 校验 |
| 新 RTL decoder，`SUPPORT_CAUSAL_W=1` | 按原语义处理 | 支持下述受限组合 | 拒绝非法 descriptor |
| 新 RTL decoder，`SUPPORT_CAUSAL_W=0` | 按原语义处理 | 返回 capability error `0x0d` | 拒绝非法 descriptor |

**硬件边界：** 现有 preflight 接口只接收 descriptor count、parameter/LUT used prefix，
没有原始 image header、minor 或 flags 输入；本次没有增加硬件镜像解析或 SHA 电路。
header 能力交叉验证属于 host loader，RTL 的拒绝依据是实际 descriptor bit26 和合法性。
`abi2_program_preflight` 将 `SUPPORT_CAUSAL_W` 传给 runtime decoder，确保不支持或非法
descriptor 在读取该 descriptor 的参数、发起执行前失败。编译期参数不是新增 CPU CSR。

## 2. 几何和 tap 顺序

仅允许 `CONV2D` / `DWCONV`、时间 kernel K3 或 K5、时间 stride=1、
pad_mode 为 SAME_ZERO 或 VALID_H_SAME_W 时置 `causal_w=1`。
VALID_H_SAME_W 原有 NFU-only 约束保留；不会为了 causal 放宽成 dense NFU fallback。
PW、FC、pool、RESADD、COPY、NOP 及时间 K1 不允许置位。

```text
causal_w = 0: W 轴仍按原 pad_mode 解释
causal_w = 1: pad_w_before = dilation × (kernel_w − 1)
              pad_w_after  = 0
tap t 读取 input_w = output_w − (kernel_w − 1 − t) × dilation
```

所有情况下 tap0 仍对应权重的第一个时间 tap，不反转权重。输出尺寸统一按
`(input + pad_before + pad_after − effective_kernel) // stride + 1` 推导。

| 网络部位 | 原 pad_mode | causal_w | H 轴行为 | W 轴行为 |
|---|---|---:|---|---|
| head K5×5 | SAME_ZERO | 1 | SAME，H stride=2 保留 | 左补4，右补0 |
| 12 个 temporal K1×3 DW | SAME_ZERO | 1 | 既有 H geometry | 左补2d，右补0 |
| classifier K5×5 DW | VALID_H_SAME_W | 1 | VALID，禁止补成 SAME_H | 左补4，右补0 |
| frequency-only / K1 / 其他算子 | 原值 | 0 | 不变 | 不变 |

有限张量执行的 CIM / NFU 在原有 geometry preparation 阶段保存新的左 padding，
不增加流水级，不改变 Macro、SPAD、post-op 或 completion 的握手边界。
stream 执行继续使用 controller 提供的 `time_base[t]` / `time_zero[t]`；
不能再次在 datapath 中叠加一次时间 pad。`causal_w` 随 runtime command 捕获，
不能依赖执行期间变化的实时配置。

## 3. 生成物和调用接口

只修改 JSON/schema 与 [generator](../../tools/abi2/gen_abi2.py)，随后生成 Python、C、SV：

```powershell
python tools/abi2/gen_abi2.py
python tools/abi2/gen_abi2.py --check
python -m unittest -v tools.abi2.test_abi2
```

生成 Python API：

```python
IMAGE_ABI_MINOR = 1               # 当前支持的扩展 minor
IMAGE_ABI_LEGACY_MINOR = 0
IMAGE_FLAG_CAUSAL_W_REQUIRED = 2

pack_image_header(..., image_abi_minor=0, flags=0)
pack_image_header(..., image_abi_minor=1, flags=IMAGE_FLAG_CAUSAL_W_REQUIRED)
validate_image_capabilities(minor, flags, has_causal_w=True_or_False)
```

缺省打包旧 header 仍为 minor=0；新 image packer 根据实际 program 自动选择。
`unpack_image_header` 校验版本/flag 组合；完整 `validate_image` 继续检查 descriptor 内容。
这是分层校验，不能把只调用 `unpack_image_header` 当作完整镜像验证。

## 4. 本轮检查与证据边界

本次 schema/generator Python 测试 38 项通过（包括 C header 编译检查，无 skip），
生成物一致性检查通过。新用例覆盖：

- 缺省 causal=0 与显式 causal=0 的 descriptor 字节完全一致。
- K3/K5 × dilation1/2/4/8；head SAME_H 与 classifier VALID_H。
- 非法 causal/opcode/kernel/padding/stride、保留 pad3、header 未支持 minor 与 flags。
- 已重算 CRC/hash 的“新版本配旧 descriptor”和“旧版本配新 descriptor”仍被拒绝；
  正确绑定的 causal 完整镜像通过。

保留首次失败说明：新增 head 几何用例最初沿用了模板 `dst_base=128`，
使 8,080-entry 输出跨度越过 8,192-entry 容量（8,208>8,192），被原有范围校验正确拒绝；
将该测试的目的地址改成 0 后，38 项全部通过。未放宽范围校验，未据此改 DUT。

RTL 定向 TB 已加入下列检查；**是否通过以本轮 runner 的冻结源码和实际报告为准**：

- `abi2_desc_decode_tb`：8 种 temporal 组合、2 种 H geometry、关闭 causal 能力时拒绝。
- `abi2_desc_to_runtime_tb`：causal flag 传入 runtime command。
- `abi2_program_preflight_tb`：合法 causal head、非法 causal K1 在参数访问前失败。
- `abi2_nfu_engine_tb`：classifier 35 个输出，加 8 种 temporal 共 1,400 个输出。
- `abi2_cim_dense_engine_tb`：head 36 个输出，加 4 种 temporal 共 420 个输出。

运算 golden 用直接年龄索引的独立标量点积；DUT 使用已寄存左 padding 的 AGU。
保留原随机/周期背压、取消与旧 descriptor 案例。以上单元级结果不代替全网、模型精度
或 PCM 的验收；历史非因果 PASS 不能作为本次修改后的 RTL 证据。

## 5. G2 和后续门禁

本次 ABI 扩展不改变 A8 架构边界、signed RNE、SSN group/OC 参数、残差 scale 对齐、
SiLU LUT、饱和顺序及 INT32/INT64 溢出拒绝规则。**Q20 导出不能直接视为本 ABI golden。**
G2 仍须从冻结 full-causal checkpoint 新导出权重、全部 scale/bias/shift、SSN、
LUT、GAP 与 FC 参数，独立图与 packed reference 每一架构边界逐位比较。

如果新参数超出现有乘数、offset、shift 或 overflow 证明范围，应保留失败证据并回到
数值设计；禁止截断、钳位参数或放宽 validator 来强行通过。精度阈值未经用户指定，
只能报告新协议下的实际结果，不能自行用“相近”作为精度发布标准。

时间 schedule 必须独立传播 future 和 past support；不能用 `2*lag` 推导 causal 历史。
G3/G4 应证明 lag=0、past support=116、first decision=100、first full context=216，
以及 residual 同帧、GAP102槽、startup/STOP/ABORT/generation 行为。FE 域适配、
连续音频准确率、吞吐和时序继续由总迁移计划的独立门禁约束。
