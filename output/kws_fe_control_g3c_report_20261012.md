# G3-C 前处理 AXI-Lite 控制接口与联合回归

日期：2026-10-12。FE AXI-Lite控制RTL及功能验证已完成：三个测试层级各两个seed通过，三个仿真负例均准确拦截，11项日志变异被拒绝。但**整体保护门禁未通过**：仿真期间原UVM文件发生并行修改，不能声明旧304文件全部保持原快照。实际编译的FE/NPU RTL、测试台、工具脚本及数值fixture哈希均一致。详见下文独立的功能与保护结论。

## 本节点的实际增量

前处理FE现在具有真实、可综合的AXI-Lite控制接口，软件可以配置PCM/特征地址和epoch，发出START/ABORT，查询结果并处理IRQ。FE和NPU在联合测试中都通过各自的AXI-Lite接口控制，实际数据仍走AXI64共享内存。

与G3-B相比，消除了测试主机直接驱动FE descriptor/job引脚的依赖。本任务没有改动原FE数值算子、NPU CSR语义或既有UVM环境；工作区中其他并行的UVM修改全部保留。没有重新训练，也没有替换选定checkpoint。

**尚未实现统一START的硬件调度器。** 本节点是独立FE控制端口，两个阶段仍由测试主机顺序启动。共享AXI-Lite入口、自动FE→NPU发令和跨阶段取消属于下一节点；FE算术资源也尚未与NPU共享。

| 文件 | 用途 |
|---|---|
| [kws_fe_csr.sv](../rtl/v1/frontend/kws_fe_csr.sv) | 固定profile初始化、CSR、任务参数快照、取消、结果与IRQ |
| [kws_fe_axil_top.sv](../rtl/v1/frontend/kws_fe_axil_top.sv) | 原AXIL adapter + 新CSR + 原FE AXI top |
| [kws_fe_csr_tb.sv](../tb/v1/frontend/kws_fe_csr_tb.sv) | 中性CSR接口单元测试，使用mock FE端点精确制造竞争边沿 |
| [kws_fe_control_transport_tb.sv](../tb/v1/frontend/kws_fe_control_transport_tb.sv) | 真实AXIL top及FE的预检查、取消、poison和flush定向测试 |
| [kws_fe_control_chain_tb.sv](../tb/v1/frontend/kws_fe_control_chain_tb.sv) | 双AXIL控制、真实PCM→FE→NPU→logits联合测试 |
| [run_kws_fe_control.py](../scripts/run_kws_fe_control.py) | XSim2021.1、隔离目录、多seed、负例和源码保护 |
| [audit_kws_fe_control.py](../scripts/audit_kws_fe_control.py) | 日志、计数、来源、代码保护及检查器变异审计 |
| [FE控制接口合同](../spec/frontend/kws_fe_control_g3c_contract.md) | 完整寄存器表、竞争规则和FC01～FC10验证追踪 |

## 软件接口和已固定规则

预留FE地址窗口 `0x900～0x9cc`。这是独立FE AXIL从端中的地址，还没有接入原NPU AXIL译码器。重点寄存器为CONTROL `0x904`、STATUS `0x908`、RESULT_STATUS `0x90c`、IRQ_ENABLE/STATUS `0x910/0x914`、PCM地址 `0x918/0x91c`、特征地址 `0x920/0x924`、EPOCH `0x928`。

1. reset/common flush后自动握手装入五条固定descriptor；软件能只读检查，不开放任意descriptor或M/S改写。
2. START接受时快照完整地址和epoch。后续job_ready撤销时保持job_valid和payload；busy或旧DONE/IRQ未清理时拒绝重START、有效改址。
3. 可写地址的WSTRB=0是无副作用OKAY；非法/未对齐/只读地址写入仍SLVERR。CONTROL多命令置位拒绝，不部分执行。
4. ABORT在中性CSR请求接受的同一边沿送达FE，并保持取消请求直到终态，避免额外寄存一拍错过末尾响应；已经发布的终态不能被ABORT撤回。
5. DONE和IRQ分别确认：CLEAR_RESULT不确认IRQ；IRQ W1C不清结果、不释放AXI所有权。完成与W1C同拍时完成优先。
6. missing-RLAST可以先上报错误，但BUSY/POISONED/OUTSTANDING继续保持。foreign RID的LAST不解除所有权；匹配LAST排空不覆盖首错、不重新产生IRQ。
7. common flush须覆盖控制面、FE和外部响应域；保留配置地址、epoch和IRQ mask，取消旧任务/结果/IRQ并重新初始化。reset另清配置。已提交的外部写不能回滚。

固定profile仍为16000点PCM16、101帧、4040字节INT8特征、M=1233805362、S=47。MODEL_ID只读显示 `0x4b574645`，不是硬件身份校验或checksum；统一调度前仍须确认NPU镜像兼容。

## 正常测试结果

全部使用XSim2021.1。三个测试层级各运行seed1和seed7；这不是六种独立功能场景，也不是UVM覆盖率。

| 层级 | 每个seed的实际结果 | 测试边界 |
|---|---|---|
| CSR单元 | 220项检查、144次中性请求；15条初始化握手、6个job、5个结果、1个flush取消、pending=0 | FE端点为mock；用于精确验证状态和竞争，不执行FFT |
| 真实控制/传输 | 4个预检查拒绝、2个取消、1个poison、2个flush；AR=4、R=5、结果=7、pending=0 | 原FE transport真实执行；任务早退，不代表全数值执行 |
| 双AXIL完整链路 | 2个任务、202帧、8080特征字节、24 logits字节、8填充字节、33334次macro发令；pending=0 | 全FE/NPU RTL执行；物理CIM仍为原功能模型 |

CSR单元遍历16种WSTRB，并检查启动快照、pending job取消、初始化失败、重复/迟到终态、同拍IRQ确认与完成、flush配置保留及reset清零。seed改变部分写入数据，不能据此宣称随机空间已穷尽。

真实传输测试覆盖零地址、未对齐、地址重叠和64bit尾界溢出，均禁止AR/AW；覆盖AR呈现但未被接受时的取消，以及AR接受前/后的common flush。特别将已接受的AXIL ABORT与missing-RLAST响应对齐同一边沿，确认协议错误优先于取消。正确终止响应排空后再运行取消任务，验证恢复能力。

完整链路每个seed通过FE AXIL完成 **41次读、33次写**，对应 **41个R响应、33个B响应**。AW/W到达顺序错开，B/R响应持续反压3周期并检查稳定；任务间不reset、不重载NPU模型。FE特征由真实W握手写入共享内存，NPU只读取这份实际数据，golden不作为输入注入。

两个seed合计4次完整任务：404帧、16160字节特征及等量NPU输入、48字节logits、16字节零填充逐字节匹配；NPU退休276条指令，其中CIM76、NFU200，macro发令66668次。

样本仍为G3-B冻结的 `no/e14a99a5_nohash_0.wav` 和 `_silence_/101.wav`。这是一个关键词和一个silence样本，不是新100条语音回归，也不是新准确率评估。

### 实际背压与周期

| seed | master | AR等待 | AW等待 | W等待 | R反压 | 最后B等待 |
|---|---|---:|---:|---:|---:|---:|
| 1 | FE | 1138 | 150 | 2297 | 20466 | 64 |
| 1 | NPU | 153 | 8 | 12 | 22753 | 64 |
| 7 | FE | 1156 | 149 | 2323 | 20480 | 64 |
| 7 | NPU | 156 | 8 | 10 | 22754 | 64 |

每个master的最后B等待64周期来自两个任务各32周期，期间禁止提前成功。两端都使用非零高32bit地址和4KB边界拆burst，最终无遗留事务，保护区及特征不可被NPU改写。

| seed | 样本 | FE发令至特征检查 | FE发令至最终结果/CSR检查 |
|---|---|---:|---:|
| 1 | no | 8203877 | 10857497 |
| 1 | silence | 8203881 | 10857502 |
| 7 | no | 8203903 | 10857525 |
| 7 | silence | 8203891 | 10857510 |

单位为测试台周期，包含主机检查及背压，不等于算术吞吐。没有进行本节点综合或STA，10ns仿真时钟不证明100MHz可收敛。

## 证据与复现

最终记录：

- [CSR回归](../build/kws-fe-control-20261012-204115/report.json)
- [真实传输回归](../build/kws-fe-control-20261012-204300/report.json)
- [完整链路回归](../build/kws-fe-control-20261012-204105/report.json)
- [独立审计：功能通过、保护快照漂移](../build/kws-fe-control-audit-20261012-205125/report.json)

### 负例与独立审计

三个独立仿真负例均只有一次预期Fatal，没有正常PASS：

| 注入 | 精确命中 |
|---|---|
| 只篡改CSR VERSION期望值 | `CSR read mismatch` |
| FE真实完成后篡改共享内存特征首字节 | `NPU input differs from committed FE feature` |
| 只篡改logits首字节期望值 | `network logits mismatch byte=0 actual=ec expected=ed` |

后两个负例都实际计算完第一条PCM的101帧前处理，未跳过FE或用golden替代数据路径。独立审计另对三种日志注入pending非零、重复PASS、隐藏Fatal，并对完整链路注入错误控制计数和错误NPU读计数，共11项变异均被拒绝。这些变异是审计器自检，不计作11次RTL仿真。

独立审计确认三个层级使用相同源码与fixture快照，重验源WAV、冻结checkpoint、镜像、648项packed结果和逐worker资产哈希。

### 为什么整体门禁仍不是PASS

完整链路runner的两个正常run及两个negative均通过，`changed_sources=[]`，但仿真结束时检测到5份受保护UVM文件与起点不同，所以原始 `report.json` 保留 `passed=false`。不是数值错误、超时或仿真崩溃。

20:51:25独立审计时，304份历史保护文件中有7份UVM文件已变化：`interfaces/abi2_uvm_w3_status_if.sv`、`pkg/abi2_uvm_w3_pkg.sv`、`scoreboards/abi2_uvm_job_scoreboard.svh`、`tb/abi2_uvm_exception_top.sv`、`tb/abi2_uvm_w3_top.sv`、`w3/exception_files.f`、`tests/w3/abi2_uvm_w3_test.svh`，均位于 `tb/v1/abi2_uvm/`。差异涉及被动覆盖观察及异常测试接入；本任务未对其修改或回滚，也不代替对应任务验证其正确性。

这些文件均不属于本次编译及include依赖集合；其变化不改变已编译的FE/NPU仿真，但使“旧工作区完全未变化”的保护承诺不成立。审计因此输出 `functional_evidence_passed=true`、`protection_passed=false`、`passed=false` 并返回非零；同时记录历史/当前哈希。不重写原失败记录、不更新历史baseline、不把无关源码变动静默忽略。实际编译源码或fixture若有漂移，仍直接拒绝功能证据。

后续应先建立隔离的回归源码快照，分别绑定FE/NPU编译依赖和当前UVM版本，再开展统一调度验证；不通过回滚正在进行的UVM工作来获得绿色门禁。

本节点复用G3-B的648项软件packed验证及其冻结fixture，不把它们算作本次新增RTL测试。checkpoint SHA256：`815afd99d834c040abd3ab9bd28f92502f63da058a11bd01aa5f896927febca2`；独立镜像SHA256：`78a02af1a13027026c954f5e8995747556d338bffeb382cd7add83fe73edd643`。原旧NPU镜像另行保留，不能混用旧模型的准确率或100音频结论。

在仓库根目录执行：

```powershell
E:/miniconda/python.exe -B scripts/run_kws_fe_control.py --fixture build/kws-pcm-chain-assets-20261003-222250 --suite csr --seeds 1 7 --negative
E:/miniconda/python.exe -B scripts/run_kws_fe_control.py --fixture build/kws-pcm-chain-assets-20261003-222250 --suite transport --seeds 1 7
E:/miniconda/python.exe -B scripts/run_kws_fe_control.py --fixture build/kws-pcm-chain-assets-20261003-222250 --suite chain --seeds 1 7 --negative
```

每次生成独立timestamp目录。当前runner仍严格检查G3-B历史保护快照，因此在上述UVM并行修改后的现工作区直接重跑会被保护门禁拒绝；需先完成前述隔离快照/基线整理，不应改旧报告或恢复他人的文件来绕过。审计时把三次相同源码快照的report路径传给 `scripts/audit_kws_fe_control.py --reports`，不要混用不同版本。

## 迭代记录与尚未关闭的边界

初次完整链路在执行过程中，静态复核发现新测试台将FE写事务计数门槛误写为至少35次，而既定刺激序列实际应为33次。主动停止该轮两个隔离仿真kernel，保留 `build/kws-fe-control-20261012-203703` 的失败/中断记录；它不是RTL功能失败，也不计入通过证据。随后改为精确检查41读/33写及响应守恒，并重跑全部三个层级，使最终记录绑定同一源码快照。没有放宽数值期望，也未因此修改生产RTL。

本次文档按文档技能的要求区分实现、证据和边界；按流水线及验证技能固定握手边沿、快照、终态保持、独立golden和负例检查。

下一节点应实现统一控制/自动顺序调度：一个请求快照PCM、特征和NPU任务参数；仅在FE成功且总线无遗留事务时允许NPU启动；FE失败禁止NPU发令；定义并验证NPU忙、跨阶段取消、结果/IRQ归属和公共flush。统一调度前先固定控制所有权，避免软件同时直接启动FE/NPU破坏原子性。

本节点不覆盖统一硬件调度、可综合共享AXI仲裁器、CPU驱动/缓存一致性、新增FE UVM覆盖或ASIC集成。新AXIL顶层的ABORT与完整数值任务最后B同拍竞争尚未单独做全链路定向用例；本次真实同拍错误/取消用例是读侧missing-RLAST，不能替代所有写回边界竞争。
