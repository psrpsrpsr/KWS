# G3-B PCM 到 logits 联合 RTL 验证报告

日期：2026-10-03。节点完成：用户指定 checkpoint 已编译为独立 ABI2 镜像，并通过“真实定点前处理 RTL → AXI共享内存 → 真实NPU RTL → logits”的顺序执行回归。两个seed各连续执行两条PCM样本，全部逐字节匹配；两项仿真负例和最终证据审计通过。

本次没有重新训练、修改权重或改动生产RTL。结论是**数值与数据面已经接通**，不是已经完成统一AXI-Lite控制面或一键START硬件调度。

## 本节点做了什么

此前G3-A只覆盖PCM到外部INT8特征。本次新增选定模型的镜像准备、联合测试台、隔离回归及独立证据审计，把特征交给真正的NPU执行69条网络指令，并核对外部logits写回。

| 新文件 | 作用 |
|---|---|
| [prepare_kws_pcm_chain.py](../scripts/prepare_kws_pcm_chain.py) | 认证冻结checkpoint及源bundle，建立8样本无损投影，调用原编译器和packed verifier，生成独立镜像和PCM链路fixture |
| [kws_pcm_chain_tb.sv](../tb/v1/frontend/kws_pcm_chain_tb.sv) | FE AXI top、NPU AXI top、物理CIM功能模型、共享内存、模拟主机和被动检查 |
| [run_kws_pcm_chain.py](../scripts/run_kws_pcm_chain.py) | XSim2021.1版本门禁、独立worker、两个seed和两个负例、计数与源码保护 |
| [audit_kws_pcm_chain.py](../scripts/audit_kws_pcm_chain.py) | 重读日志、源码/fixture/历史哈希、样本来源、8项日志变异检查 |
| [G3-B接口和交接合同](../spec/frontend/kws_pcm_chain_g3b_contract.md) | 固定数据布局、成功交接条件、验证点对应关系及未覆盖边界 |

新镜像位于 [program目录](../build/kws-pcm-chain-assets-20261003-222250/program)，旧NPU镜像保持不动。当前报告和合同采用文档技能要求，把已验证事实、实现边界和下一步分开列明，不用旧证据替代新模型的验证。

## 模型身份和参考结果

固定checkpoint为 `hw_qat_e2e_w8a8/deploy_best.pth`，SHA256：

`815afd99d834c040abd3ab9bd28f92502f63da058a11bd01aa5f896927febca2`

此次新镜像SHA256：

`78a02af1a13027026c954f5e8995747556d338bffeb382cd7add83fe73edd643`

为避免混用旧模型，独立设置model_id=`0x4b574645`、program_id=`0x4b574669`。仍为W8A8 profile2、69条指令、1700参数记录、3072字节LUT；没有放宽编译器的容量、数值范围或来源检查。

源E2E golden包含20个样本和前处理捕获，而既有packed verifier要求8条网络样本。准备脚本建立无损的前8样本network-only视图，只调整命名和样本维度，记录每项源名称、索引及字节哈希，不修改源bundle或编译器/验证器。

软件packed reference完成 **8 ×（69个算子输出 + 12个LUT前中间点）=648** 个检查。这是软件镜像数值证据，与下述RTL仿真分开统计。

## 真实数据通路和主机边界

`PCM AXI读入 → 全部FE定点算子 → 4040字节特征AXI写回 → 等最后B → NPU AXI读同一内存 → 69条指令 → 16字节结果写回 → 等最后B和成功IRQ`。

共享内存中的特征只能由FE已接受的W beat写入。NPU RDATA来自这份实际内存；golden特征只做比较，不能替代FE输出。NPU模型、权重、参数、LUT和描述符全部通过真实AXI-Lite portal加载，模型发布后才COMMIT程序。两个任务之间不reset、不重新加载模型。

主机由testbench模拟：FE侧仍为已有任务/配置引脚，NPU侧是原AXI-Lite接口。因此本节点没有交付新的FE CSR、CPU驱动、可综合AXI仲裁器或统一START寄存器。FE算术仍在独立FE模块中，不声称已经与NPU共享乘法器等资源。

NPU的控制、NFU、后处理、存储访问和权重编程均为生产RTL；物理CIM边界使用原 `abi2_cim_macro_model` 功能模型，不是晶体管级/真实Macro时序仿真。

## 正常回归结果

XSim2021.1，seed1和seed7。每个进程连续执行源golden样本0、1：

- 样本0：`no/e14a99a5_nohash_0.wav`，label5。
- 样本1：`_silence_/101.wav`，label0。
- 原WAV的SHA256与源manifest记录一致。它们是一个关键词和一个silence样本，不是两种关键词；不是新增识别准确率评估。

| 检查项 | 每个完整任务 | 最终两个seed合计 |
|---|---:|---:|
| PCM样本 / AXI读beat | 16000 / 4000 | 64000 / 16000 |
| 前处理帧 / 指令退休 | 101 / 505 | 404 / 2020 |
| 特征逐字节比较 | 4040 | 16160 |
| NPU实际输入逐字节比较 | 4040 | 16160 |
| logits / 零填充字节比较 | 12 / 4 | 48 / 16 |
| NPU退休指令 | 69 | 276 |
| NPU指令分类 | CIM19、NFU50 | CIM76、NFU200 |
| barrier / swap | 44 / 20 | 176 / 80 |
| Macro发令 | 16667 | 66668 |

每次还核对CSR成功终态、job_id、error_code=0、IRQ确认、特征未被NPU修改、特征和输出前后保护区、两阶段总线所有权及最终pending=0。PCM/特征/输出都使用非零高32bit地址，并跨4KB边界拆burst。

两端最后一个B响应各定向等待32周期，禁止提前成功。AR/AW/W至少定向等待两拍，结合有界随机响应可用性；AR/AW/W payload在背压期间必须保持。

| seed | master | AR等待 | AW等待 | W等待 | R被反压 | 最后B等待 |
|---|---|---:|---:|---:|---:|---:|
| 1 | FE | 1155 | 143 | 2300 | 20457 | 64 |
| 1 | NPU | 143 | 8 | 9 | 22743 | 64 |
| 7 | FE | 1145 | 150 | 2284 | 20522 | 64 |
| 7 | NPU | 160 | 9 | 9 | 22731 | 64 |

这些是实际等待周期计数，不是覆盖率百分比。每个seed最后B的64周期来自两个任务各32周期。

| seed | 样本 | FE发令至特征检查周期 | FE发令至最终结果与CSR检查周期 |
|---|---|---:|---:|
| 1 | no | 8203838 | 10857456 |
| 1 | silence | 8203829 | 10857448 |
| 7 | no | 8203862 | 10857484 |
| 7 | silence | 8203828 | 10857447 |

计数包含对应主机检查开销和本测试台背压，不是纯算术吞吐，也不证明100MHz已通过STA。仿真10ns时钟不等于物理时序收敛。

## 检查器负例和迭代记录

两项独立负例均先实际完成第一条样本的FE计算，不跳过前处理：

1. 翻转共享内存中特征首字节，而不改golden；在NPU读入时准确触发 `NPU input differs from committed FE feature`。
2. 只翻转期望logits首字节，不改实际数据路径；输出真实值ec、期望被改成ed，准确触发 `network logits mismatch`。

两例各有且仅有一次指定Fatal，无成功标记。这是验证检查器有效性，不是硬件checksum；XSim Fatal仍可能exit0，runner不会据退出码0直接判通过。审计器另拒绝8种日志变异，包括零/错计数、重复任务或PASS、错误checkpoint、遗漏背压和附加Fatal。

中间记录全部保留，不计入最终通过数：

- [首次试跑](../build/kws-pcm-chain-20261003-223458/report.json)：检查预算发现两条任务需约2170万周期，主动停止，把TB保护上限从2000万调到3000万；不是发生了RTL超时，也未增加硬件watchdog。
- [背压命中不足](../build/kws-pcm-chain-20261003-224108/report.json)：两条数值结果通过，但NPU AR等待为0，完整验收拒绝。增加定向AR等待后重新运行，没有取消该门禁。
- [清理warning前的数值回归](../build/kws-pcm-chain-20261003-225344/report.json)：数值和两个负例通过，但独立审计发现4条TB展开warning，未作为最终闭合证据。显式连接trace输出、保存plusarg返回值，并让runner提前拦截warning后全量重跑。

最终版本编译、展开及正常仿真无warning/error/Fatal；负例只含预期Fatal。未以修改golden、屏蔽不匹配或放宽生产RTL约束来通过测试。

## 代码保护与复现

最终审计验证304个受保护文件前后哈希一致：原NPU RTL/AXI/UVM共283个文件，加FE目录21个文件；同时与G3-A历史记录交叉核对。旧 `build/w8a8_program/model_image.bin` 的原SHA256不变。没有修改既有UVM、重跑旧100条任务、提交或推送Git。

新增Python源码语法检查通过；原前处理部署合同单元测试4/4通过。功能验证技能落实为独立golden、非零计数、负例、完整日志及源码绑定；流水设计/调试技能落实为明确握手边界、最后B退休后交接和可解释的周期预算。

- [新镜像与参考来源](../build/kws-pcm-chain-assets-20261003-222250/report.json)
- [648项软件packed检查](../build/kws-pcm-chain-assets-20261003-222250/packed_verify.json)
- [最终回归报告](../build/kws-pcm-chain-20261003-230335/report.json)
- [seed1日志](../build/kws-pcm-chain-20261003-230335/seed_1/run.log)
- [seed7日志](../build/kws-pcm-chain-20261003-230335/seed_7/run.log)
- [交接负例](../build/kws-pcm-chain-20261003-230335/negative_handoff/negative.log)
- [logits负例](../build/kws-pcm-chain-20261003-230335/negative_logit/negative.log)
- [最终证据审计](../build/kws-pcm-chain-audit-20261003-231122/report.json)

```powershell
E:/miniconda/python.exe -B scripts/prepare_kws_pcm_chain.py
E:/miniconda/python.exe -B scripts/run_kws_pcm_chain.py --fixture build/kws-pcm-chain-assets-20261003-222250 --seeds 1 7 --negative
E:/miniconda/python.exe -B scripts/audit_kws_pcm_chain.py --report build/kws-pcm-chain-20261003-230335/report.json
E:/miniconda/python.exe -B -m unittest tools.test_kws_fe_deployment -v
```

准备和仿真脚本每次创建新目录。重跑时使用该次打印的fixture/report路径，不混用不同版本源码产生的证据。fixture准备读取原训练目录，不对其写入。

## 下一节点

优先补齐FE的AXI-Lite控制面及统一任务调度，让调用方能以完整任务接口提交PCM地址、特征工作区和结果地址。保持NPU现有CSR语义，明确跨阶段abort、错误结果、missing-RLAST持有和IRQ归属，再做相应回归。

当前这套联合测试可以作为以后统一wrapper的数据面参考。尚未覆盖统一控制面竞争、跨阶段取消、并发主机访问、CPU缓存一致性，也不是UVM新增通过证据、STA/PPA或ASIC集成完成声明。

