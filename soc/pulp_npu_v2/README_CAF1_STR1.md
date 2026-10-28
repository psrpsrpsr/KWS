# 当前 SoC 入口：KWS V3 / 目录整理 R1

当前默认 VB31/VP31、N32/M4、STR1-only，生产顶层为 `../../rtl/kws/soc/abi2_kws_axi_top.sv`。
`rtl.json` 为 58 组 / 699 条，`sim.json` 为 80 组 / 798 条（保留原 ibex 重复项，797 个唯一文件）。
两份 JSON/TXT 清单及 `filelists_v3_layout_r1.zip` 对应本轮目录；保留各组宏定义及 include 选项。
`filelists_caf1_str1.zip`、`filelists_v3_str1.zip` 和下文均为历史快照，不能作为当前构建入口。

当前目录和命令见 [RTL 目录指南](../../docs/architecture/kws_rtl_layout_r1.md)，
验收见 [R1 记录](../../docs/versioning/versions/kws-rtl-layout-r1-20261028.md)。
构建时从整个项目根执行 `python tools/build_kws_soc_manifests.py --check`。
完整 SoC 源码分组编译通过，XSim 2021.1 的原 fpnew 展开限制仍存在。

---

以下是 CAF1 阶段的历史说明，保留其当时的数量、路径及模型名称。

# CAF1 / STR1 1.1 SoC 构建入口

本目录已接入仓库根目录的 CAF1 因果 NPU。模型、Hamming FE 和整数计算 ABI 沿用已有认证资产；本轮变更的是 STR1 会话协议、SoC 控制与音频连接。

## 使用哪个清单

| 文件 | 用途 |
|---|---|
| `rtl.json` | 当前正式 RTL 清单，58 组、705 个文件条目 |
| `sim.json` | 当前仿真清单，80 组、804 个文件条目 |
| `rtl.sources.txt` / `sim.sources.txt` | 与对应 JSON 完全同序的源文件路径；不包含分组宏定义和 include 设置 |
| `filelists_caf1_str1.zip` | 当前四份 JSON/TXT 清单的同步打包 |
| `filelists.zip` | 用户提供的原始清单快照，保留原字节，不代表当前接入版本 |

构建时保留 JSON 中每一组的 `defines`、`incdirs` 和 `file_type`。不能仅将 TXT 当作完整的编译选项。当前两份清单各只选择一份 NPU top 和数值 ABI package；`sim.json` 中 `ibex_register_file_ff.sv` 的重复条目沿用原清单，804 条对应 803 个唯一文件。

清单路径相对于本目录。`../../rtl/`、`../../generated/` 指向整个 KWS 仓库中的生产源码，因此新 ZIP 只是清单包，不是独立的完整 SoC 源码包。导入其他工程时需保留目录层级或显式重定位这些路径。

旧目录 `rtl/pulpissimo/working_dir/npu_v1/` 中，当前仅 `abi2_kws_pulp_adapter.sv` 被选入；旧 NPU 计算核和旧顶层没有混编。当前实际顶层在仓库根目录 `rtl/v1/soc/abi2_kws_axi_top.sv`，文件名虽相同，源文件身份不同。

若要复现接收时的旧 SoC，应在独立目录恢复原始源码和原 ZIP。仅把当前清单替换成旧 ZIP 并不能恢复旧版本：当前 mailbox、adapter 和 I2S 已经升级，旧清单无法提供这些模块的新依赖。

## 检查与编译

从仓库根目录运行，下列 `python` 应替换为本机 Python 入口：

```powershell
python tools/audit_kws_soc_filelist.py --soc soc/pulp_npu_v2 --output build/kws_soc_str1_v1/filelist_audit
python scripts/run_kws_soc_compile.py --manifest soc/pulp_npu_v2/rtl.json --exclude-unused-tbtools
```

审计脚本检查文件存在性、顺序、清单选择和 SHA，不能证明执行正确。编译脚本冻结输入，按 JSON 分组调用 XSim 并展开 `pulpissimo`；它不执行 CPU 程序，也不做综合。

`--exclude-unused-tbtools` 明确排除清单中的两个 `rtl/tbtools/` DPI 测试驱动；`pulpissimo` 不实例化它们。该选项不删减生产 RTL，也不能把这种运行描述为“所有 705 个条目未经筛选均已编译”。本地工具入口默认 Vivado 2021.1，可用 `--xsim-bin` 指定安装目录。完整 SIM 清单还包含其原工程的测试设施，不能由 RTL 顶层展开结果推断这些设施均可直接运行。

原 RTL 清单还漏列了现有的 `rtl/cv32e40p/bhv/cv32e40p_wrapper.sv`。`fc_subsystem` 在没有 `SYNTHESIS`、`PULP_FPGA_EMUL` 或 `VERILATOR` 宏时实例化该 wrapper；原 RTL 清单恰未定义这些宏。因此已将 wrapper 加入原 CV32E40P 分组，继承该组 include/defines；没有修改 CPU RTL 或另造 CPU 模型。SIM 清单原本已有带 tracing 的 wrapper 分组，保留原样且不重复加入。该修复解决源清单遗漏，是否完成顶层展开仍以更新后的运行记录为准。

`tools/build_kws_soc_manifests.py` 用于从原始清单生成当前清单；`--check` 只检查一致性。其默认原始目录位于 `build/kws_soc_str1_v1/soc_original/pulp_npu_v2`。清理 build 后，如需再生成，应先将原始清单恢复到独立临时目录并通过 `--original` 指定，不能把已经转换过的当前清单当作原始输入。

## 实际接口与默认配置

`pulpissimo` 默认开启 `NPU_CU_ENABLE`、`NPU_AUDIO_TASK_ENABLE`、`NPU_I2S_STREAM_ENABLE`。各参数仍可显式覆盖。`I2S_PER_ID` 从 `udma_cfg_pkg` 派生传给 adapter 和 NPU，与逻辑资源位 `0x10` 是不同概念。

CPU 使用原 SoC 总线访问 NPU 控制页 `0x10000000` 和资源管理页 `0x1a107000`；mailbox 位于资源页 `+0x800`。NPU 的 64 位 AXI 数据主口访问 L2，32 位 CU 主口访问资源/I2S/事件寄存器。I2S 音频数据通过专用握手通道和异步 FIFO 送入 wrapper 内的 FE/NPU。

STR1 使用 ABI `0x00010001`：mailbox `flags=1`、`audio_mode=1`、资源 mask `0x10`；普通输入/输出地址和长度均为零，128 B descriptor 按 16 B 对齐且不跨 4 KiB。STR1 单次最终完成的 `result_bytes=0`，窗口 logits 通过 L2 ring 发布。普通有限任务仍使用 `flags=0` 和 4040 B / 16 B 合同。流式能力 bit1 和独立 audio-ready 已贯穿 adapter、interconnect 和 mailbox。

CPU 软件入口见仓库根目录 `sw/STR1_HOST_GUIDE.md`。共享 descriptor/control/ring 使用一致或无缓存 L2；控制块内 CPU/NPU 字段共享缓存行，普通整行 clean/invalidate 不能代替这一约定。

## 停机与竞争的具体约定

quiesce 立即通知 NPU；DMA guard 等 backend idle 才禁止新事务，以允许最终状态写完成。外部 quiesce 与 CPU reclaim 在内部使用不同来源信号，SoC 外部端口不因此增加。

- 正常 STOP、ABORT、外部 quiesce：NPU 执行 I2S 停止、计数/队列/事件排空以及 RELEASE。
- CPU reclaim：manager 已负责最终所有权移交，NPU 在 grant 尚未清零时先证明排空；manager 再撤销 grant，mailbox 随后发布完成。
- 已呈现的 RELEASE 与 reclaim 竞争：只有明确 reclaim、合法且已拥有/冻结的资源集合可作为重复命令正常退休，不产生新管理命令。
- 已呈现的 CLAIM 与启动期 reclaim 竞争：只有明确 reclaim、合法且仍 reserved/冻结、未被 NPU 拥有的资源集合可不执行 CLAIM 而正常退休。NPU 结合未增加的管理序号和实际无 grant 确认取消；已成功 CLAIM 的路径仍需执行 STOP/排空。

上述竞争特例不会放宽一般 CLAIM/RELEASE 的准入条件，也不撤销已呈现的 AXI VALID。未知副作用的控制总线失败仍保持隔离，不猜测所有权。`NPU_RECLAIM_TIMEOUT_CYCLES` 已从顶层透传，但默认 65535 周期不是任意负载/背压下都足够的保证；超过配置预算后保留 fault/freeze/ownership，须按系统恢复策略处理。

I2S source COUNT、退休槽数及选中 PCM 数采用 64 位计数。冻结的 COUNT 高字位于 I2S `+0x60`，已纳入 guard 的只读状态白名单；FE 帧编号仍有 32 位终止边界，不能据此宣称单会话无限运行。

## 如何理解验收结论

完整工程的语言编译/展开、真实协议模块的功能仿真、真实 CPU 执行是三种不同证据。系统测试使用真实 mailbox、adapter、访问/DMA guard、控制桥、manager、event collector 和串行 I2S 接收器；CPU 总线行为、部分互连/APB 传输、L2 存储和 Macro 数值模型由测试平台提供。

本说明只陈述入口和接口合同，不用运行中的测试替代最终验收。最终 PASS/失败记录、源码/模型/fixture SHA、取消/重启与数值覆盖以本轮版本记录为准。测试入口可查 `tb/v1/soc/str1_scenarios.json`；其中启动期 CLAIM/reclaim 测试还要求下一会话正常接收音频，以检查没有遗留 sticky fault。

CPU 启动镜像、板级麦克风格式与实际时钟、Macro 实体、综合/CDC/STA/功耗不属于本轮功能仿真证明。架构与启动/结束流程见 `docs/architecture/kws_soc_str1_v1_1.md` 及最终 PDF。
