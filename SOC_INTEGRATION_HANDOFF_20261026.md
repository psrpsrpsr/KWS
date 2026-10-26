# CAF1 / STR1 SoC 代码交接说明

整理日期：2026-10-26。本次只整理交付包和文档，没有修改 RTL、模型或调度 ROM，也没有重新运行硬件仿真。
生产实现来自 `e13d979`，已验收的源码与证据基线为 `19504e26405e9d588c02cad6d681e98baaa9e78b`，
对应标签 `kws-soc-str1-v0.5-r1-20261024`。压缩包自身的精确提交号及逐文件 SHA-256 见根目录 `PACKAGE_MANIFEST.json`。

**当前结论：STR1 协议和 SoC 子系统联调通过；全芯片硬件源编译通过，但完整顶层展开尚未通过，不能视为整芯片 demo 已运行。**

## 1. 压缩包内容与正确入口

本包保留完整受版本管理的工程目录，包括 SoC、NPU、FE、生成绑定、软件驱动、测试、脚本、模型资料、说明文档、PDF及历史 release。
模型和验收所需的部分 `build/` 数据存放在 `releases/` 内的归档中，需要时按第7节恢复。
保留历史资料是为了追溯；历史文件的存在不表示它被当前清单选中。

- **生产 NPU / FE**：`rtl/v1/`；当前 wrapper：`rtl/v1/soc/abi2_kws_axi_top.sv`。
- **实际 SoC**：`soc/pulp_npu_v2/`；默认集成顶层：`pulpissimo`。
- **正式构建清单**：`soc/pulp_npu_v2/rtl.json`、`sim.json`，路径相对该目录。
- **接口 schema**：`spec/soc/kws_stream_soc_v1.json`；生成绑定：`generated/soc/kws_soc_pkg.sv`、`sw/include/kws_stream_soc_v1.h`。
- **CPU 软件**：`sw/kws_stream_host.c`、`sw/kws_soc_driver.c`及其头文件。
- **测试入口**：`tb/v1/soc/`、`scripts/run_kws_stream_rtl.py`、`scripts/run_kws_soc_compile.py`。

必须整体解压并保留层级：SoC 清单中的 `../../rtl/` 和 `../../generated/` 指向本包根目录。
JSON 的 `defines`、`incdirs`、`file_type` 都属于构建输入，TXT 路径清单不能替代这些选项。
RTL清单705项；SIM清单804项、803个唯一文件，原SIM中的重复项保持原样。

不要把 `soc/abi2_kws_axi_top.sv` 接收快照、`algorithm/**/project/`、`kws-stream-eval-20261013/` 中的研究副本当作生产 RTL。
`soc/pulp_npu_v2/filelists.zip` 是原始清单快照；`filelists_caf1_str1.zip` 才是当前清单的同步副本，后者自身也不是完整源码包。
旧 `working_dir/npu_v1/` 目录当前仅选入 adapter，旧计算核没有与新 NPU 混编。

未包含 Git 数据库、构建工作库、波形、虚拟环境、外部原始音频集和未跟踪的旧草案。
因此这是源码与资产交付包，不是 Git 历史备份，也不包含 Vivado/GCC/Python 安装程序。

## 2. SoC 相比接收原件的具体修改

下表路径相对 `soc/pulp_npu_v2/`。原件已保存在v0.5 release中，可以恢复后逐字节比较。

| 文件 | 改动及作用 |
|---|---|
| `rtl/pulp_soc/rtl/pulp_soc/autonomy/soc_task_mailbox.sv` | 区分有限窗与STR1准入；保留流式能力bit1，使用独立audio-ready；STR1不再被4040/16长度和有限程序ready条件拒绝；成功最终结果长度为0 |
| `rtl/pulpissimo/working_dir/npu_v1/rtl/v1/abi2_axi/abi2_kws_pulp_adapter.sv` | 连接新版wrapper，透传能力、I2S外设编号和独立reclaim来源；quiesce立即通知NPU，DMA guard在backend idle后才封口，允许最后状态写回 |
| `rtl/pulp_soc/rtl/pulp_soc/soc_interconnect_wrap.sv` | 贯通新能力和audio-ready；区分manager的CPU reclaim与普通外部quiesce；传递I2S编号及回收超时参数 |
| `rtl/pulp_soc/rtl/pulp_soc/autonomy/soc_access_guard.v` | 将I2S冻结计数高字`+0x60`加入合法只读状态访问 |
| `rtl/pulp_soc/rtl/pulp_soc/autonomy/soc_resource_apb.v` | 显式接收reclaim状态；在严格的reserved/owned/frozen条件下退休竞争中的冗余CLAIM/RELEASE，避免重复管理命令或不必要SLVERR |
| `rtl/udma_i2s/rtl/i2s_rx_lifecycle.sv` | source/冻结槽计数扩为64位，修正空闲接管与生命周期检查 |
| `rtl/udma_i2s/rtl/udma_i2s_top.sv` | 连接64位计数及高字寄存器，支持合法的空闲配置清零；实际ARM/START仍检查格式 |
| `rtl/pulpissimo/hw/pulpissimo.sv`、`soc_domain.sv`、`rtl/pulp_soc/rtl/pulp_soc/pulp_soc.sv` | 连接新参数；正式顶层pulpissimo默认开启CU、audio task、I2S streaming三个使能，回收预算逐层传递 |
| `rtl.json`、`sim.json`及两份`.sources.txt` | 选择根目录新CAF1核，保留原分组宏/include；补入已有但漏列的GPIO input stage和CPU wrapper |
| `README_CAF1_STR1.md`、`filelists_caf1_str1.zip` | 新增构建说明和同步清单包 |

`soc_resource_mgr.v` 的核心管理逻辑没有因本轮而改写；修复主要位于它周围的握手、参数和APB接入。
DMA guard的停机时机调整发生在adapter的连接控制中，不能把它误述为重写了整个DMA guard。

NPU侧对应修改位于根目录 `rtl/v1/soc/`：顶层连接、资源控制、STR1会话、PCM格式器和结果writer。
主要新增/修正了64位统计、截断logits包报错、consumer倒退检测、最终AXI payload稳定性、
最终写回B失败上报、CLAIM/RELEASE回收竞争及CPU驱动错误快照处理。
SoC外部物理端口未增加；adapter到NPU内部新增 `cu_reclaim_req_i`，NPU wrapper由147变为148端口。

## 3. 当前架构

```mermaid
flowchart LR
  CPU[CPU master] --> BUS[SoC互连]
  BUS --> MB[资源管理页与mailbox]
  BUS --> CSR[NPU控制从接口]
  MB --> AD[adapter与DMA guard]
  CSR --> NPU
  AD --> NPU
  MIC[I2S串行音频] --> I2S[SoC I2S接收器]
  I2S --> FIFO[异步FIFO与PCM格式选择]
  subgraph WRAP[CAF1 NPU wrapper]
    FIFO --> FE[Hamming FE]
    FE --> NPU[因果流式及有限窗共享执行后端]
    NPU --> WR[结果writer]
  end
  NPU --> CU[32位CU控制主口]
  CU --> MB
  CU --> I2S
  WR --> AXI[64位AXI数据主口]
  AXI --> L2[L2 control与结果ring]
  CPU --> L2
  NPU <--> MACRO[外部Macro接口]
```

FE和NPU位于同一个wrapper中；I2S仍是SoC外设。音频由专用握手通道进入异步FIFO，CPU不必按窗搬运PCM。
CPU通过SoC总线作为master配置NPU：控制页`0x10000000`，资源管理页`0x1a107000`，mailbox基址`0x1a107800`。
NPU通过自己的AXI数据master访问L2，并通过CU控制master配置资源、I2S和事件。

STR1协议为1.1（`0x00010001`）：descriptor128 B、control64 B、结果record32 B。
每条record携带task_seq、generation、window_end、startup和12个INT8 logits。
STR1任务要求flags=1、audio_mode=1、资源mask=0x10，普通input/output地址与长度为0。
窗口结果进入ring；mailbox只在整个会话结束时完成一次，成功result_bytes=0。
有限任务保持flags=0、4040 B输入/16 B输出，两个执行模式互斥并共享后端。

## 4. 启动、持续监听和结束

1. CPU装载并发布CAF1模型generation；流式使用配套CFP1 ROM，不要求有限窗程序已装载。
2. 分配一致或无缓存的L2 descriptor/control/ring；检查上一会话已经ACK。
3. AUTHORIZE I2S；资源无主时先RECLAIM给CPU，再OFFER给NPU。
4. 持有全局CPU命令锁，预初始化下一task_seq和控制块，执行release barrier后提交START。
5. mailbox准入后，NPU读取描述符、CLAIM、配置I2S和事件，再启动接收。
6. I2S→FIFO→PCM格式器→FE→CAF1；writer在记录写B响应成功后发布producer。
7. CPU循环pop/poll，读取记录后再更新consumer。不能只等待最终完成而不消费ring。
8. STOP/ABORT/quiesce/reclaim触发停止新输入、停止I2S、冻结COUNT、退休FIFO与事务、处理FE/NPU尾部、最终状态写回、资源及事件清理。
9. mailbox最终完成后CPU核对结果、消费或显式丢弃剩余记录、ACK，才允许复用缓冲区及启动下一会话。

正常STOP收尾已接收的完整特征帧，不追加有限语句flush的尾部补零；取消可以丢弃尚未发布的结果。
普通STOP、ABORT和外部quiesce由NPU执行RELEASE；CPU reclaim由manager负责最终所有权移交。
NPU在grant仍有效时先证明排空，不能等待grant清零后才ACK，否则会形成循环等待。
已呈现的AXI VALID必须保持至握手完成。永久背压或超时不能伪造排空。

## 5. 已有验证及数据口径

以下均来自2026-10-24冻结运行，本次打包未重跑这些RTL测试。

| 项目 | 已有结论 |
|---|---|
| 7个模块top | 全部PASS；包含writer、格式/CDC、生命周期、mailbox、manager和APB竞争 |
| 7个SoC子系统场景 | 全部PASS；6类停机/重启共12会话，加连续流/有限窗混合场景 |
| 连续流 | 20640 PCM、41279槽、128帧/5120特征字节、28条记录；参考逐字节一致，16槽ring回绕 |
| 后续有限任务 | 同一次长仿真中seq101/102均通过，长场景共497检查 |
| 软件与工具 | 67项C主机mock、26项Python测试通过；不等于CPU固件执行 |
| 正式SoC清单 | 705项RTL中排除2个未实例化DPI驱动，其余703项编译通过；完整展开失败。SIM804项仅审计 |
| 独立恢复 | 8包14492资产、21份报告冻结来源、1176项源码/集成资料核对成功 |

系统测试使用真实协议RTL和串行I2S接收器；CPU总线访问、部分互连/APB运输、L2及Macro由测试模型提供。
不是完整CPU指令驱动的整芯片运行，也不是板级麦克风测试。

| 指标 | 数值与范围 |
|---|---|
| 首PCM到首logits最后一拍 | 25480230 SYS周期；25MHz下1.0192092秒，不含CPU装载模型 |
| 相邻logits | 250000～250004周期；10～10.00016ms，观测值而非最坏保证 |
| RAM数组 | 140252 B / 136.965 KiB，双模式NPU、FE及相关FIFO；不含Macro、L2/CPU/cache、ROM和物理映射开销 |
| 外部L2每会话 | 128+64+32×ring_slots B；16槽为704 B |
| 计算量 | 24956 MAC/帧；100帧/s为2.4956 MMAC/s，模型/调度解析量 |
| 有效载荷速率 | I2S立体声32位槽128kB/s，PCM32kB/s，特征4kB/s，结果记录3.2kB/s |

含producer发布和常规control轮询的NPU结果路径预算约12kB/s；不包含CPU访问、AXI协议开销、满队列轮询及计算后端内部访存，不能称为全芯片内部总带宽。
28条记录的window_end为100～127、全部startup=1；完整因果历史从216起具备，本轮SoC长场景尚未跨过该暖机点。

## 6. 验证中遇到的问题与尚存边界

### 已修复的问题

- 旧mailbox固定有限窗合同，拒绝STR1；能力bit1被截断，audio-ready与finite readiness混淆。
- DMA过早封口阻止最终写回；外部quiesce与CPU reclaim责任混淆，存在互等风险。
- CLAIM/RELEASE与回收竞争、空闲I2S supported、禁用TX配置、PDM/DSP空闲清零访问不匹配。
- 槽计数约37小时边界、consumer倒退、半个logits包永久等待、最终AXI部分写后快照不可信。
- 清单漏列既有gpio_input_stage和cv32e40p_wrapper；Windows命令过长改用分组`.prj`。
- 测试入口缺依赖、旧TB未给两条finite留够超时预算；失败/手动停止运行全部保留。

### 未解决或未充分验收的问题

| 问题/条件 | 当前行为及后续工作 |
|---|---|
| 全SoC展开工具问题 | XSim2021.1在原始`fpnew_pkg.sv:340`的`FP_ENCODINGS[fmt].exp_bits`报XSIM43-3254/43-4542；`-dup_entity_as_module`重试仍失败。该文件与原件SHA一致；需兼容原SoC的仿真工具继续完整展开，不能把子系统PASS当全芯片PASS |
| 断言与DPI工具限制 | XSIM兼容宏省略不支持的断言，两个未使用DPI驱动显式排除；无完整SVA或SIM全表运行结论 |
| 启动期强制回收 | 配置写/START在freeze后才到access_guard时仍可能被拒绝并安全隔离。CLAIM/RELEASE特例不保证任意启动拍均可无故障取消重启，需继续完善逐拍竞争与恢复策略 |
| 排空超时 | 默认65535周期不是任意负载/背压的最坏保证；联调使用1000000周期。超时保留fault/freeze/ownership，软件TIMEOUT也不代表硬件已停止 |
| 结果消费和缓存 | ring满会报错停止，不覆盖未读结果；共享L2须一致或无缓存，整行clean/invalidate可能覆盖另一方字段，平台必须落实barrier和全局命令锁 |
| 错误会话统计 | 最终burst可部分写入后失败，mailbox晚到错误可能覆盖先前错误；驱动对所有非零mailbox error返回control_valid=0，不能将控制区当作可靠统计 |
| 长期覆盖 | 64位槽/PCM计数已扩展，但FE帧编号仍有32位边界，100帧/s约497天；未进行该时长仿真，也未在最终SoC场景覆盖完整历史暖机后的长程连续运行 |
| 平台/物理验收 | 麦克风声道/有效位、真实时钟、CPU BSP/启动镜像、实体Macro未定；综合、CDC、STA、面积功耗和物理RAM映射另行验收 |

后续优先顺序：兼容工具下完整SoC展开 → 启动冻结竞争与恢复策略完善 → 跨完整历史暖机的长流和背压/超时覆盖 → 平台参数确定后的CPU/板级及物理验收。
以上是明确的后续工作，不是本次压缩包已证明完成的功能。

## 7. 解压后的检查和测试入口

在解压后的包根目录执行。Python/GCC/Vivado须自行安装，原脚本中的`E:/...`默认工具路径需按本机调整。
本包根目录没有`.git`，不宜直接运行依赖`git rev-parse`的独立检出恢复总脚本；使用以下逐包恢复命令即可。

```powershell
# 检查收到的整个ZIP；此命令只用Python标准库，不需要Git
python tools/package_kws_source.py --verify ../kws_caf1_str1_soc_20261026.zip

# 先恢复v0.5全部8包：包含原始SoC、实际系统fixture和成功/失败运行
Get-ChildItem releases/kws-soc-str1-v0.5-20261024/part-* -Directory | ForEach-Object {
    python tools/kws_revision_archive.py restore --archive-dir $_.FullName
    if ($LASTEXITCODE -ne 0) { throw "restore failed" }
    python tools/kws_revision_archive.py verify --archive-dir $_.FullName --check-worktree
    if ($LASTEXITCODE -ne 0) { throw "verify failed" }
}

python tools/gen_kws_soc_abi.py --check
python tools/build_kws_soc_manifests.py --check
python tools/audit_kws_soc_filelist.py --soc soc/pulp_npu_v2 --output build/delivery_filelist_audit
python tools/str1_driver_check.py --cc C:/path/to/gcc.exe

# 完整SoC编译/展开：既有XSim2021.1限制仍可能复现，不是保证通过的命令
python scripts/run_kws_soc_compile.py --exclude-unused-tbtools --xsim-bin C:/path/to/Vivado/bin

# 实际SoC子系统的7场景回归（原工具基准为Vivado2021.1；长场景耗时较长）
python scripts/run_kws_stream_rtl.py --filelist tb/v1/soc/soc_str1_system_files.f --top soc_str1_system_tb --fixture build/kws_soc_v1/fixture --include-dir soc/pulp_npu_v2/rtl/axi/include --include-dir soc/pulp_npu_v2/rtl/common_cells/include --include-dir soc/pulp_npu_v2/rtl/uvm_1_2 --scenarios tb/v1/soc/str1_scenarios.json --timeout 2400 --xsim-bin C:/path/to/Vivado/bin
```

恢复工具遇到不同字节的既有文件会拒绝覆盖。请使用新的解压目录，不要把历史build内容强行覆盖到正在开发的工程。
恢复后的`build/kws_soc_str1_v1/acceptance.json`是验收索引；系统报告为
`build/kws-stream-rtl-20261024-020212-2b633336/report.json`，完整展开失败报告为
`build/kws-soc-compile-20261024-024047-f77cd21e/report.json`。
报告保留运行时绝对路径用于追溯；迁移机器后应使用上述入口重新生成运行，而非原样执行旧日志中的绝对路径。

## 8. 随包重点文档

- [8页架构与运行流程PDF](output/pdf/kws_str1_soc_architecture.pdf)
- [当前STR1 1.1架构](docs/architecture/kws_soc_str1_v1_1.md)
- [SoC正式构建说明](soc/pulp_npu_v2/README_CAF1_STR1.md)
- [CPU驱动合同与使用流程](sw/STR1_HOST_GUIDE.md)
- [本轮实际验收与失败记录](docs/versioning/versions/kws-soc-str1-v0.5-20261024.md)
- [整体升级实施记录](docs/plans/kws_str1_soc_upgrade_20261024.md)
- [因果迁移原计划](docs/plans/kws_causal_rtl_migration_v1.md)
- [因果实现与模型版本](docs/architecture/kws_causal_rtl_v1.md)
- [v0.5资产恢复说明](releases/kws-soc-str1-v0.5-20261024/README.md)
- [版本总账](docs/versioning/CHANGELOG.md)

原接口文档和旧计划也随包保留，阅读其历史结论时以本文及当前STR1 1.1文档为准。
