# KWS-NPU RTL 状态

## ABI2 / W8A8 当前主线

`rtl/v1/abi2/abi2_kws_core.sv` 已完成生产意图的 sample0 69-op W8A8 RTL E2E，不再是“刚开始的隔离迁移切片”。当前完整链路为：

```text
bus-neutral cfg/model load -> descriptor staging/atomic COMMIT
-> START snapshot + full-program preflight -> 4,040-value A8 input
-> sequencer -> execute fabric -> shared post-op -> packed-A8 SPAD
-> two-beat/12-logit output -> completion/IRQ
```

冻结程序的 69 条 descriptor 已全部退休：19 条 dense `CONV2D/PWCONV/FC` 严格走 direct-A8 Macro-CIM，50 条 `DWCONV/AVGPOOL_H/RESADD/GAP_W` 走 NFU；同时检查 44 个 Barrier、20 次 role swap、418,588 个逐 descriptor A8 中间结果以及最终 12 logits。ABI2 dense path 直接将 A8 K64 输入 N64/M8/R18/ACC24 Macro，不使用 legacy A24→A8 fast bridge，也没有 NFU dense fallback。

当前统一门禁包含 24 个 ABI2 self-checking testbench。full69 固定使用 `build/w8a8_rtl_fixture_s0/`：fixture manifest SHA-256 为 `098e20beedf1438b064c19b208370592e2ec4a6ff72fc5c31c3334d702785d22`，model image SHA-256 为 `0968073eaf6bc61befb306953c574c52a15a8f78e57ae2c45e3ed21fc224bf6f`，descriptor payload SHA-256 为 `b9653ecf20d04b69bc6b7215f5014de8c2055122c2077ab93cd8a0be8fafcd91`，69-boundary golden payload SHA-256 为 `13002272a9e3fd25101be15bc67a23fdf098471b1a2131496532ec2ee1d760fa`。完整 provenance、模块责任和 hash 清单见 `rtl/v1/abi2/README.md`。

验证入口：

```text
make abi2-rtl-policy
make abi2-rtl-compile
make abi2-rtl-unit
make abi2-rtl-full69
make abi2-all
python -B scripts/run_abi2_rtl_regression.py --test abi2_kws_full69_e2e_tb
```

当前边界是：只完成 sample0 的整网 RTL 数值签核；物理 Macro 仍由 pin-level 行为模型代替；core 暂为 bus-neutral 接口，尚未增加 AXI-Lite/APB/AXI protocol adapter；片上 memory 尚未绑定目标 ASIC compiled SRAM，也未完成 STA/PPA/DFT/CDC/RDC/formal/coverage signoff。下一阶段优先扩到其余 7 个真实样本和 pre-LUT/saturation trace，然后接入真实 Macro 与 memory views、补 SoC protocol wrapper，最后做 NFU tap/reduction、CIM window reuse 和多 Macro 的性能优化。

## Legacy ABI v1.2 / A24 回归基线

以下内容记录旧 `kws_npu_top` 的 ABI v1.2/A24 FPGA/功能回归基线，供差分定位和兼容验证使用；本节中的“当前”均指 legacy v1.2 实现，不代表上述 ABI2/W8A8 主线。v1.2 使用原保留的 padding code 2 表达 Classifier 所需的纵向 VALID、横向 SAME，其数据链为：

`AXI-Lite adapter/cfg core -> inactive descriptor staging + atomic COMMIT -> START snapshot -> job_sequencer/decode -> NFU 或 Macro-CIM -> shared post-op -> activation SPAD -> AXI4 DMA -> completion/IRQ`

### Legacy 已实现

- 12-bit/4 KiB AXI-Lite 配置口分为协议 adapter 与协议无关 cfg core；支持 CSR、sticky DONE/ERROR/IRQ 和严格错误响应。
- 单 outstanding、64-bit AXI4 DMA，支持 burst 和 4 KiB 边界拆分。
- 生产默认 4,040-element KWS 输入和固定 12-element 输出 frontend，以及 abort 后 read discard / write zero-strobe padding。`input_loader` 默认接收 `W101×H40×C1` 的外部 WHC 顺序，并按 `bank=c mod 4`、`row=(w*H+h)×ceil(C/4)+floor(c/4)` 写入 activation SPAD；输入 DMA byte count 由 elaboration 的 W/H/C 乘积推导，使生产宽度中间 tensor 可经同一公开 AXI 接口做 standalone fixture，量产默认仍为 4,040 元素。
- 2×96×128 descriptor store：CPU 只写 inactive staging bank，按 byte-valid 检查后原子 COMMIT；active bank/count/generation/program ID 在 START 时一并快照，Sequencer 后续只读取该快照。
- 严格 descriptor 校验、model ID/profile/末条 `last` 校验与唯一 engine dispatch。
- A/B/P activation SPAD、逻辑 role swap、owner-checked 单端口路由。
- 片上 Weight/Parameter/LUT SRAM 及 owner-checked read router；Parameter SRAM 已扩为 4×512×128 bit（2,048 records/32 KiB），使用 11-bit index、9-bit row。
- NFU：COPY、RESADD、AVGPOOL_H、GAP_W、PW/FC/1×1 CONV signed DOT fallback。
- NFU spatial path：DWCONV 与非 1×1 CONV2D；`Kh,Kw∈{1,3,5}` 的 9 种组合、VALID/SAME_ZERO/VALID_H_SAME_W、stride-H 1/2、dilation 1/2/4/8、channel tail 与 padding-zero gather。非对称 padding code 2 只允许 NFU CONV2D/DWCONV，CIM、非 spatial 算子和 code 3 均由 decoder 拒绝。
- F1_P0/P1 可作为 `H=1` 的 C×W 张量供 DW1×3、PW/1×1 CONV 和 COPY 读取并写回；decoder、AGU、tap window 与执行单元统一拒绝非法 F1 高度。
- Spatial 权重布局：dense 为 `W[oc][tap*Cin+ic]`；DW 为 tap-major `W[tap][channel]`。Dense/DW 基址分别要求 16-byte/4-byte 对齐。
- AVGPOOL_H/GAP_W 的 reciprocal/scale 参数按规范广播同一 `param_base`。
- SSN 五段参数寻址：`param_base + channel*5 + min(floor(h*5/Hout),4)`；invalid tail lane 不产生虚假参数索引。
- CIM：PW/FC 与 dense CONV2D；数字接口目标为 `N64/M8/R18/ACC24`，逻辑前端按 `k=(tap_h×Kw+tap_w)×Cin+ic` 聚合 K64，支持 1/3/5 kernel、VALID/SAME_ZERO、stride/dilation 地址计算、Cin/K tail 与 padding 读抑制。`ceil(K/64)≤18`（`K≤1152`）只是单 Macro/engine 行深理论上限；当前系统还受 decoder `Cin/Cout≤32` 与单 descriptor 8 KiB compact Weight SRAM 容量约束。adapter 将 8 路 ACC24 符号扩展到 ACC40，engine 用 `16 position×8 output` PSUM 累加，再把 M8 拆成两个 4-lane packet 送入既有 shared post-op/SPAD。
- Header FAST_A8 空间快路径：批准 profile（CIM CONV5×5、Cin1、SAME、stride-H2/W1、dilation1、Hin≤40、Win≤101）使用 6 列 A8 滑窗 Line Buffer。每个真实 A24 输入只从 SPAD 读取并量化一次；输出为 512-bit K64（25 个 tap byte 加 39 个零）。每个 16-position tile 另有 1 KiB K64 replay cache，使第二个 M8 output group 不再访问 SPAD。静态 profile 判据失败时在任何副作用前选择通用 K64 gather；运行中错误直接上报，不做动态 fallback。
- shared post-op、参数读取、原子四 bank SPAD commit。
- engine response/result owner 检查、错误聚合、watchdog、barrier 和无死锁 DRAIN cleanup。
- `kws_npu_top` 静态互连；model-valid、model ID/profile 以及 Weight/Parameter/LUT 初始化文件可在 elaboration 时绑定。Descriptor 的生产路径由 CPU 运行时写 staging/COMMIT；boot descriptor init 参数仅为兼容/局部验证路径。默认 placeholder model 仍无效，软件 START 会被安全拒绝。
- 顶层 COPY 任务 E2E，以及 INPUT/OUTPUT DMA 中途 SOFT_ABORT、SPAD fault -> DRAIN -> 清状态 -> 后续任务成功的恢复 E2E。
- 顶层双 bank program swap E2E：程序 A 运行时 CPU 可 CLEAR/写入 inactive bank 的程序 B；BUSY COMMIT 返回 SLVERR 且 active metadata 不变；A 完成后 idle COMMIT 原子翻 bank/generation，再次 START 的数值结果确实来自 B。
- 顶层生产尺寸 Header O-01 one-op E2E：通过公开 AXI-Lite staging/COMMIT/START 下发一条 descriptor，仅 DMA `W101×H40×C1=4,040` 个原始输入，NFU 执行 `CONV5×5/SAME/stride-H2+BN+ReLU`，生成 `W101×H20×C16=32,320` 个 A24。验证一次 dispatch/NFU/post-op/commit、一次 Barrier/role swap、最终 physical B 全 tensor 逐元素 bit-exact、固定 12-word output DMA、IRQ/CSR 和零错误。
- 顶层生产尺寸 Header-CIM E2E：同一 5×5/SAME/stride-H2、400-byte 权重和 32,320-element golden 改由 `ENG_CIM` 执行；验证 1 个 K64 tile、2 个 M8 output group、64 次 Macro program、254 次 compute command、2,020 个逻辑窗口、4,040 次物理 SPAD 输入读取、M8 两拍排空、ACC40/shared post-op/commit、Barrier/swap、完整 tensor bit-exact 和零 A8 saturation。该 fixture 输入范围为 `[-63,63]` 且 `cim_pre_mult=1`，证明的是 A8 可精确表示层，不等同于真实 QAT 层准确率签核。
- 顶层 Header→Transition block0 W101 七 descriptor NFU-only E2E：同一个 runtime program 先生成 32,320-element Header feature map，再执行六算子 Transition，得到 `W101×H20×C8=16,160` 个 A24；全程只有一次 4,040-element 原始输入 DMA，中间 feature map 驻留 A/B SPAD、不 spill 外存。验证 7 次 dispatch/NFU/post-op/commit、0 次 CIM、5 次 Barrier、3 次 role swap、最终 physical B 全 tensor 逐元素 bit-exact、固定 12-word output DMA 与 IRQ/CSR。它覆盖 legacy T-07 的 block0；blocks 2/4/8 由下面三份 standalone 测试覆盖。legacy T-08 未签核，但 ABI2/W8A8 hybrid 69-op 已完成整网签核。
- 顶层 Normal BCResBlock 五 descriptor E2E：生成器从单一 JSON spec 产出 descriptor CPU command image 与 Weight/Parameter/LUT `.mem`；testbench 经公开 AXI-Lite 写入五条 staging descriptor、metadata、COMMIT，再发 START。Weight/Parameter/LUT 在 time zero 通过 `$readmemh` 装载；随后完成固定输入 DMA -> descriptor fetch/decode -> 五次真实 NFU launch -> parameter fetch/shared post-op/SPAD commit -> descriptor 0/3/4 Barrier -> descriptor 4 role swap -> 输出 DMA/B response -> completion/IRQ，并逐项比对 12 个 DMA 输出和最终 Physical-B 中全部 144 个元素。
- 顶层 Transition T-05 六 descriptor NFU-only E2E：公开 AXI-Lite 写入并原子发布 `PW+BN+ReLU -> DW3x1+SSN -> AVGPOOL_H -> DW1x3+BN+SiLU -> PW -> RESADD(no-shortcut)+ReLU`；验证 6 次 NFU/0 次 CIM launch、descriptor 0/1/4/5 四次 Barrier、descriptor 0/5 两次 role swap、全部 1,920 个最终元素、SiLU 多 LUT 地址、随机 DMA 反压、IRQ/CSR 和零错误。该 standalone fixture 用 `W12,Cin16,Cout8,H20` 直接注入中间 tensor，并以剩余 200 个 poison 元素检查 d0 不越界；生产宽度 W101 由上述 Header→Transition block0 链覆盖，W12 仍作为独立六算子与越界回归保留。
- 顶层生产宽度 Transition blocks 2/4/8 E2E：三份真实 QAT image 分别覆盖 `8→12,H20→10,stride2,dilation2`、`12→16,H10→5,stride2,dilation4`、`16→20,H5→5,stride1,dilation8`；CPU 经 AXI-Lite 发布六条 descriptor，中间 tensor 经按 W/H/C elaboration 的公开 AXI DMA 注入。除固定 12-word DMA 外，还从最终 logical ACT_SRC 按 bank/row 读回并逐元素比较全部 `12,120/8,080/10,100` 个 A24，因此覆盖全部空间位置、输出通道和 tail bank；block8 同时覆盖 F1 每 bank `505/512` 行的最紧容量边界。
- 顶层 Classifier 四 descriptor E2E：真实 QAT 参数执行 `DW5×5/VALID_H_SAME_W+shift -> PW20→32+BN+ReLU -> GAP_W -> FC32→12+bias`，从 10,100 个 A24 输入经公开 AXI DMA、四次 NFU dispatch/retire、三次 role swap、输出 DMA 到 IRQ 全链路通过，12 logits 与冻结 golden bit-exact。
- Legacy v1.2 完整 69-op NFU 公共顶层 E2E：CPU BFM 经 AXI-Lite 写入 `69×4` 个 descriptor word、提交 model/program/profile 后 START；AXI 仅输入原始 `101×40×1=4,040` 个 A24，Header 1 + 四个 Transition 24 + 八个 Normal 40 + Classifier 4 连续执行，中间 feature map 全部驻留 A/B/F1 SPAD。动态检查 69 次顺序 dispatch/NFU launch/engine response/commit、0 次 CIM、44 次 Barrier、20 次 swap、仅 index68 的 LAST、最终 physical A 的 12 logits、48-byte 输出 DMA/B response、一次 completion/IRQ 和零错误。冻结任务实测 TB `8,300,106` cycles、CSR `TOTAL_CYCLES=8,300,105`；Weight 使用 `6,864/8,192 B`、Parameter 使用 `1,621/2,048 records`、最大 ACT 每 bank `8,080/8,192`、最大 F1 每 bank `505/512`。该结果仅作为 legacy A24/NFU-only 对照；当前生产意图结果是上文 ABI2 的 19-CIM/50-NFU direct-A8 E2E。
- NFU 空间链路 golden：Header 5×5/SAME/stride-H=2/Cin=1/Cout-tail -> quiescent A/B role boundary -> dilation DW 3×1+SSN，逐 WHC 元素比对并覆盖扩容后的最终 parameter record 2047。
- NFU Normal BCResBlock 核心级 golden：`DW3×1 -> AVGPOOL_H -> DW1×3(F1_P0→P1) -> PW(F1_P1→P0) -> RESADD`，覆盖 Cout tail、扩容后的 SSN record 2047、三输入原位 RESADD、随机回压和算子边界排空；testbench 模拟 shared post-op commit 与最终 quiescent role swap，sequencer barrier 由独立控制测试覆盖。

### Legacy 构建选择

- RTL 实现 profile 由 `rtl/v1/include/kws_npu_impl.svh` 集中定义：
  `KWS_NPU_IMPL_FPGA=0`、`KWS_NPU_IMPL_ASIC=1`。`kws_npu_top.IMPLEMENTATION_P`
  是唯一选择源，默认 FPGA，以保持仿真与现有回归兼容；该参数向 descriptor/model
  memory 传播，综合脚本只负责给顶层传值。
- FPGA profile 会 elaboration `$readmemh` 初始化分支，允许 testbench/bitstream fixture
  使用非空 `*_INIT_FILE`。ASIC profile 完全不 elaboration 文件初始化分支；任一非空
  `*_INIT_FILE`、`BOOT_INIT_FILE` 或非法 `IMPLEMENTATION_P` 都会在 elaboration、simulation
  或 synthesis 时 `$fatal`，防止 ASIC 构建静默依赖文件镜像。
- ASIC profile 只是“无文件初始化依赖”的 RTL/综合边界；Weight/Parameter/LUT 仍需通过
  loader 或所选 macro 的生产装载路径提供内容。Descriptor 的直接数组是合法的
  standard-cell 综合基线，只有目标工艺 PPA/DFT 不满足或决定采用 compiled RF/SRAM 时
  才需要增加 backend wrapper，并非 ASIC profile 强制替换。
- ASIC v1.2 顶层把原始输入契约硬性固定为 `W101×H40×C1`；只有 FPGA/仿真 fixture
  可以通过 elaboration 参数注入其它 W/H/C 的中间张量，避免同一 ASIC ABI 身份产生不同 DMA 输入长度。
- `CIM_MACRO_IMPLEMENTATION_P` 明确区分三种 Macro 绑定：`0` 为 cycle-aware 行为模型，`1` 为真实 `cim_macro_top` wrapper，`2` 为综合 black box。默认仿真使用 0；OOC 综合脚本强制使用 2，避免把行为权重阵列误综合为数字逻辑；真实 Macro 构建使用 1 并加入交付的 RTL/netlist/liberty 视图，顶层 pin ABI 不变。
- `model/v1/model_meta_pkg.sv` 当前仍是生产构建的安全 placeholder，默认 `MODEL_IMAGE_VALID=0`。Header、Header→Transition、Normal 与 Transition generated-image E2E 通过顶层 elaboration 参数绑定各自 fixture metadata 与 Weight/Parameter/LUT `.mem`；不会意外让默认开发 bitstream 接受 START。
- 当前生成器兼容原 v1.1 五种 kind，并新增 v1.2 `transition_w101`、`classifier_w101`、`kws_nfu69`；支持真实显式 INT8 权重、逐 record 参数、GAP/FC/COPY golden、14 文件 v1.2 image 和严格 69 条索引/拓扑/容量检查。`final_tensor.mem` 让公共顶层 TB 逐元素检查完整输出张量，而不只检查固定的 12 个 DMA 输出。`tools/export_kws_qat_specs.py` 直接读取冻结 QAT checkpoint 并校验源 hash，导出真实 QAT spec；`descriptors.mem` 始终是供 CPU/BFM 写配置口的命令镜像，不是 DUT descriptor ROM 初始化文件。

### Legacy 验证命令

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
python scripts/run_v1_regression.py --test kws_npu_top_kws_nfu69_e2e_tb
python scripts/run_v1_regression.py --compile-only
python scripts/run_v1_regression.py
python scripts/check_v1_impl_profiles.py
make v1-fpga-synth-check
make v1-asic-synth-check
vivado -mode batch -source scripts/check_v1_synth.tcl -tclargs fpga
vivado -mode batch -source scripts/check_v1_synth.tcl -tclargs asic
vivado -mode batch -source scripts/check_v1_spad_synth.tcl
vivado -mode batch -source scripts/check_v1_spatial_synth.tcl
vivado -mode batch -source scripts/check_v1_cim_spatial_synth.tcl
vivado -mode batch -source scripts/check_v1_cim_header_fast_a8_line_buffer_synth.tcl
```

`make v1-synth-check V1_IMPL=fpga|asic` 是同一综合入口；`make v1-profile-check`
会运行 FPGA 文件初始化正向测试，以及 ASIC 非空初始化/非法 profile 的预期失败测试。

Legacy v1.2 默认回归包含 44 个 self-checking testbench，其中完整 69-op NFU 公共顶层 E2E 是约 125 秒的长测试；Classifier、blocks 2/4/8 与 full-KWS 均已分别 PASS。ABI2 另有上文所列 24 个测试。每个 legacy 测试会重新编译、展开并仿真完整
`rtl/v1/files.f`，以避免单测仅通过局部 stub 而掩盖顶层接口漂移。

Vivado 2021.1 的完整顶层 OOC 真综合为 0 error、0 critical warning、0 latch。
默认 metadata 的 `MODEL_IMAGE_VALID=0` 会裁剪不可达计算路径，因此顶层利用率不能代表
最终模型；独立 SPAD 综合脚本会强制检查 `48×RAMB36E1 + 8×RAMB18E1`，防止
大容量 activation RAM 退化为 LUTRAM 或寄存器。

独立 `nfu_spatial_engine` OOC 综合为 0 error、0 warning、0 synthesis critical warning、0 latch、
0 black box；功能优先版本约为 3442 LUT、1614 FF、11 DSP48E1。该数字包含地址计算
乘法器和四路 A24×W8 MAC，不代表下一阶段 16-MAC 性能版的最终资源。

### Legacy 未收敛与 ABI2 已替代项

- 当前 6 列 Header Line Buffer 和 16×K64 replay cache 已功能/E2E/OOC 综合闭环，但尚未做目标 ASIC 工艺的 PPA/STA/DFT 签核。FPGA OOC 将 240-byte 多读口列缓存实现为寄存器/LUT（约 4,659 LUT、2,473 register、1 DSP）；该数值只暴露多读口 mux 成本，不能作为 ASIC 面积。下一阶段需比较“寄存器列缓存、banked SRAM+顺序 window build、Activation Tile Replay fallback”三种实现。
- 通用 K64 spatial gather 仍为逐元素功能参考路径；只有批准的 Header profile 使用滑窗。若要让其他 dense spatial 层走 CIM，必须先为其冻结 line-buffer 容量、端口、dilation/stride profile 与 PPA 上限。
- spatial frontend 单元支持 stride-W2 地址数学，但当前 descriptor ABI v1.2 仍只有一个 `width` 字段且 decoder 仍将 CONV2D/DWCONV 限制为 stride-W1；Header 所需 stride-H2 已完整顶层闭环。若整网需要 stride-W2，须先冻结输入/输出宽度编码语义再放开 decoder。
- Legacy v1.2 CIM CONV2D 使用 A24→A8 fast bridge；Header fixture 因输入本来处于 INT8 范围而零饱和、数值精确。该限制不适用于 ABI2：ABI2 SPAD/engine 是 direct A8，69-op hybrid 已直接以 A8 K64 驱动 Macro-CIM，因此不需要 A24 bridge 或 exact-three-slice。
- 最终吞吐版 8-stage post-op pipeline。
- 当前 Normal fixture 生成器会构造零 reserved bit 并校验 round/shift；未来 QAT 生产导出器也必须执行同等检查，因为当前 post-op 不会单独上报参数格式错误。
- Legacy 69 条 NFU baseline 保留为 A24 差分参考。原计划中的“逐 descriptor 比对与 Hybrid CIM/NFU 整图闭环”已在 ABI2 sample0 完成：69 个边界共 418,588 个 A8 值逐元素检查，19 CIM/50 NFU；尚余工作是扩展到其余 7 个真实样本并完成多样本 RTL 准确率签核。
- N64/M8/R18 真实 Macro 尚未交付；当前完成的是行为模型、adapter、真实 wrapper pin contract 和受控 black-box 综合边界。仍需真实 Macro 的时序/netlist/liberty/LEF 联调、STA、面积功耗、DFT/MBIST 与物理收敛。
- 当前只实例化一颗 Macro；cluster 接口按 N64/M8 数据宽度整理完成，但第二颗 Macro 的 OC-shard/K-shard、结果 join/reduction 和带宽收益尚未实现。应先用 cycle/PPA 数据证明第二颗实例的收益。
- Descriptor ABI 已升为 v1.2 以加入非对称 padding；N16/M2→N64/M8 仍属于独立的 Macro microarchitecture revision，生产装载器后续必须同时校验 ABI 与 Macro revision。
- Header Line Buffer fixture 当前只证明 saturation count 为零；Header scalar quantizer 的正/负饱和端点与 counter clear 仍需定向 DV。通用 64-lane precision bridge 已覆盖对应边界，但不能替代 Header 专用路径的覆盖。
- 当前 generic `descriptor_store` 是可综合的直接数组基线；Vivado OOC 未推断 BRAM，但该 FPGA 结果不能决定 ASIC 物理介质。ASIC 综合可以直接将其实现为 standard-cell 寄存器阵列/译码/MUX。当前 v1.2 保持两组 96×128-bit 数据、逐 byte valid、active/staging 并行访问和原子 COMMIT 语义；先在目标工艺评估当前实现的面积、时序、动态/漏电功耗与 scan 代价。只有结果不满足或明确采用 compiled RF/SRAM macro 时，才抽象 `descriptor_bank_mem` 并适配同步读、CLEAR/COMMIT、MBIST/repair。
- NFU 当前 DOT fallback 为每周期 4 个输出通道 × 1 个 K scalar，功能正确但不是最终吞吐配置。
- NFU spatial 当前是位精确参考路径：四路 MAC、单 tap staging，dense `oc*K` 地址仍含运行期乘法；下一阶段替换为 DOT4/DW_TAP4（16 MAC/cycle）、宽 tap RF 与增量地址生成。
- Legacy W101 Header、Transition blocks 0/2/4/8、Classifier 四算子和 69-op NFU-only 已完成公共顶层闭环；Hybrid Full-KWS、逐层 trace compare 和 dense CIM 强制路由现已由 ABI2 sample0 E2E 覆盖，不再列为未实现项。剩余签核与性能工作以上文 ABI2 的限制和下一阶段为准。
