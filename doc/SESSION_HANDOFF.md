# Session handoff - KWS + Micron MT28EW256 board flow

> 当前状态：Micron 专用源代码、仿真和构建入口已经补齐；实体 Flash 板测仍须由操作者
> 按本文和 `mt28ew256_board_provisioning_guide.md` 完成。历史 TJ writer/bit/ELF 不得用于
> `MT28EW256ABA1HJS-0SIT`。

## 1. 仓库和基线

- 实际 Git 仓库：`E:\vivado_pj\KWS\KWS_serial`
- 当前分支：`feature/audio_mic_input`
- 本轮起点 HEAD：`03c2a06dbff31e06e4ccbb500aa91e01e0037ea0`
- `E:\vivado_pj\KWS` 下的 Vivado 工程目录是可重建输出，不是源码仓库。
- 工作树含用户已有的麦克风文档、产品说明和便携 demo 改动；不得清理或覆盖。

KWS 基线仍是 Zynq-7020 (`xc7z020clg400-2`) 上的 BCResNet-1。完整 RTL、testbench、
参数生成、裸机软件和说明分别位于 `src/`、`tb/`、`scripts/`、`vitis_app/`、`doc/`。

## 2. 当前 Flash 器件和不可混用边界

实体测试目标固定为 Micron **`MT28EW256ABA1HJS-0SIT`**：256 Mbit、x16 word 模式、
24-bit word address、256 个 128 KiB sector。A24-A26 和器件 RFU 脚保持 NC；MT28
专用工程不使用 RY/BY#。

以下历史入口仅保留追溯，**禁止用于 MT28 实物擦写**：

- `src/norflash_writer.v`
- `vitis_app/flash_prov_main.c`
- `scripts/create_bd_2021_prov.tcl`
- 旧 `flash_prov_bd_2021` bit/XSA/ELF

这些文件现在均有醒目 TJ-only 警告。权威替代入口是第 4 节列出的三套独立工程。

## 3. 安全模型和数据布局

破坏性命令在 RTL 中同时要求：

1. 四个 Auto Select word 精确匹配 `0089/227E/2222/2201`；
2. 十个 CFI word 精确匹配 QRY、32 MiB、512-word buffer、单一 erase region 和
   256 x 128 KiB 几何；
3. 已退出 CFI、写入完整 32-bit arm magic `0x4D543238`；
4. 操作的完整地址跨度落在 bitstream 固化的 POLICY 中；
5. WRBUF 的 FIFO count 精确等于 WCOUNT，且不跨 512-word page；
6. AXI byte strobes 完整覆盖相关寄存器。部分写、未知 opcode 和计数不一致均 fail closed。

SAFETY 是运行中仍可写的 emergency brake：任意 busy 状态下写 SAFETY 都会立即 disarm；
只有 IDLE/DONE 状态下的完整 magic 才能 arm。DQ1 abort、DQ5 error 或 watchdog 会复位
器件并撤销 proof/arm。软件还要求完整、大小写敏感的 UART 确认短语并读回验证。

音频按 x16 word 地址存放：

- base `0x010000`
- slot stride `16384` words
- 每条有效音频 `16000` int16 words
- 30 slots 占 `0x010000..0x087FFF`
- provision 只允许 sector 1..8；sector 0 和 sector 9 以上硬件禁止写入

## 4. 三套独立构建/运行入口

所有 Tcl 从 `E:\vivado_pj\KWS\KWS_serial\scripts` 执行。

| 用途 | Vivado 2021.1 | Vitis/XSCT 2021.1 | 硬件写范围 |
|---|---|---|---|
| 首次板测 | `MT28_MODE=test; create_bd_2021_mt28.tcl` | `MT28_MODE=test; create_vitis_2021_mt28.tcl` | sector 1 only |
| 正式音频烧录 | `MT28_MODE=provision; create_bd_2021_mt28.tcl` | `MT28_MODE=provision; create_vitis_2021_mt28.tcl` | sector 1..8 |
| KWS 从 Flash 读 | `create_bd_2021_mt28_kws.tcl` | `create_vitis_2021_mt28_kws.tcl` | 只读 |

test 的确认短语是 `ERASE MT28 SECTOR 1`；provision 的确认短语是
`PROVISION MT28 AUDIO SECTORS 1-8`。首次板测必须先完成非破坏 ID/CFI probe，再决定是否
输入 scratch 短语；scratch 阶段会擦除整个 sector 1，最后再次擦空。

## 5. 关键文件

- `src/norflash_mt28ew256_test_ctrl.v`：test/provision 共用的安全擦写控制器
- `tb/flash_model_mt28ew256_prog.v`、`tb/tb_norflash_mt28ew256_test_ctrl.v`：MT28 行为模型与自检
- `src/norflash_reader.v`、`tb/tb_norflash_reader.v`：带 RST#/初始化门控和能力签名的只读路径
- `vitis_app/mt28ew256_ctrl.h`：fail-closed 驱动、精确 probe、确认短语和读写 API
- `vitis_app/mt28_test_main.c`：sector-1 板测
- `vitis_app/mt28_audio_prov_main.c`：sector 1..8 音频烧录和全量读回
- `vitis_app/kws_main_mt28.c`：Flash 布局/能力检查和 KWS 输入
- `constraints/mt28ew256.xdc`：test/provision 双向 DQ 引脚
- `constraints/mt28ew256_kws_read.xdc`：KWS input-only DQ 引脚
- `doc/mt28ew256_board_provisioning_guide.md`：接线、构建、下载、串口和验收步骤
- `doc/mt28ew256_vs_tj25fw02ga.md`：规格/命令/时序依据
- `scripts/package_mt28_release.ps1`：构建新包、展开逐文件校验、再删除已知旧包

## 6. 当前验证边界

截至 2026-09-07，最新 RTL 回归：

- MT28 test/provision controller：`184 checks / 0 errors`；包含精确 ID/CFI、POLICY 上下界、
  部分 strobe、未知命令、FIFO 精确计数、busy 异步 disarm、WRBUF 末地址轮询、DQ1/DQ5、
  watchdog 和 AC timing assertions。
- MT28 KWS reader：`1279 checks / 0 errors`；包含 RST#/初始化、deferred START、24-bit
  capability、burst/back-pressure/watchdog。
- 控制器 OOC 综合通过；完整 test/provision/KWS bit/XSA/ELF 的最终结果和哈希以
  `mt28ew256_build_verification_2026_09_07.md` 为准。

这些结果证明源码级逻辑和工具构建，不证明实体器件、电源、接线、信号完整性或擦写寿命。
实体上板必须依次保存：断电通断表、供电测量、非破坏 probe 串口、scratch 串口/ILA、
provision 全量 readback、KWS Flash-vs-DDR 输入一致性和 30-sample 推理结果。

## 7. 下一个会话的操作纪律

1. 先读 `mt28ew256_board_provisioning_guide.md` 和本文件，不再沿用旧 TJ 状态结论。
2. 任何 RTL/C/XDC/BD 修改后重跑相应仿真、实现和 Vitis app；不得混装旧 bit/XSA/ELF。
3. package 脚本会用时间戳拒绝源码晚于产物的混合包，并对 ZIP 展开后逐文件 SHA-256 校验。
4. 只有新包完整校验通过后，才可用 `-DeletePriorPackage` 删除指定的旧不完整压缩包。
5. 没有实体板证据时，只能写“board-ready build”，不能写“已上板通过”。
