# ABI2 / W8A8 RTL 主线状态

本目录已经从“隔离迁移切片”升级为当前生产意图的 ABI2/W8A8 RTL 主线。`abi2_kws_core.sv` 已把 descriptor 装载与原子发布、整程序 preflight、输入/输出搬运、69 条 descriptor 调度、NFU、Macro-CIM、shared post-op、packed-A8 SPAD、completion/IRQ 串成完整链路。当前冻结的 sample0 真实 W8A8 fixture 已通过 XSim 全网 E2E：69 条 descriptor 全部退休，其中 19 条 dense 算子走 Macro-CIM，50 条非 dense 算子走 NFU；统一 ABI2 回归共 24 个 self-checking testbench。

ABI2 是直接 W8A8 数据通路：activation 以 signed A8 存在 SPAD，dense engine 把 A8 K64 向量直接送入 N64/M8/R18/ACC24 Macro-CIM。ABI2 中没有 legacy v1.2 的 A24→A8 fast precision bridge，也没有 A24 exact-three-slice 路径。

## 总体执行链路

```text
bus-neutral cfg/model loader
  -> dual-bank descriptor staging + atomic COMMIT
  -> START metadata snapshot + whole-program preflight
  -> 4,040-value signed-A8 input loader
  -> descriptor sequencer
       dense CONV2D/PWCONV/FC -> CIM dense engine -> Macro-CIM
       DWCONV/AVGPOOL_H/RESADD/GAP_W -> NFU
       COPY -> dedicated COPY engine
  -> shared post-op -> atomic packed-A8 SPAD commit
  -> 12-logit/two-beat output writer
  -> held completion + level IRQ
```

`abi2_kws_core` 的外部接口目前是协议无关事务接口，便于定向 DV，也为后续 AXI-Lite/APB 配置 adapter 和 AXI data/model loader 保留清晰边界；当前目录并不包含可直接接 SoC 的 AXI 协议顶层。

## 已实现模块与责任

| 模块 | 当前 RTL 责任 |
|---|---|
| `abi2_desc_decode.sv` / `abi2_desc_to_runtime.sv` | 解析并校验 128-bit ABI2 descriptor，在产生计算或 SPAD 副作用前形成带 job/op/descriptor identity 的 runtime command。 |
| `abi2_descriptor_store.sv` | 双 bank descriptor store；CPU/adapter 写 inactive staging bank，经 byte-valid 扫描后原子 COMMIT，执行期间 active snapshot 不变。 |
| `abi2_param_record_decode.sv` / `abi2_param_program_reader.sv` | 解析 parameter header/body，校验 record 类型、范围、长度、LUT 映射与 descriptor 绑定。 |
| `abi2_program_preflight.sv` | START 后逐 descriptor、逐 parameter program 做整网 fail-closed 预检；非法程序不会进入 input/execute 阶段。 |
| `abi2_job_sequencer.sv` / `abi2_kws_job_controller.sv` | 顺序取指、Barrier/role-swap 统计、命令退休、任务阶段控制、soft-abort drain、completion/IRQ。 |
| `abi2_model_mem.sv` | 四个 2 KiB W8 bank、四个 512×128-bit parameter bank 和 3,072-byte LUT 的可综合功能存储/loader 边界。 |
| `activation_spad_a8.sv` | 四 bank packed-A8 ACT/F1 scratchpad、logical A/B role、lane-mask 读写、边界检查和 backpressure。 |
| `abi2_input_loader.sv` / `abi2_output_writer.sv` | 64-bit 流与 WHC/C4 packed-A8 SPAD 间搬运；当前 KWS job 固定输入 4,040 个 A8、输出 12 个 A8。 |
| `abi2_nfu_engine.sv` | 执行 W8A8 非 dense 算子：DWCONV、AVGPOOL_H、GAP_W、RESADD；生成四 lane ACC32 packet，RESADD 保留三分支 A8 sideband 到 shared post-op。 |
| `abi2_cim_dense_engine.sv` | 执行 direct-A8 dense CONV2D/PWCONV/FC；收集单个 K64 tile、按 M8 分组编程 Macro、接收 8×ACC24 并输出四 lane ACC32 packet；不存在数字 dense fallback。 |
| `abi2_copy_engine.sv` | 独立 COPY 路由，支持 packed-A8 tail、同 buffer 重叠时 snapshot/memmove 语义、bounds error、backpressure 和 flush。 |
| `abi2_output_math.sv` / `abi2_postop_lane.sv` / `abi2_shared_postop.sv` | 参数驱动的 affine、SSN、pool scale、RESADD common-shift、RNE、ReLU、SiLU LUT 和 A8 saturation；四 lane 共享 parameter/LUT 访问。 |
| `abi2_spad_commit.sv` / `abi2_execute_fabric.sv` | 严格 dispatch、engine/post-op 原子接令、ACC/RESADD sideband mux、四 lane 原子 SPAD 写入、identity/count/last 检查与 descriptor retirement。 |
| `abi2_kws_core.sv` | 集成上述模块并导出配置、模型装载、输入/输出、completion/IRQ、trace 和物理 Macro-CIM pin boundary。 |

ABI 常量、字段宽度和容量仅来自 `spec/abi2/kws_npu_abi2.json` 自动生成的 `generated/abi2/kws_npu_abi2_pkg.sv`；RTL 不维护第二套手写 ABI 编码。

## 调度、退休与恢复契约

- engine dispatch 是唯一且 fail-closed 的：`CONV2D/PWCONV/FC` 必须为 `ENGINE_CIM`，`DWCONV/AVGPOOL_H/RESADD/GAP_W` 必须为 `ENGINE_NFU`，COPY 进入 dedicated engine。dense descriptor 不允许落入 NFU fallback。
- 计算类 command 只有在对应 engine 与 shared post-op 同一周期均 ready 时才被原子接受，避免一侧启动、另一侧丢命令。
- engine completion 只表示算术 packet 已全部发出；只有最后一个 post-op packet 已被 `abi2_spad_commit` 明确写入、累计 lane count 等于 `expected_output_count`、job/op/descriptor identity 一致且所有子模块 quiescent 后，sequencer 才收到一次 retire。
- 所有 ready/valid payload 在 backpressure 下保持稳定；参数、LUT、Weight、SPAD 与 Macro 的 accepted outstanding transaction 均有明确 owner。
- `soft_abort_i` 是有 completion 的任务级中止：控制器停止新工作，保留 owner 并排空已接受事务，然后返回 ABORTED completion。`flush_i` 是与 model memory/SPAD 同一恢复域的系统级 hard cancel，立即取消架构任务和 outstanding ownership，不产生旧任务 completion。
- runtime error 在第一处可见错误上 fail closed；错误任务不会继续提交新 tensor，也不会被报告为成功退休。

## sample0 69-op RTL E2E 签核

`tb/v1/unit/abi2_kws_full69_e2e_tb.sv` 使用 `build/w8a8_rtl_fixture_s0/`。testbench 中的 `$readmemh` 只负责读取受哈希约束的仿真 fixture；它随后通过 `abi2_kws_core` 的可综合 loader/config 边界装载 Weight/Parameter/LUT 和 69 条 descriptor，不是 production RTL 的文件初始化路径。

该测试完成并检查：

- 输入为 sample0 的 `W101×H40×C1`、共 4,040 个 signed-A8 值；输出严格为 2 个 64-bit beat、12 个 A8 logits。
- 对每次 accepted execution write 做 descriptor identity/地址/数据检查，共逐元素比较 69 个 descriptor 边界的 418,588 个 A8 值，而不只比较最终 logits。
- 69 条 descriptor 全部按序退休：19 CIM、50 NFU、44 Barrier、20 role swap、仅 index 68 带 LAST，最终 logical source 位于 physical A。
- 19 条 CIM 为 1×CONV2D、17×PWCONV、1×FC；其 descriptor index 为 `0, 1, 5, 10, 12, 16, 21, 23, 27, 32, 37, 42, 44, 48, 53, 58, 63, 66, 68`。
- 50 条 NFU 为 25×DWCONV、12×AVGPOOL_H、12×RESADD、1×GAP_W。测试逐条证明所有 dense descriptor 都真正触发 Macro-CIM，且非 dense descriptor 从未触发 Macro-CIM。
- completion 与 IRQ 在下游 backpressure 下保持同一电平和稳定 payload；acknowledge 后 core 返回 idle，整个任务无 runtime error。

### 冻结 provenance 与哈希

| 对象 | 大小/范围 | SHA-256 |
|---|---:|---|
| 上游 QAT checkpoint `hw_qat_w8a8/best.pth` | 323,174 B | `4fbe339b46c17815acb9961d6fb51ac7ec4264a19a908e2034814907230106dd` |
| canonical W8A8 tensor bundle | 416 tensors / 37,900 B | `196c0577b0aecaf5943b672b24e0b450bc4fe9ad78aaa70001b0bb7fe51b9f07` |
| canonical bundle manifest | — | `f4893bbff1696393b384129598173977eb948e0f56b8d2ebd513314c61e1f282` |
| golden bundle | 8 real samples / 81 graph boundaries | `0259f5964d693d363f9f8d2192cb676f25a5ff4cf8c52967088fc6545e22653c` |
| golden manifest | — | `b99f4f9a000dda147c57b23a474610f1239481706ba2d12291794c691e9a83ee` |
| `build/w8a8_program/model_image.bin` | 448,732 B | `0968073eaf6bc61befb306953c574c52a15a8f78e57ae2c45e3ed21fc224bf6f` |
| image manifest | — | `70bc8105849feec8d37a8095ea33039d92dae5ef0717287762e2c56a5c0a9cab` |
| production attestation | — | `7bdcc98d9ef572cad52b1641b3db791385b224ec89c54ce67c442180d91a63df` |
| descriptor payload | 69×128 bit | `b9653ecf20d04b69bc6b7215f5014de8c2055122c2077ab93cd8a0be8fafcd91` |
| logical W8 weights | 6,864 / 8,192 B | `8263fa82db61f15866c8f491eb7047e711b0f30459fbe255266739c0ca588f87` |
| parameter records | 1,700 / 2,048 records | `13201ebe3db7dd8639283ec8659fdbdbe935fe82f7611ba4da6eb8e27f70e71e` |
| LUT payload | 3,072 B | `28237731da3c2ff370c5e8a7572c5000d5456bb32c4ce6668aad6dd9b7d70318` |
| sample0 fixture manifest | complete fixture inventory | `098e20beedf1438b064c19b208370592e2ec4a6ff72fc5c31c3334d702785d22` |
| sample0 input payload | 4,040 A8 | `9c7f8f97870f4037f759e98e1ee559ab142dd6f57df296bb03c5dbaa89661e28` |
| sample0 69-boundary golden payload | 418,588 A8 | `13002272a9e3fd25101be15bc67a23fdf098471b1a2131496532ec2ee1d760fa` |
| sample0 12-boundary pre-LUT payload | 18,584 A8 | `ce1075c766b9d070cd28164c7c968ec274582f18beddb4e2a16e00ce287756e6` |

当前 program identity 为 `program_id=0x4b571069`、`model_id=0x4b575369`。回归 runner 在编译 full69 fixture test 之前会先验证 fixture manifest 本身及清单内每个 artifact 的 byte count 和 SHA-256，任一缺失或漂移都会 fail closed。

## 验证命令

在仓库根目录运行：

```text
make abi2-rtl-policy
make abi2-rtl-compile
make abi2-rtl-unit
make abi2-rtl-full69
make abi2-all
```

只运行 full69 RTL E2E：

```text
python -B scripts/run_abi2_rtl_regression.py --test abi2_kws_full69_e2e_tb
```

复核现有 sample0 fixture 与签名 image/golden 是否 byte-exact：

```powershell
$env:KWS_W8A8_BUNDLE_DIR = "C:\models\bcresnet_w8a8_v1"
python -B tools/export_kws_w8a8_rtl_fixture.py `
  --image build/w8a8_program/model_image.bin `
  --manifest build/w8a8_program/manifest.json `
  --golden-bundle "$env:KWS_W8A8_BUNDLE_DIR\golden" `
  --sample-index 0 `
  --out-dir build/w8a8_rtl_fixture_s0 `
  --check
```

`scripts/check_abi2_rtl_policy.py` 会检查 production filelist：生成的 ABI package 必须排第一、源文件不得逃出 ABI2 RTL 目录，并硬性禁止 `initial`、`$readmemh/$readmemb` 和仿真文件 I/O。当前 runner 的 24 个测试覆盖 package/decode/store/sequencer、parameter/preflight、model memory、SPAD/DMA payload、NFU、CIM、post-op、COPY、execute fabric、job controller 和 full69 E2E。

## 已知限制

- 当前完整 RTL 数值签核只覆盖 8 个真实 golden sample 中的 sample0；其余 7 个样本尚未逐个跑完 69 条 descriptor 的 RTL tensor trace，不能把 sample0 E2E 等同于多样本 RTL accuracy signoff。
- full69 使用 `tb/v1/models/abi2_cim_macro_model.sv` 的 pin-level 行为模型。真实 N64/M8/R18/ACC24 Macro 的 netlist/liberty/LEF、时序/功耗、DFT/MBIST 和物理 wrapper 尚未交付或签核。
- `abi2_model_mem` 与 `activation_spad_a8` 是可综合功能模型/推断边界；尚未绑定目标 ASIC 工艺的 compiled SRAM/RF，也尚未完成 memory BIST、repair、scan 隔离及物理 bank 布局。
- `abi2_kws_core` 尚无 AXI-Lite/APB 与 AXI4 protocol adapter；当前 model/image hash 由软件工具与 test runner 验证，RTL 内没有镜像 SHA-256 计算器或 secure-boot 身份认证。
- 当前实现以位精确正确性为优先：NFU 的 tap/reduction 主要顺序执行，CIM 每次只收集一个 K64 tile、实例化一颗逻辑 Macro 且没有 position reuse；尚未达到最终吞吐、带宽和能效目标。
- 还未完成目标 ASIC 流程的 lint waiver、CDC/RDC、formal、功能覆盖率、门级仿真、STA、功耗/面积和 DFT signoff。

## 下一阶段

1. 将 full69 test 参数化到剩余 7 个真实样本，保留逐 descriptor 418,588-element 等价检查，并增加 12 个 pre-LUT 边界和 saturation counter 的直接观测；完成多样本 logits/分类一致性门禁。
2. 接入真实 Macro-CIM deliverables，建立行为模型与 netlist/门级结果的同向量 equivalence，并完成 Macro 错误、program/compute latency、reset/abort 和 backpressure 联调。
3. 为 Weight/Parameter/LUT/SPAD 绑定目标工艺 memory macro，补齐 MBIST/repair/DFT wrapper；在此基础上完成综合、STA、功耗和面积闭环。
4. 增加 AXI-Lite/APB 配置与 AXI data/model loader adapter，验证 CSR、descriptor staging/COMMIT、START、DMA、completion/IRQ 和错误恢复的 SoC 级 E2E。
5. 在不改变 ABI2 数值契约的前提下做性能版：NFU DOT4/DW_TAP4、增量 AGU、dense sliding-window/activation replay、Macro position reuse，以及有 PPA/带宽证据后再评估多 Macro OC-shard。
6. 扩充非法 descriptor/parameter、存储越界、Macro fault、soft abort/hard flush、随机 backpressure 和 reset 时序的 assertion/formal/coverage 门禁。
