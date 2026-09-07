# MT28EW256 与目标 TJ25/TJ28FW02GA 的接口及时序对比

> 核对日期：2026-09-07
> 状态：仅完成 datasheet 与 RTL 设计审查，**未在任一实物 Flash 上验证**。

## 1. 文档身份必须先澄清

本文比较的两个原始文件为：

1. `3571640414C6847445_NOR+FLASH_MT28EW256ABA1HJS-0SIT_规格书_WJ386892.PDF`：
   Micron `MT28EW256ABA`，256Mbit，Rev. G (05/2018)。订购件
   `MT28EW256ABA1HJS-0SIT` 是 56-pin TSOP、x8/x16、工业温度版本。
2. `TJ28FW02GA_V1.0.pdf`：该文件存在无法忽略的型号冲突：
   - 文件名、每页页眉及表名写 `TJ28FW02GA`；
   - 封面大字写 `TJ25FW02GA DATASHEET`；
   - p.7 Figure 1 的订货规则写 `TJ 25F W 02G A`。

因此，在取得实物丝印、厂家确认或读出实物 JEDEC/CFI 信息之前，本文把第二份文件称为
“**目标 PDF**”，不能断言实物的正式型号一定是 TJ25FW02GA 或 TJ28FW02GA。下文引用的页码
均为 PDF 页面底部印刷页码。

上述 Micron PDF 未随本仓库和交付包再分发。接线人员必须另行从
[Micron 完整料号页面](https://www.micron.com/products/storage/nor-flash/parallel-nor/part-catalog/part-detail/mt28ew256aba1hjs-0sit)
或 [Micron data-sheet 检索页](https://www.micron.com/sales-support/downloads)取得与完整料号匹配的
原厂文件，并核对标题 `MT28EW`, Rev. G, 05/18 和文档标识 `09005aef85477990`；未取得并逐针
核对原厂 pinout 前不得给转接板上电。

## 2. 结论摘要

- 两者都是异步 x8/x16 并行 NOR，AMD/JEDEC 解锁命令序列相同；读、单字编程、
  write-buffer program、block erase、DQ6/DQ5 轮询可以共用一个参数化控制器。
- 两者的 WE# 写周期下限相同；目标 PDF 的随机读比 MT28EW256 慢（105/110ns 对
  70/75ns）。新 MT 测试控制器采用 130ns 随机读、`40/50/40ns` 写三相和 30ns
  轮询高电平，覆盖两份 datasheet 的外部总线时序要求。
- **不能把两颗器件当成容量/引脚/擦除几何/完整 ID 都相同的 drop-in 替代品。**
  MT28EW256 是 256Mbit；目标名义上是 2Gbit，而且目标 PDF 自己对容量和 sector
  几何有三套互相冲突的描述。
- 上板第一步必须只做非破坏性的 Auto Select ID 和 CFI `QRY`/geometry 读取；只有
  用户显式 `arm` 后，才允许对由实物 CFI 确认的专用 scratch sector 擦写。禁止默认
  chip erase，禁止在实物确认前硬编码目标 sector 大小或个数。

## 3. 规格对比

| 项目 | Micron MT28EW256ABA1HJS-0SIT | 目标 PDF（TJ25/TJ28FW02GA） | 对控制器/转接板的影响 |
|---|---|---|---|
| 标称容量 | 256Mbit = 32MB；x16 时 16M words | 封面及 p.6 标称 2Gbit = 256MB，但 p.63 CFI 表却写 128MB | 容量不能共用常量 |
| x16 地址宽度 | A[23:0]，最大 word address `0x0FF_FFFF`（p.9 Figure 3；p.14 Table 2） | 名义 2Gbit 和 p.12 地址图要求 A[26:0]，最大 `0x7FF_FFFF`；若按 p.63 的 128MB CFI 表则只需 A[25:0] | RTL 地址口用 27 bit 可覆盖两者；有效上限必须运行时确定 |
| 56-pin TSOP 地址脚复用 | pin 1=A23；对 256Mbit，pin 56/A24、55/A25 及 30、27、28 均为 RFU；pin 16=`VPP/WP#`（p.9 Figure 3） | pin 1=A23、56=A24、55=A25、30=A26；pin 27=A28、28=A27，但注释说明 A27/A28 仅 4Gbit/8Gbit 及以上有效，故 2Gbit 时为 RFU；pin 16=`WP#`（p.65 Figure 26） | 数据/控制脚位置基本一致，但目标额外使用 A24/A25/A26；MT 测试配置应让这些 RFU 脚保持未驱动。目标 PDF 对 pin16 的标名与 VHH 表述并不充分一致，不能默认启用 VHH |
| 擦除几何 | 256 个 uniform blocks，每块 128KB = 64K words（p.14 Table 2；p.54 Table 21） | p.6 写 128KB uniform block，却又写 1MB block erase；p.12 写 256 个 1MB blocks；p.63 CFI 表写 1024 个 128KB blocks | **目标 sector 绝不能预先硬编码**，详见第 4 节 |
| page read | 16 words / 32 bytes（A[3:0]）；`tPAGE=20ns`（p.1 Features；p.15；p.63 Table 30） | 16 words / 32 bytes（A[3:0]）；3.3V 时 `tPAGE=20ns`，低 VCCQ 时 25ns（p.6；p.9；p.28 Tables 16/17） | 首 word 按随机读等待；同 16-word page 内才可用 page timing |
| write buffer | 512 words；x16 时 A[MAX:9] 必须不变，不能跨 512-word page（p.1；pp.24-26 Table 7 notes 8/9） | 512 words；相同的 A[MAX:9] page 边界规则（p.6；pp.38-39 Tables 22/23 notes 8/9） | 当前 32-word chunk 对两者都不超过上限，但仍需检查 512-word 边界 |
| 供电 | VCC=2.7-3.6V；VCCQ=1.65V-VCC；可选 VPP/VHH=8.5-9.5V 加速（p.1；pp.54,59 Tables 20/26） | VCC=2.7-3.6V；VCCQ=1.65-3.6V 且不高于 VCC（p.6；p.25 Table 12）；p.7 订货图另写 1.7V 下限 | 3.3V VCC/VCCQ 对两者均在范围内；本测试设计不使用 VHH |
| 随机读 AC | VCCQ=2.7-3.6V：`tACC/tCE=70ns`；低 VCCQ：75ns；`tOE=25ns`、`tDF=15ns`（p.63 Tables 30/31） | VCCQ=2.7-3.6V：`tACC/tCE=105ns`；低 VCCQ：110ns；`tOE=25ns`、`tDF=15ns`（p.28 Tables 16/17） | 目标比 MT 慢 35ns；130ns 随机读等待覆盖二者 |
| WE# 写 AC | `tWC>=60ns`、`tWP>=35ns`、`tDS>=30ns`、`tWPH>=20ns`、`tAH>=45ns`（p.67 Table 32） | 数值完全相同（p.31 Table 18） | 共用 `40ns setup + 50ns WE# low + 40ns high`，总周期 130ns |
| 轮询 AC | `tOPH>=20ns`、`tEPH>=20ns`、`tOEH>=10ns`（p.74 Table 34） | 数值完全相同（p.35 Table 20） | 连续 poll 的 OE#/CE# high 必须至少 20ns；新控制器用 30ns |
| Reset/上电 | `tRP>=100ns`、RST# high 到 CE#/OE# low `tRH>=50ns`、到 WE# low `tPHWL>=150ns`；P/E 中 reset 到 read 最长 25us（pp.57-58 Tables 23/24） | 数值完全相同（pp.23-24 Tables 8/10） | 共用 reset 时序；任何写命令前必须满足 150ns recovery |
| 单字编程 | typ 25us，max 200us（p.76 Table 35） | typ 0.25ms，max 1ms（p.37 Table 21） | 目标 PDF 给出的单字编程最坏值慢 5 倍；watchdog 按较慢者设置 |
| 满/部分 buffer 编程 | 32 words：typ/max 92/460us；512 words：512/2000us（p.76 Table 35） | 1-512 words 统一写 typ/max 0.25/1ms（p.37 Table 21） | timeout 至少覆盖 MT 的 2ms；不要用典型值作为失败门限 |
| block/chip erase | 128KB block typ/max 0.2/1.1s；256Mbit chip typ 52s（p.76 Table 35） | Table 21 写 “1MB block” typ/max 50/1100ms，256MB chip typ 8s（p.37）；但 block size 与别处冲突 | block watchdog 可按 >=1.1s 加系统裕量；不实现/不运行 chip erase |

两份文档都要求慢边沿时作额外 derating：地址、CE#、OE#、WE# 的 rise/fall 超过
2.5ns 时，每多 1ns，相关时序增加 0.5ns（MT p.59 Table 26 notes；目标 p.25
Table 12 notes）。因此，“130ns 兼容”指满足表列 AC 数值；最终仍需用示波器确认转接板、
排线和 FPGA I/O 的实际边沿与振铃。

## 4. 目标 PDF 的容量/sector 几何矛盾

目标 PDF 至少有以下三套互不相容的数据：

1. **p.6 Features**：2Gbit/256MB；“uniform blocks: 128KB”，同页又写
   “block erase (1MB)”。若真为 256MB 且每块 128KB，应有 2048 blocks。
2. **p.12 Table 3**：明确画出 block 0..255，每块 1MB（x16 为 512KW），x16
   地址 `0x000_0000..0x7FF_FFFF`，合计 256MB。
3. **p.63 Table 34（印刷标题 Device Geometry Definition）**：CFI byte 0x27
   为 `0x1B`，即 `2^27=128MB`；erase-region 数值为 `0x03FF+1=1024`
   blocks，每块 `0x0200*256=128KB`，合计仍为 128MB。它既不是 2Gbit，也不
   等于 p.12 的 256 x 1MB。

特别注意：p.63 只是 PDF 中印刷的**静态 CFI 表**，不是本项目已经从实体器件读回的
CFI 数据，不能把它当作实物验证结果。只有上板对实物执行 READ CFI 并读回 0x10..0x3C
后，才能知道该批次硅片真正报告的 geometry；在此之前：

- 不得把目标器件的 `SECTOR_WORDS`、sector count 或最高地址写死；
- 擦除命令的 BAd 必须由读回的 erase-region 表计算；
- 若实物 CFI 与丝印、厂家书面规格或容量探测仍冲突，停止所有擦写并向供应商确认。

## 5. ID 与命令集差异

### 5.1 Auto Select ID（x16 word address）

两份表的地址位必须按 A3..A0 解读。正确地址和值如下；尤其是 device code 2/3
位于 `0xE/0xF`，**不是 `0x3/0xE`**。

| x16 word address | 含义 | MT28EW256（p.28 Table 9） | 目标 PDF（p.41 Table 25） |
|---:|---|---:|---:|
| `0x0` | manufacturer code | `0x0089` | `0x0089` |
| `0x1` | device code 1 | `0x227E` | `0x227E` |
| `0xE` | device code 2 | `0x2222` | `0x2228` |
| `0xF` | device code 3 | `0x2201` | `0x2201` |

因此只检查 `0x89/0x227E` 不能区分这两者；至少还要读取 address `0xE`。目标实物的
预期 ID 应以实物丝印对应的厂家资料为准，不能用目标 PDF 的型号冲突来反推。

### 5.2 共同命令（x16）

两者的基本命令表一致（MT pp.24-26 Table 7；目标 pp.38-39 Tables 22/23）：

- unlock：`555<-AA, 2AA<-55`；
- reset/read array：`X<-F0`；buffer abort 后须完整 `555<-AA, 2AA<-55, 555<-F0`；
- Auto Select：`555<-AA, 2AA<-55, 555<-90`；
- Read CFI：`555<-98`，之后 x16 address `0x10/0x11/0x12` 应返回
  `0x51/0x52/0x59`（`QRY`）；
- word program：unlock 后 `555<-A0, PA<-PD`；
- write-buffer：unlock 后 `BAd<-25, BAd<-(N-1), N x (PA<-PD), BAd<-29`；
- block erase：`555<-AA, 2AA<-55, 555<-80, 555<-AA, 2AA<-55,
  BAd<-30`。

共同命令集只证明命令 sequencer 可以复用，并不消除容量、sector geometry、保护状态、
地址脚和完整 ID 的差异。

## 6. 新隔离测试控制器的时序基线

测试控制器按 100MHz（10ns/cycle）设计，保守参数为：

| 控制器阶段 | 周期数 | 实际时间 | 覆盖的最严要求 |
|---|---:|---:|---|
| 随机读等待 | 13 | 130ns | 目标低 VCCQ `tACC=110ns`；3.3V 时有 25ns 裕量 |
| 写地址/数据 setup | 4 | 40ns | `tAS=0`；并让数据在 WE# 上升前远早于 `tDS=30ns` 就绪 |
| WE# low | 5 | 50ns | `tWP>=35ns` |
| WE# high / cycle recovery | 4 | 40ns | `tWPH>=20ns`；三相总 `tWC=130ns>=60ns` |
| 连续 poll high gap | 3 | 30ns | `tOPH/tEPH>=20ns` |

地址从 WE# falling edge 起保持到 low+high 阶段结束，约 90ns，覆盖 `tAH>=45ns`；
数据从写阶段开始保持到 WE# rising edge，约 90ns，覆盖 `tDS>=30ns`。

实现审查还发现：原 `norflash_writer.v` 的连续 polling 路径中，OE# high 间隔约一个
100MHz cycle（约 10ns），低于**两份** datasheet 的 `tOPH>=20ns`。所以旧 writer
不能不加修改就安全复用于这次实物读写测试。新隔离控制器必须使用
`POLL_HIGH_CYC=3`（30ns），并在每次 DQ6/DQ5/DQ1 读取之间让 OE# 保持高电平达到
该最小间隔。

## 7. 安全的首次上板顺序

1. 固定 x16 模式，确认 VCC/VCCQ、BYTE#、WP#、RST# 上拉；不施加 VHH。当前专用
   工程不连接 RY/BY#，该器件脚按原厂要求处理，不能接入 FPGA 的旧 RY/BY# 网。
2. 硬件 reset，满足 `tRP>=100ns`、read recovery 50ns、write recovery 150ns。
3. **非破坏测试**：读 Auto Select 的 `0/1/E/F`，退出；读 CFI `QRY`、容量、
   erase region 和 write-buffer size，退出。此阶段绝不发 `A0/25/80/30/10`。
4. 软件比较实物 ID/CFI 与所选器件；任何异常均 fail closed，不允许进入写状态。
5. 由读回的 CFI geometry 和人工指定的保留地址选择一个可丢弃的 scratch sector；
   必须证明它不与 KWS 音频、boot image 或其他有效数据重叠。
6. 只有收到显式 `arm` magic 后，才执行该 scratch sector 的 blank-check/必要时 block
   erase、少量 word program、32-word buffer program、read-back compare。
7. program/erase 期间使用 DQ6 toggle、DQ5 error 和 WRBUF DQ1 abort 流程，并使用
   覆盖较慢器件的 watchdog；`RYBY_PRESENT=0`，不使用 DQ7 polling。出错时执行
   reset/read-array 并锁住后续写操作。

本流程不包含 chip erase，也不声称已经验证任一实体器件；它的目的正是先用非破坏读取
消除目标 PDF 的型号和 geometry 不确定性，再把破坏范围限制在明确 arm 的 scratch sector。

## 8. 本次新增实现与寄存器

Micron 专用文件全部独立于历史 TJ provisioning 工程和已部署 bit：

- `src/norflash_mt28ew256_test_ctrl.v`：AXI4-Lite 控制的 MT28EW256 测试控制器；
- `tb/flash_model_mt28ew256_prog.v`：带 ID/CFI、P/E、DQ1/DQ5/DQ6 与 AC 断言的行为模型；
- `tb/tb_norflash_mt28ew256_test_ctrl.v`：端到端自检；
- `scripts/run_norflash_mt28ew256.tcl`：Vivado 2019.2 独立仿真入口；
- `scripts/synth_norflash_mt28ew256.tcl`：独立 OOC 综合入口。
- `constraints/mt28ew256.xdc`、`scripts/create_bd_2021_mt28.tcl`、
  `scripts/create_vitis_2021_mt28.tcl`：test/provision 板级工程；
- `src/norflash_reader.v`、`constraints/mt28ew256_kws_read.xdc`、
  `scripts/create_bd_2021_mt28_kws.tcl`、`scripts/create_vitis_2021_mt28_kws.tcl`：
  24-bit MT28 只读 KWS 输入链；
- `vitis_app/mt28ew256_ctrl.h`、`mt28_test_main.c`、`mt28_audio_prov_main.c`、
  `kws_main_mt28.c`：精确 probe、安全授权、烧录和 KWS 软件。

控制器寄存器（32-bit AXI4-Lite）如下：

| Offset | 名称 | 说明 |
|---:|---|---|
| `0x00` | CMD | 写 opcode 即启动：1 reset、2 autoselect、3 CFI enter、4 erase、5 word program、6 WRBUF、7 read |
| `0x04` | STATUS | `[0]busy [1]done [2]err [3]watchdog [4]ready [5]fifo_empty [6]fifo_full [7]bad_cmd [17:8]fifo_count [18]profile_ok [19]cfi_ok [20]armed` |
| `0x08` | ADDR | 24-bit x16 word address |
| `0x0C` | WCOUNT | WRBUF word count，当前 FIFO 限制为 1..32 |
| `0x10` | WDATA | 向 payload FIFO 压入一个 16-bit word |
| `0x14` | RDATA | 最近一次 READ 的 16-bit 结果 |
| `0x18` | ID01 | `{device_code_1, manufacturer}`，MT 期望 `0x227E0089` |
| `0x1C` | CONFIG | `t_as/t_wp/t_wph/t_acc/use_ryby`；写入值会被钳位到安全下限 |
| `0x20` | VERSION | `0x4D543238`（ASCII `MT28`） |
| `0x24` | ID23 | `{device_code_3, device_code_2}`，MT 期望 `0x22012222` |
| `0x28` | SAFETY | 写 `0x4D543238` 申请 arm；只有完整 ID、十项 CFI 和退出 CFI mode 后才接受 |
| `0x2C` | POLICY | `[16]limit_enable [15:8]last_sector [7:0]first_sector`；软件必须精确匹配 |

test bitstream 固化 `LIMIT_TO_SCRATCH=1`、sector 1，只允许 word address
`0x010000..0x01FFFF`；provision bitstream 固化 sector 1..8，只允许
`0x010000..0x08FFFF`。任何 DQ1、DQ5 或 watchdog 错误都会撤销 CFI proof 和 arm，
必须重新执行 ID、CFI、reset、arm。SAFETY 在命令运行中仍可写 0 立即 disarm。

Vivado 2019.2 最新回归结果为 `184 checks / 0 errors`；除上述内容外还覆盖 POLICY
上下界、部分/零 byte-strobe、未知 opcode、FIFO 精确计数与 reset flush、busy 状态异步
disarm、WRBUF 末 word polling address、512-word 跨页拒绝、DQ1/DQ5 恢复和错误后
fail-closed/re-arm。模型报告 polling address 及 `tWP/tWPH/tWC/tDS/tAH/tASO/tOPH`
违规数均为 0。
