# G3-A 前处理 AXI 接入进展与验证报告

日期：2026-10-03。**节点完成：FE AXI读入、真实定点前处理和特征写回已通过两个种子的整链路回归，最终证据审计通过。** 四个正常仿真运行（transport/full各两个seed）通过，两个检查器负例按预期失败；编译、展开和正常运行无warning/error/Fatal。

本节点在G2-E本地前处理之上增加独立AXI64 master：一次任务从外部读取32,000字节PCM，执行101帧定点前处理，再写回4,040字节INT8特征。成功完成以最后一个匹配ID且BRESP=OKAY的B响应为边界，不再只以本地计算结束为准。

仍使用 `hw_qat_e2e_w8a8/deploy_best.pth`，SHA256 `815afd99d834c040abd3ab9bd28f92502f63da058a11bd01aa5f896927febca2`。本次不训练、不更换模型、不重新测识别率。

## 新增设计

| 文件 | 作用 |
|---|---|
| [kws_fe_axi_job.sv](../rtl/v1/frontend/kws_fe_axi_job.sv) | 预检查、4000个PCM读beat、PCM16拆包、本地任务控制、505个特征写beat、B收尾和异常持有 |
| [kws_fe_axi_top.sv](../rtl/v1/frontend/kws_fe_axi_top.sv) | AXI控制器、原本地FE、五块同步SRAM、DMA前canonical镜像检查 |
| [kws_fe_axi_tb.sv](../tb/v1/frontend/kws_fe_axi_tb.sv) | 快速mock transport与真实全部算子两套顶层测试 |
| [run_kws_fe_axi.py](../scripts/run_kws_fe_axi.py) | XSim版本、源码/fixture哈希、计数、负例及原代码保护 |
| [audit_kws_fe_axi.py](../scripts/audit_kws_fe_axi.py) | 两套测试×两个seed的独立证据与历史源码审计 |

实际路径：`AXI R → 每拍4个PCM16 → 本地FE全部算子 → 4040×8特征SRAM → 每拍8个INT8 → AXI W → 最后B → 成功DONE`。

没有修改或直接参数化原 `abi2_axi_dma`：它的输出计数只有8bit，原功能又要求分类输出末拍高32bit零填充，均不能直接用于505个完整特征beat。新控制器使用10bit输出remaining，并取消不属于特征数据的logits填充约束；原NPU DMA保持不动。

流水设计技能落实为地址尾界预计算/预检查分拍、PCM字寄存后顺序拆包、同步SRAM响应后打包、已呈现W寄存保持，以及B响应退休后发布结果。原算子的数值位宽、LUT、舍入点均未变。没有以MCP/false path放宽约束，也没有新增综合/STA/PPA结论。

## 关键规则

完整接口和逐边沿说明见 [G3-A spec](../spec/frontend/kws_fe_axi_g3a_contract.md)。本次确定的实现规则如下：

- 地址64bit、数据64bit、ID1bit且发起ID=0，单outstanding，突发最多16beat且不跨4KB。
- 五条canonical描述符、固定几何/M/S、非零/8字节对齐、65bit尾界和输入输出不重叠均在任何AR/AW之前检查。相邻区间允许，独占尾地址达到2^64仍拒绝。
- 全部16,000个PCM装载结束且读事务关闭后，才发本地计算START；成功core响应必须epoch一致、retired=505、feature_valid有效。
- 特征time-major布局不变，每8字节紧凑打包。4,040字节恰好505个完整beat，正常WSTRB=FF。
- 外部feature_valid表示写回完成，不能把本地SRAM算完误当作外部任务成功。
- 取消不撤回已经呈现的AR/AW/W。AW打开后填满剩余burst，尚未呈现的取消填充beat使用WSTRB=0，等待B后停止。
- 错RID/RLAST/RRESP/BID/BRESP或本地错误优先于同时abort，首错保持。错误ID的LAST/B不能关闭本任务。
- missing-RLAST和错BID可以先发布一次错误，但busy/outstanding继续保持；结果确认和正确ID终止响应都到齐才能重启。没有正确终止响应时，只能common-domain reset/flush恢复；不新增硬件watchdog。

新的FE模块当前是独立任务引脚接口，abort覆盖特征写回直到结果发布。**没有改变原NPU CSR的晚abort拒绝规则**；以后接AXI-Lite控制面需要显式定义这两个接口的映射。

## 快速传输验证

`kws_fe_axi_transport_tb`使用mock计算核和参考特征服务，验证DMA/拆包/打包/生命周期，不据此声称数值计算通过。XSim2021.1，seed1和7均已通过。

每个seed实际执行：

| 项目 | 数量或范围 |
|---|---|
| 完整传输成功任务 | 2，每次4000读beat、16000PCM、505写beat、4040字节检查 |
| 预检查拒绝 | 7种地址错误、1种preflight不通过 |
| soft abort | 10阶段：AR/R/PCM/core发令与等待/feature请求与响应/AW/W/B |
| 正常错误矩阵 | 13例：RRESP两种+earlyLAST；BRESP两种；core四种；feature error/tag各在AW前后 |
| 异常持有与恢复 | missingLAST、错RID、错BID，共3例；补foreign响应、确认错误、再补匹配响应 |
| common flush | R、feature请求、B三个正常阶段，及poison读，共4例 |
| common reset | 已打开W事务时1例，之后完整成功恢复 |
| 检查结果数 | 36；flush/reset取消的旧任务不伪造DONE、不计作成功 |
| 最后B延迟 | 两个完整任务均延迟，禁止提前成功 |

这批测试包含错误与abort同拍、busy START/配置锁定、DONE背压/late abort、AR/AW/W/PCM payload稳定、4KB边界、相邻区间、所有权和请求响应守恒。

观察到的背压周期：

| seed | AR | AW | W | R被拆包反压 |
|---|---:|---:|---:|---:|
| 1 | 1443 | 20 | 371 | 349266 |
| 7 | 1505 | 38 | 410 | 349264 |

数字是实际握手等待命中，不是功能覆盖率百分比。响应模型提供有界随机可用性和定向延迟，不将合法无限等待误判成硬件死锁。

## 真实前处理整链路

`kws_fe_axi_full_tb`例化新的AXI top、原FE全部数值RTL和同步SRAM。输入来自既有fixture中两条真实语音wave8、wave9，不使用mock FFT/Mel/log或预先生成特征来代替计算。

两个seed均通过以下验收，每个seed的实际计数为：

- 两次完整任务，每次101帧；全部16,000个PCM拆包值和地址检查。
- 每次505个Wbeat逐字节与冻结tensor前处理独立生成的期望比较，并核对写入响应模型后的全部4,040字节。
- 一个任务使用靠近4KB末尾的基地址；另一个使用非零高32bit地址，检查不存在截断。
- 640个descriptor单比特破坏、4种固定参数错误和7种地址错误均在发起DMA前拒绝。
- AR阻塞时取消、missing-RLAST持有并恢复，之后执行完整真实计算。
- 每个任务最后B延迟，不能提前DONE；最终无在途R/B或本地未消费结果。

两个seed合计 **4个真实完整任务、404帧、16,160字节输出比对**；是两条不同真实语音各重复两个seed，不是四条不同语音，也不是分类准确率。每seed两条任务在同一个仿真进程连续完成，不能把两个进程相加说成四任务无reset连续运行。

每seed完整结果检查655次（含拒绝和取消/错误恢复），最终pending=0。真实top实际背压计数如下：

| seed | AR | AW | W | R被拆包反压 | 最后B延迟任务 |
|---|---:|---:|---:|---:|---:|
| 1 | 145 | 23 | 314 | 20696 | 2 |
| 7 | 140 | 26 | 280 | 20573 | 2 |

这里的“写回后检查”是读测试台AXI响应存储模型，不是另发AXI读事务验证外部DDR器件。中间POWER/Mel/log逐值检查沿用G2-C～E，本轮整链路重点是最终特征和总线事务。

## 检查器与代码保护

两个独立负例均被精确拒绝且无PASS：一例让mock特征响应的首字节翻转1bit，触发 `AXI feature oracle mismatch`；另一例清零fixture计数，触发 `invalid AXI counts`。模拟器Fatal可能退出码为0，runner检查日志和完整非零计数，不把退出码0直接当通过。

原NPU RTL、AXI wrapper及UVM共283个文件前后哈希一致；旧FE数值与本地整任务源码也通过G2-A～E历史哈希核对。原UVM不修改、不重跑，本次不提交/推送Git。Python部署合同测试4/4通过。

功能验证技能要求的“计划、mock结果、真实数值结果和未覆盖项”在本报告中分别记录；仓库文档继续保存在既有spec/output目录，没有新增云端Page。

## 证据与复现

- [冻结fixture与来源哈希](../build/kws-fe-job-fixture-20260926-004157/report.json)
- [快速传输两个seed及两个负例](../build/kws-fe-axi-20261003-215429/report.json)
- [真实全部算子两个seed](../build/kws-fe-axi-20261003-215540/report.json)
- [真实seed1日志](../build/kws-fe-axi-20261003-215540/full_1.log)
- [真实seed7日志](../build/kws-fe-axi-20261003-215540/full_7.log)
- [最终源码 fixture 日志与历史保护审计](../build/kws-fe-axi-audit-20261003-220525/report.json)
- [此前G2-E本地任务报告](kws_fe_g2e_local_job_report_20260926.md)

```powershell
E:/miniconda/python.exe -B scripts/run_kws_fe_axi.py --fixture build/kws-fe-job-fixture-20260926-004157 --seeds 1 7 --audit
E:/miniconda/python.exe -B scripts/audit_kws_fe_axi.py --reports build/kws-fe-axi-20261003-215429/report.json build/kws-fe-axi-20261003-215540/report.json
E:/miniconda/python.exe -B -m unittest tools.test_kws_fe_deployment -v
```

重跑会创建新的build目录，审计参数应使用新报告路径。脚本记录工具版本、命令、seed、源码/fixture/protected哈希、日志、退出码、超时和精确计数。

## 边界与下一节点

本节点只完成独立FE的AXI数据通路，不等于完整SoC或PCM分类闭环。尚未实现FE AXI-Lite CSR/IRQ、从DDR读取FE描述符、FE与NPU之间的master仲裁/任务联动、新增FE UVM环境，以及STA/PPA签核。

异常矩阵是有针对性的初步验证，不是正式AXI VIP认证或随机覆盖率闭合；未穷举多outstanding/乱序、全部非法slave行为、所有错误组合和所有poison结果确认顺序。当前master本来就不支持多outstanding。

下一步应把这份已验证的外存INT8特征接入冻结checkpoint对应的NPU任务，完成PCM到logits的端到端比对，同时明确控制寄存器和两阶段任务的完成/取消边界。模型训练不在后续工作范围内。
