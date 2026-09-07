# Micron MT28EW256 构建与验证记录

文档日期：2026-09-07<br>
目标器件：Micron `MT28EW256ABA1HJS-0SIT`，x16，16M words<br>
FPGA：Xilinx Zynq-7020 `xc7z020clg400-2`<br>
工具链：Vivado 2019.2（RTL 仿真/OOC 综合）；Vivado/Vitis 2021.1（BD、bit、XSA、ELF）

> **当前交付状态：BUILD VERIFIED / BOARD NOT RUN**
>
> RTL 仿真、MT28 控制器 OOC 综合、BD 结构/地址检查、静态安全审计，以及三套
> Vivado/Vitis 2021.1 最终构建均已完成并可由本记录中的报告与 SHA-256 复核。
> **截至本文档日期，尚未在实体 AC7020 + MT28EW256ABA1HJS-0SIT 上执行探测、擦除、
> 编程、回读或 KWS 端到端测试。** 本文档中的仿真/综合结果不得解释为实体芯片已验证。

## 1. 状态定义与放行规则

| 标记 | 含义 |
|---|---|
| `PASS` | 有可追溯日志或报告，并已核对验收条件 |
| `FAIL` | 已执行但未满足验收条件，禁止继续 |
| `NOT RUN` | 明确尚未执行 |

以下构建条件已经全部满足，打包脚本仍会逐项复核后才生成最终交付压缩包：

1. 三套 Vivado 实现均完成，WNS/WHS 均不小于 0，DRC Error 为 0；
2. 三套 XSA 均在对应 bitstream 通过时序/DRC 门禁后导出；
3. 三套 Vitis ELF 均由对应的最新 XSA 和当前 C/header/audio 数据构建；
4. bit、XSA、ELF、`ps7_init.tcl` 和实现报告通过
   `scripts/package_mt28_release.ps1` 的存在性与新鲜度检查；
5. 新 ZIP 完成解压、逐文件大小及 SHA-256 复核后，才可删除旧的不完整 ZIP。

实体板验证是独立门禁。即使上述构建全部通过，在第 8 节取得板测证据前，交付状态仍只能写
“build verified / board not run”，不能写“board verified”。

## 2. 已核实：MT28 专用控制器 RTL 回归

测试对象：

- `src/norflash_mt28ew256_test_ctrl.v`
- `tb/flash_model_mt28ew256_prog.v`
- `tb/tb_norflash_mt28ew256_test_ctrl.v`
- `scripts/run_norflash_mt28ew256.tcl`

| 配置 | 结果 | 已核实证据 |
|---|---:|---|
| test policy：sector `1..1`，`POLICY=0x00010101` | **PASS，184 checks / 0 errors** | `scripts/vivado_30772.backup.log` |
| provision policy：sector `1..8`，`POLICY=0x00010801` | **PASS，184 checks / 0 errors** | `scripts/vivado_10016.backup.log`；生成仿真日志 `norflash_mt28ew256_test_impl/.../simulate.log` |

本轮 184 项检查覆盖的关键类别包括：

- reset、Auto Select 四段 ID、CFI `QRY`/容量/erase geometry/write-buffer geometry；
- 软件可见 `POLICY` 与综合参数的一致性；
- 未完成 ID+CFI proof、未 arm、越界、跨 sector/page、非法 opcode、FIFO 数量不精确时拒绝破坏性命令；
- SAFETY magic 必须是完整 byte strobe；partial strobe、错误值和 busy 期间异步 disarm；
- sector erase、single-word program、1/2/32-word write-buffer program、回读及 reset 后 FIFO flush；
- DQ6 toggle、DQ5/DQ1 错误、watchdog、失败后撤销 proof/arm 与显式重新探测恢复；
- write-buffer 最后一个 word 的 polling address；
- `tWP`、`tWPH`、`tWC`、`tDS`、`tAH`、`tASO`、`tOPH` 行为模型断言。

说明：这是行为仿真证据，不证明 PCB 接线、电压、信号完整性或实体芯片响应。

## 3. 已核实：MT28 KWS 只读 reader 回归

测试对象：`src/norflash_reader.v`、`tb/tb_norflash_reader.v`。

| 项目 | 结果 | 已核实证据 |
|---|---:|---|
| 24-bit MT28 capability、RST# 初始化门禁、单 word/跨 page/1000-word burst、back-pressure、watchdog | **PASS，1279 checks / 0 errors** | 生成日志 `norflash_impl/norflash_impl.sim/sim_1/behav/xsim/simulate.log` |

回归中 `VERSION=0x4E4F5230`、`CAPABILITY=0x4D540118` 均匹配。KWS 软件据此拒绝旧的
27-bit reader bitstream。该 reader 的 Flash DQ 仅为输入，WE#/WP#/BYTE# 固定为非写状态。

## 4. 已核实：OOC 综合与静态安全审计

### 4.1 MT28 控制器 OOC 综合

命令入口：`scripts/synth_norflash_mt28ew256.tcl`。<br>
工具：Vivado 2019.2；状态：Synthesized；目标：`7z020clg400-2`。

| 指标 | 已核实结果 |
|---|---:|
| Slice LUTs | **680**（668 logic + 12 distributed RAM） |
| Slice Registers | **301** |
| Block RAM Tile | **0** |
| DSP | **0** |

证据：`scripts/vivado_5388.backup.log`，报告时间 2026-09-07 13:56:42。该结果是控制器
OOC 综合资源估算，不替代 test/provision 顶层实现后的利用率、时序、IO 与 DRC 报告。

### 4.2 BD 结构与地址检查

以下仅表示 BD 组装、wrapper/XDC 加入和地址断言成功，**不是完整综合/实现通过**：

| 模式 | 已核实结构 | 状态 |
|---|---|---:|
| MT28 test | AXI `0x40410000/64K`；A[23:0]；`RYBY_PRESENT=0`；硬件 policy sector `1..1` | **PASS（BD-only）** |
| MT28 provision | AXI `0x40410000/64K`；A[23:0]；`RYBY_PRESENT=0`；硬件 policy sector `1..8` | **PASS（BD-only）** |
| MT28 KWS read | PS `/Data` 中唯一 NOR mapping 为 `0x40410000/64K`；A[23:0]；DQ input-only | **PASS（BD 结构/地址）** |

### 4.3 静态安全审计结论

状态：**PASS（未发现剩余 P1/P2 源码或打包脚本阻断）**。

已复核的边界：

- 控制器没有 chip-erase opcode；test/provision 的破坏范围分别硬编码为 sector 1 与 1–8；
- ID、CFI、POLICY、arm magic、命令 whitelist、地址跨度和 FIFO cardinality 均在硬件侧检查；
- C 端要求完整 UART 口令，并对 arm/disarm、POLICY、状态和回读结果 fail-closed；
- provisioning 完成写入后先 disarm，再进行长时间全量回读；失败路径执行 reset/disarm；
- MT28 XDC 只导出 A[23:0]，A24–A26/RFU 保持 NC；`RY/BY#` 不接 FPGA，使用
  DQ6/DQ5/DQ1 polling；
- KWS 镜像为输入型 DQ，物理上不能 program/erase；音频布局固定为
  `0x010000..0x087FFF`，30 × 16000 words，stride 16384 words；
- 旧 TJ writer/read XDC、BD、Vitis 和文档入口均有醒目的 MT28 禁用/历史警告；
- 预构建 launcher 只接受 `test`、`provision`、`kws_read` 三个白名单模式，且其文件名与
  打包映射一致；
- 打包脚本对产物新鲜度、ZIP 解压及逐文件 SHA-256 fail-closed，旧包不会先于新包验真删除。

限制：Auto Select + CFI 能确认目标 family/density/geometry，不能电子证明订货后缀
`1HJS-0SIT`。完整料号仍必须通过芯片丝印、BOM 和包装标签人工核对。

## 5. 已核实：三套 Vivado 2021.1 最终构建

三套工程均从当前源码重新创建，未使用旧 TJ 工程或旧 MT28 中间产物。Tcl 在导出 XSA
之前强制检查 WNS/WHS 与 DRC Error；下表时间为本机 2026-09-07。

| 模式 | Vivado 命令/入口 | synth/impl/bit 状态 | WNS (ns) | WHS (ns) | DRC Error | bit SHA-256 | XSA SHA-256 | 复核人/时间 |
|---|---|---|---:|---:|---:|---|---|---|
| test，sector 1 only | `MT28_MODE=test`; `create_bd_2021_mt28.tcl` | **PASS** | **2.078** | **0.036** | **0** | `2721c371ce494177d7bf3dde9f294bd431b66984aaa2c16fe6437ccfc007ae65` | `0678b6e7484bf17bfc5324f2171e94409be360b619e782c1d520e8ec4a2a62d8` | 14:11 |
| provision，sector 1–8 | `MT28_MODE=provision`; `create_bd_2021_mt28.tcl` | **PASS** | **1.888** | **0.038** | **0** | `fbd3a64bd0635986c8db931eb544cf9e294fca2ae2cbfdbdf02542fb6283942b` | `9a786ff85c0714b29a9ab58528cff1e449e6bdb52a3934ee1e89a32683c5f81e` | 14:18 |
| KWS read，24-bit/input-only | `create_bd_2021_mt28_kws.tcl` | **PASS** | **0.323** | **0.041** | **0** | `29917e6a2525f698475d900d4b0ad7592e9336fb18817529e52274b52e637e88` | `04b8362cbdfd7e286eeed4998c833b4ee5b70fb39061511c6619d1973222bd7a` | 14:28 |

期望产物与报告：

| 模式 | bit | XSA | utilization / timing / DRC |
|---|---|---|---|
| test | `mt28_test_bd_2021/.../impl_1/mt28_test_top_wrapper.bit` | `mt28_test_bd_2021/hw_export/mt28_test_wrapper.xsa` | `mt28_test_{utilization,timing,drc}.rpt` |
| provision | `mt28_provision_bd_2021/.../impl_1/mt28_provision_top_wrapper.bit` | `mt28_provision_bd_2021/hw_export/mt28_provision_wrapper.xsa` | `mt28_provision_{utilization,timing,drc}.rpt` |
| KWS read | `kws_bd_2021_mt28_kws/.../impl_1/kws_mt28_top_wrapper.bit` | `kws_bd_2021_mt28_kws/hw_export/kws_mt28_kws.xsa` | `bd_{utilization,timing,drc}.rpt` |

实现利用率：

| 模式 | Slice LUTs | Slice Registers | BRAM Tile | DSP | Bonded IOB |
|---|---:|---:|---:|---:|---:|
| test | 1006 / 53200（1.89%） | 759 / 106400（0.71%） | 0 | 0 | 46 / 125（36.80%） |
| provision | 1002 / 53200（1.88%） | 759 / 106400（0.71%） | 0 | 0 | 46 / 125（36.80%） |
| KWS read | 48213 / 53200（90.63%） | 54306 / 106400（51.04%） | 89.5 / 140（63.93%） | 123 / 220（55.91%） | 46 / 125（36.80%） |

三套设计均 fully routed；KWS 的 failed/unrouted/partially routed nets 均为 0。KWS 最终 DRC
报告含 158 个 Warning 与 14 个 Advisory（DSP pipeline 建议、BRAM 异步控制检查等既有 KWS
实现提示），**Error 为 0**；它们未被伪装成 Error-free report，完整详情随包交付。

实现报告 SHA-256（顺序为 utilization / timing / DRC）：

- test：`a04d62ac5adff6a6cc51c9c52a0f241b0b6e4365cd411132d0bad89a62d12272` / `6c43496e337c18a3cddcbcaa4fde6e084f61762eeae50f75898325974281c0ee` / `30fa505944ad249e0191ec51294729202e7ec0510c8a90dce0cc6b49ece9baa8`
- provision：`e4ce27daf3986631d0439fa9f9709735dc938e2eb506bb51aa620c5b42a1a7ed` / `26c0f3a5d76481926e450f3d1395376257c61e343af0a605d7ab099f7bf4c0f6` / `328dc70867412362caa7d9ead29f72b27d85908337b08725a764a02c53a95ff7`
- KWS read：`8bca2928d5a8ef6799c43e381b72855293ea5973e2aa3ef8d22a313b5a14ad11` / `349cb01f251512fb7c8650176b3a38a26d4e4364beabd87cc83d780f3ee4219a` / `30014e1d7b06c99087ad86c8b63b9a2b6b5989219f1a96d9c4125e733f4643ea`

## 6. 已核实：三套 Vitis 2021.1 构建

三个 workspace 均由对应模式的本轮 XSA 从头建立；两套写入程序彼此隔离，KWS 使用单独只读
应用。三次 XSCT 均 exit 0，平台、FSBL、BSP 与应用全部完成构建。

| 模式 | Vitis 入口 | 对应源码 | build 状态 | ELF SHA-256 | `ps7_init.tcl` SHA-256 | 复核人/时间 |
|---|---|---|---|---|---|---|
| test | `MT28_MODE=test`; `create_vitis_2021_mt28.tcl` | `mt28_test_main.c` + `mt28ew256_ctrl.h` | **PASS** | `df7397caf7d23808c6b518562d6ed5f3c17cb9536abd8f5347f91cac243a91a9` | `9f70ff62840d1361cde557d5a976f6784e4101ecaebac010f05f47f4b4b8a020` | 14:14 |
| provision | `MT28_MODE=provision`; `create_vitis_2021_mt28.tcl` | `mt28_audio_prov_main.c` + controller header + 当前 audio headers | **PASS** | `5ac8664f984345ad3239451e6d9ff2d4f26f88cab762a870490a06bfdb55c9ef` | `9f70ff62840d1361cde557d5a976f6784e4101ecaebac010f05f47f4b4b8a020` | 14:20 |
| KWS read | `create_vitis_2021_mt28_kws.tcl` | `kws_main_mt28.c` + `test_batch.h`/audio headers | **PASS** | `b1c2c5fa7652776e9fb6da5bb45822824522fc6750f5380ee916cab4c5b84d6e` | `9f70ff62840d1361cde557d5a976f6784e4101ecaebac010f05f47f4b4b8a020` | 14:30 |

期望 ELF：

- `kws_vitis_ws_mt28_test/mt28_test_app/Debug/mt28_test_app.elf`
- `kws_vitis_ws_mt28_provision/mt28_provision_app/Debug/mt28_provision_app.elf`
- `kws_vitis_ws_mt28_kws/kws_mt28_kws_app/Debug/kws_mt28_kws_app.elf`

## 7. 最终压缩包验收机制

最终 ZIP 由 `scripts/package_mt28_release.ps1` 生成。脚本先检查本记录的发布状态，再检查三套
bit/XSA/ELF/`ps7_init.tcl`/实现报告相对当前源码与构建脚本的新鲜度；随后生成
`FILELIST_SHA256.tsv`，压缩、解压并逐文件校验大小与 SHA-256。只有全部校验成功，才写出整包
`.sha256` sidecar 并删除指定的旧不完整 ZIP。整包哈希不能自包含（会形成循环哈希），因此最终
路径、字节数、条目数与 SHA-256 以 ZIP 同目录 sidecar、打包终端输出和交付回复为准。

## 8. 实体板验证状态

> **状态：NOT RUN。以下项目均尚未在实体硬件执行。**

| 阶段 | 破坏性 | 当前状态 | 必须保留的证据 |
|---|---:|---|---|
| 接线、3.3 V、电流、BYTE#/WP#/RESET 与 RFU/NC 复核 | 否 | **NOT RUN** | 照片、通断/电压记录 |
| test 镜像：非破坏 ID + CFI + POLICY 探测 | 否 | **NOT RUN** | 完整 UART 日志、器件丝印/BOM/包装核对 |
| scratch sector 1 erase/program/readback/final blank | 是 | **NOT RUN** | UART 日志、必要时逻辑分析仪波形 |
| provision sectors 1–8、blank/program/full readback | 是 | **NOT RUN** | 完整 UART 日志、首尾地址和 PASS 摘要 |
| 断电重启后的 KWS Flash 数据等价检查 | 否 | **NOT RUN** | 30 样本 memcmp 结果、无 short read/watchdog |
| KWS 端到端推理 | 否 | **NOT RUN** | 30 样本 logits/类别、DMA 状态、准确率和延迟 |

板级操作必须严格遵循 `doc/mt28ew256_board_provisioning_guide.md`。首次上板只运行非破坏探测；
任何 ID、CFI、POLICY、供电或接线不一致都必须停止，不能通过修改 EXPECT 常量或换用旧 writer
绕过门禁。

## 9. 交付状态汇总

| 角色 | 姓名/签名 | 日期 | 结论 |
|---|---|---|---|
| RTL/安全复核 | 自动化回归与独立静态审计 | 2026-09-07 | **PASS** |
| Vivado/Vitis 构建复核 | 三套隔离工程与 acceptance gate | 2026-09-07 | **PASS** |
| 压缩包完整性复核 | 打包脚本强制逐文件与整包 SHA-256 | 生成 ZIP 时 | 结果见 sidecar/交付回复 |
| 实体板执行人 | 尚未执行 | — | **NOT RUN** |
