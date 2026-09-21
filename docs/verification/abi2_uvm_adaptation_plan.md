# ABI2 / W8A8 UVM 适配范围与实现顺序

2026-09-16 W3 执行补充：[真实 AXI 单任务报告](../../output/abi2_uvm_stage_w3_report.md)。真实装载 sequence、memory UVC/top 接合、AXI/CSR/IRQ actual collector 已实现；sample0 输出及完成顺序通过并复验。当前在 D04（已发布模型 metadata 的零 WSTRB 是否应使模型失效）处等待用户决定，未改生产 RTL。下文历史“待实现”项以该报告的实际范围为准；M2 全部验收、连续任务、错误/恢复和覆盖闭合仍未完成。

2026-09-15 执行补充：[W2a 报告](../../output/abi2_uvm_stage_w2a_report.md) 与 [组件说明](../../tb/v1/abi2_uvm/w2/README.md)。collector/快照/账本基础及真实基础 CSR 接入已实现并测试。

同日 W2b 补齐固定 sample0 的 fixture reference adapter；[W2b 报告](../../output/abi2_uvm_stage_w2b_report.md)记录完整字节绑定、独立参考重算、2 个正测和 17 个精确负测通过。W2/W3 的真实装载、actual collector、完整 AXI 数值任务验收仍待继续；合成配置事件不能代替实际 DUT 验证。以下阶段依赖和 M2 门槛不变，历史“拟建”清单的最新状态以上述报告为准。

版本：1.0，2026-09-12；与 [testplan](E:/24212020150/intern/achieve_memory/docs/verification/abi2_w8a8_testplan.md) 配套。D01 已确认 XSim 2021.1，D02 已确认暂不增加硬件镜像校验和 DUT watchdog，D03 已明确批准保留 missing-RLAST 恢复限制。用户已授权分阶段构建和验证；W1及真实DUT基础CSR实现已开始，W2～W5按下述依赖推进，不视为已实现/通过。

## 1. 复用依据与主要差异

现有可查 UVM 位于 `build/upstream_nebulacore/targets/nc_a0_single_macro/dv/uvm/`。已检查 class 的继承、HDL interface 和主要连接；不能只把旧 DUT 实例名换为 ABI2。

| 对象/实体 | 实际分类与现状 | ABI2 适配动作 |
|---|---|---|
| [npu_uvm_tb_top](E:/24212020150/intern/achieve_memory/build/upstream_nebulacore/targets/nc_a0_single_macro/dv/uvm/tb/npu_uvm_tb_top.sv:3) | HDL module，实例旧 npu_top、8-bit AXIL | 新 HDL top 连接 abi2_kws_axi_top，独立 clocks/reset/flush、AXI interfaces、物理 Macro 行为模型 |
| npu_axil_item | uvm_sequence_item object，addr 为8位 | 地址改12位，保留32-bit data/4-bit strobe；必要的PROT/事务UID/请求与响应时戳加入对象 |
| npu_axil_driver/monitor/sequencer | 分别继承 uvm_driver、uvm_monitor、uvm_sequencer 的 components | 复用 AW/W 并行和观察思路；所有地址缓存改12位，补 reset-aware等待、response available/completed区分及环境自测 |
| [npu_axi_mem_if](E:/24212020150/intern/achieve_memory/build/upstream_nebulacore/targets/nc_a0_single_macro/dv/uvm/interfaces/npu_axi_mem_if.sv:3) | HDL interface，data32/strobe4 | 改为data64/strobe8，覆盖当前AxCACHE/PROT/QOS/LOCK等sideband；不是UVM component |
| [npu_axi_mem_driver](E:/24212020150/intern/achieve_memory/build/upstream_nebulacore/targets/nc_a0_single_macro/dv/uvm/agents/npu_axi_mem_agent.svh:1) | uvm_component；旧逻辑只支持LEN=0/SIZE=0、单字节访问 | 按8-byte INCR burst重构计数/地址/last/ID和R/B响应；支持1～16拍、零WSTRB filler、独立背压、故障注入与reset |
| npu_axi_mem_monitor / npu_mem_item | uvm_monitor component / uvm_sequence_item object | 发布独立AR/R/AW/W/B观察事件与完整burst摘要；保留4-state payload，不把X转成0；不可由driver记录代替被动观察 |
| npu_byte_memory | uvm_object 状态容器，旧write_word为32位 | 复用独立byte存储、copy/freeze概念；新增64-bit/strobe8读写与完整地址/guard检查；DUT memory与reference snapshot必须不同对象 |
| [npu_descriptor_collector](E:/24212020150/intern/achieve_memory/build/upstream_nebulacore/targets/nc_a0_single_macro/dv/uvm/reference_models/npu_descriptor_collector.svh:7) | uvm_component，旧单DOT寄存器shadow | 重建ABI2 CSR、模型portal shadow、descriptor staging/active program、COMMIT/model generation和accepted START；不是bus monitor |
| npu_reference_request / npu_expected_job | uvm_sequence_item transaction objects | 重写字段为ABI2模型/程序/输入快照标识、地址、epoch/submission UID、期望输出与终止结果；不作为组件树节点 |
| [npu_reference_model](E:/24212020150/intern/achieve_memory/build/upstream_nebulacore/targets/nc_a0_single_macro/dv/uvm/reference_models/npu_reference_model.svh:3) | uvm_component；旧DOT、INT24、16-bit multiplier、half-away rounding | 不复用旧数学函数；对接ABI2独立integer reference/受哈希约束fixture，按下节分期实现 |
| npu_e2e_scoreboard | uvm_scoreboard component；旧单输出byte/内部writeback event | 根据真实AXI写事务重组输出，比较地址/字节/strobe/数量和job终止；允许expected/actual乱序到达，不依赖旧writeback端口 |
| npu_protocol_checker / npu_e2e_coverage | 均为uvm_component | 重写为ABI2 burst、CSR/IRQ、abort/drain、generation和跨任务覆盖；不沿用旧周期/trace状态常量 |
| npu_job_vseq / npu_smoke_vseq / npu_uvm_job_cfg | sequence objects / config object | 新ABI2装载、运行、清状态、恢复序列；配置存seed、fixture、预算、故障策略，不将sequence/config画成component |
| [npu_e2e_env](E:/24212020150/intern/achieve_memory/build/upstream_nebulacore/targets/nc_a0_single_macro/dv/uvm/env/npu_e2e_env.svh:1) | uvm_env component；TLM端口是成员 | 可复用职责分离，但连接改为ABI2 accepted/expected/observed流；reference_memory仍是object，不是env子component |

旧 memory driver 会将 ABI2 的 SIZE=3、多拍burst和正常全WSTRB判断为不支持；这是必须重构的协议能力，不只是位宽机械替换。

## 2. 独立目录与命名（分期实现）

当前主工作区 `tb/v1/abi2_uvm/` 下的 W1 实现使用 `probe/`、`interfaces/`、`pkg/`、`agents/`、`tests/`、`tb/`，以及 `axil/`、`memory/`、`csr/` 的独立 filelist，统一 `abi2_` 命名前缀。独立 runner 为 `scripts/run_abi2_uvm.py`。后续完整job的 `reference_models/`、`scoreboards/`、`checkers/`、`coverage/`、`env/`、`sequences/` 按阶段增加；当前不冒称已有完整E2E env。

不改旧工程，不能让新UVM文件进入生产RTL filelist。只在新HDL top实例真实 `abi2_kws_axi_top` 和 [现有Macro行为模型](E:/24212020150/intern/achieve_memory/tb/v1/models/abi2_cim_macro_model.sv)。该模型使用的是物理 N64/M8/R18/ACC24 边界；不能把其ACC24内部格式混同为整机post-op的ACC32/INT64数值ABI。首版不自写一个直接输出golden的core/Macro替身。

原规划轮次仅新增docs/verification文档与哈希清单；实施轮次增加独立UVM源码、runner和runner测试。新文件属于当前工作区，不自动操作另一个build/upstream_nebulacore仓库或GitHub分支。

## 3. 观察、预测和事务所有权

按 `uvm-architecture-discipline` 的独立性规则设计如下职责。下列名称是拟建角色，不冒充已经存在的class声明：

- AXI-Lite monitor（component）：采样 AW/W/R/B，独立配对并广播 observed transaction object，不解释模型是否合法。
- collector（component）：根据成功配置操作维护独立shadow；按WSTRB处理指针/数据/push/clear/publish/COMMIT，形成具有model/program generation的任务快照。
- reference adapter/model（component）：接受架构request object与独立冻结数据，产生expected object；不消费DUT的DMA返回数据作为数值输入。
- AXI memory driver（component）：作为reactive slave，根据独立dut_memory object响应总线并执行生效写；monitor只观察，不修改memory。
- scoreboard（uvm_scoreboard component）：保留两条独立的expected/actual流，检查结果与地址/顺序/次数；写回与CSR/IRQ结果合并到同一任务账本。
- protocol checker（component）：检查事务所有权、合法burst/byte范围、completion顺序、IRQ/clear、reset/abort/reload；数值和性能职责不混入总线monitor。
- intent checker（可先作为独立checker职责）：比较stimulus不可变意图与collector观察到的成功操作，防止driver自身错误导致reference与DUT共同自洽。

request、expected、observed、配置、snapshot都是objects/transactions；analysis port/export/imp是component成员/连接，不是组件树节点。对象经analysis传递后不得原地修改，入队需clone/copy；需要自定义do_copy的动态数组和内存快照须有深拷贝单元测试。

### 3.1 START 的观察时序与背压

旧monitor在BVALID&&BREADY时才发布完整写事务，但DUT可能已在BREADY之前启动。新环境必须同时保存请求配对、响应首次可见和响应完成的时戳，禁止把CPU消费B响应的时刻当成DUT唯一允许启动的时刻。

在AW/W都被接受时，为这次候选START保留不可变输入/配置快照和transaction UID；观察到对应成功响应后才确认accepted job。first BVALID/后续B握手的去重策略在monitor自测中锁定。先到达的DMA/IRQ actual事件缓存到pending账本，待accepted request确认后匹配；不能丢弃、误报无expected，或提前依据sequence意图认定成功。SLVERR不产生accepted job，但仍需检查拒绝副作用。

collector处理实际成功操作顺序及WSTRB，不可从DUT内部CSR读回值反向覆盖reference shadow。只读观测可校验shadow，不可成为预期配置来源。

### 3.2 匹配键与恢复

验证内部匹配键采用 `(reset_epoch, submission_sequence, model_generation, program_generation, job_id)`。其中submission_sequence/epoch是环境账本字段，不新增RTL端口；job_id允许复用。每个任务独立快照；load/publish期间与任务运行期间的内存生命周期分开。

soft abort保留pending AXI burst直到约定收尾；不能清掉expected/actual队列后直接宣布通过。hard reset/共同flush使旧epoch失效，并记录被取消的事务数量，slave一起恢复。错误任务允许已接受W写生效，checker按故障/abort脚本验证可达写前缀和filler，不要求全任务memory回滚。

任务终止不能单靠IRQ rising edge计数：IRQ可保持高电平，STATUS_CLEAR和W1C不同。以CSR结果、AXI事务收尾和任务账本共同判断一次架构结果；下一次START的清状态也应纳入测试。

## 4. 数值参考的分期实现

推荐先复用 [独立packed-image integer reference](E:/24212020150/intern/achieve_memory/tools/kws_abi2_reference.py) 和 [真实语音fixture导出器](E:/24212020150/intern/achieve_memory/tools/export_kws_w8a8_logits_fixture.py)，不立即在SV里重写69算子网络，也不强制第一版具备DPI/Python在线调用。

| 阶段 | expected来源 | 必需防误用检查 |
|---|---|---|
| M2固定模型/sample0 | 已受哈希约束的fixture数值，reference adapter在accepted request确认后发布expected | collector重建的模型/程序/输入内容和配置必须与该fixture匹配；地址从accepted request得到。无法匹配时fail closed，不能按case名盲选golden |
| M3固定数值、随机地址/背压/恢复 | 同一fixture数值＋任务生命周期/总线协议oracle | 延迟不改变数学结果；故障输出不比较“完整成功结果”，仍检查生效写、错误和恢复。reload先使用同一合法镜像重载与拒绝case，不声称已覆盖第二种真实模型 |
| M4随机输入/扩展模型 | 在仿真前由现有Python reference计算不可变case bundle | bundle绑定image/manifest/input/output SHA、schema/math版本；运行时对accepted配置和输入快照做一致性验证，再使用其golden |

如果未来需运行时自适应生成任务，再评估在线reference bridge；这不阻塞首个闭环。新的任意模型必须具备合法image及独立golden，不能修改DUT输出来补expected。host模型/镜像校验与DUT硬件检查责任必须分开标记，不能宣称host拒绝的坏镜像已被RTL检测。

ABI2参考必须保留：ACC32检查、AFFINE非负M32/SSN signed M32、INT64/前缀overflow、signed RNE（tie-to-even）、ReLU顺序、A8饱和、SSN五组、RESADD最终只舍入一次、SiLU pre-LUT A8边界。已有scalar KAT和深度full69作为独立锚点，旧half-away/单DOT数学代码弃用。

## 5. 先做的环境自测

在耗时全网仿真前，先证明环境本身能发现错误：

1. AXIL写0x100/0x700/0x800等地址，检查item与monitor缓存无8-bit截断；AW/W任一先到、B stall及reset均能完成或按epoch取消，不死锁。
2. AXI slave响应64-bit burst；跨16拍/4KiB、尾拍、全/部分/零WSTRB、R/B stall均与byte memory和被动monitor一致。使用独立小型HDL master自测，不需要改变NPU RTL。
3. 不同object句柄、深拷贝、freeze后写入拒绝、snapshot切换、重复job ID和actual先到达均有测试。
4. 故意改expected的一个byte、错误输出地址、少/多一个W beat、错误IRQ/结果关系；必须被checker捕获并导致子运行非PASS。外层harness仅在指定checker/次数命中且无工具异常、超时、其它错误时判该负测通过；不得全局屏蔽UVM_ERROR。完整job负测后续实施，probe/AXIL局部负测不替代它们。
5. 固定seed复跑一致；失败能保留最小重现case/seed/事务时戳/源码哈希。随机化返回失败必须fatal，不得退回默认值继续算通过。

## 6. 实施包与依赖

| 实施包 | 交付 | 依赖 / 验收 |
|---|---|---|
| W0 | testplan v1.0、适配矩阵、43文件规划基线、D01/D02/D03确认、追溯和两级判定规则 | 用户已授权进入实施；历史输入哈希不改写为新仿真证据 |
| W1 | 独立filelist/runner、最小UVM能力probe、ABI2 interface/items、clock/reset、agent自测 | 使用已确认的XSim 2021.1；TP-ENV-01/02，无生产RTL改动 |
| W2 | 基于W1 agents增加collector与byte shadow、完整job scoreboard账本 | TP-CSR-01/02、START响应时序与深拷贝自测；D03已批准，恢复验证仍需独立用例 |
| W3 | portal/model/program装载序列、固定fixture reference adapter、真实DUT＋Macro模型top | TP-LOAD-01、TP-E2E-01/02、TP-COMP-01/02、TP-NUM-01；公开AXI闭环 |
| W4 | 连续任务/abort/drain/reload/error场景、coverage、随机seed矩阵 | M3必需case通过；实际命中取消点，账本收尾 |
| W5 | 当前快照全量RTL与core100回归、扩展UVM音频、统一证据索引 | M4标准；UVM100与core100分别记录，不混用历史通过 |

W0批准不自动授权生产加载器/watchdog/ASIC改造。W1～W5进入执行前按阶段报告；如果发现违反已批准约定的RTL问题，记录最小复现与影响范围，再有针对性修复，不以放宽checker代替修复。

## 7. 仿真工具和资源原则

使用用户已确认的XSim 2021.1，不擅自切换仿真器或安装环境。实施时记录实际UVM库版本/编译选项，先probe再跑任务；工具选择已确定不等于所需UVM能力已实测。若某项能力不可用，报告具体失败和影响，再评审替代入口；普通SV测试可保留作为诊断，但不得改名为UVM PASS。

新runner按case ID显式选择，默认短测；长音频回归需单独开启。每次唯一workdir，EDA默认单进程/受控线程，必要时低优先级；禁止clean旧UVM或语音测试目录。修改后的core用候选快照测，不在一个编译过程中混入另一个任务正在改的源。

本阶段不预设物理时序签核；仿真10ns只是时钟约定。scoreboard不检查内部state_q/固定N拍，必要性能监测单独配置并报告。固定模型case因流水级变化只能更新已解释的性能预算，不能屏蔽功能/协议错误。
