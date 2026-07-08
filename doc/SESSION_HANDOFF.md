# Session handoff — NOR-flash (PPI) audio-source feature

> Paste-ready context for bootstrapping a **new Claude/work session**. A fresh
> session auto-loads the root `CLAUDE.md` and the auto-memory `MEMORY.md`; this
> file adds the norflash-feature specifics and points at the authoritative docs.
> Keep it current when the feature status changes.

---

我在做 KWS(BCResNet-1 关键词识别)FPGA 部署项目(Zynq-7020 / ALINX AC7020)。
当前正在开发一个「外部并行 NOR-flash(PPI)音频源」特性:让 KWS 从一颗外部并行
NOR flash(目标芯片 China-Flash **TJ28FW02GA**,2Gbit,x16,AMD/CFI 命令集)读取测试
音频来跑推理,并配一个「一次性烧录」工程把音频灌进 flash。

## 仓库与分支
真正的仓库是 `e:\vivado_pj\KWS\KWS_serial\`(git)。
- 主开发线 = **`dual_engine_dev`**,其 tip = 标签 **`stable_V6`** = 已签收/已上板/已部署的
  "不带 norflash" 版(WNS +0.103ns,**别动它**)。
- 现在工作在 **`feature/norflash-ppi`** 分支(从 `stable_V6` 拉出,+13 个提交,**尚未合并**回主线)。
  所有 norflash 工作都隔离在这条分支和独立工程目录里,**不能覆盖已部署版**
  (`kws_bd_2021` 的 bit 是 6-15、`kws_bd_2021_norflash` 的 bit 是 6-28,必须保持不动)。

## 先读这几个文件再动手(都在 `KWS_serial/doc/`)
- `norflash_feature_status.md` — 特性总状态,开头有"已签收版 vs 开发中特性"对照表。
- `plan_norflash_read.md` — 读控制器方案(路径 a:flash→FIFO→PS PIO→DDR→AXI-DMA→KWS)。
- `plan_flash_provisioning.md` — 烧录工程方案(含 AS-BUILT 与构建结果)。
- `norflash_datasheet_params.md` — 已逐条核实并锁定的 datasheet 参数(表→参数映射)。
- `norflash_part_selection.md` — 选型(目标件 vs 市场等价测试件)。

根目录 `CLAUDE.md` 有工具链/RTL 规范/常用命令;记忆 `MEMORY.md` 有板级部署和一个重要
环境坑(`env-vivado-ipi-batch`)。

## 当前状态:读链 + 写链的 RTL/仿真/BD/bitstream/XSA/Vitis 全部已就绪
- **读**:`src/norflash_reader.v`(仿真 6/6),已并入 `kws_bd_2021_norflash`(WNS +0.126),
  PS 程序 `vitis_app/kws_main_norflash.c`(编译干净,含"flash 取数 vs 内嵌数组"双源等价校验)。
- **写(烧录)**:`src/norflash_writer.v`(仿真 34/34),独立工程 `flash_prov_bd_2021`
  已出 bit+XSA(WNS +3.274ns,842 LUT/49 IOB),PS 程序 `vitis_app/flash_prov_main.c`
  (ID 门禁→擦扇区→32字 WRBUF 分块编程→回读校验,已编译)。
- **关键布局约定**:样本 t 存放在 flash 字地址 `t*16384`(读、写两侧必须一致)。

## 重要环境坑
用 Vivado **2021.1 `-mode batch`** 跑 `create_bd_2021*.tcl`(BD 构建)时,`create_bd_design`
会间歇性报 `couldn't read file <框架>.tcl: No error`(对存在的文件),这是 Windows 杀软锁
Vivado 安装目录的 IPI Tcl 文件,**不是脚本 bug —— 直接重跑即可**(Defender 缓存干净判定后
一般第 2-3 次就过;可用重试循环:命中 `couldn't read file .*No error` 就重跑)。永久解:把
`E:/vivado2021.1` 加入杀软实时扫描排除项。Vivado **2019.2** 的 xsim/综合不受影响。

## 还剩什么(硬件门槛)
只剩**上板**:需要实体 flash + TSOP56 转接板 → 用烧录工程灌音频 → 用读工程跑 KWS 双源
等价验证。选型见 `norflash_part_selection.md`。

> **给新 session 的指令**:先读上面的 doc 确认现状,然后等用户给下一步指令,**不要擅自改动
> 已部署的主线 / 工程**。
