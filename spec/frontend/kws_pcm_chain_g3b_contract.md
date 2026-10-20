# PCM 前处理与 NPU 顺序执行合同

日期：2026-10-03。阶段：G3-B。本文定义主机顺序提交的 PCM 到 logits 集成测试边界，不定义新的硬件 CSR ABI，也不声称已有一键启动的统一加速器。

这里的主机由testbench模拟：FE侧仍驱动既有任务/配置引脚，NPU侧驱动真实AXI-Lite。因此它证明数值与数据面可衔接，不代表已经交付可供CPU调用的完整FE驱动或统一寄存器接口。

## 模型和数据身份

固定使用训练目录 `checkpoints/hw_qat_e2e_w8a8/deploy_best.pth`，SHA256 为 `815afd99d834c040abd3ab9bd28f92502f63da058a11bd01aa5f896927febca2`。对应源为 `artifacts/bcresnet_e2e_w8a8_v1/{network,golden,frontend}`，输入 scale 为 0.1087835505604744。

不能复用旧 NPU 镜像的权重或统计结果来替代此 checkpoint 的验证。为其编译独立镜像，model_id 取 `0x4b574645`，program_id 取 `0x4b574669`；这两个标识用于隔离本阶段 fixture，不变更旧镜像的身份。保持 numeric_profile=2、69 descriptors、1700 parameter records、3072 LUT bytes。完整物理权重和参数 bank 通过既有模型加载窗口写入，模型发布后才 COMMIT 程序。

原始 E2E golden 有20条样本和前处理捕获；既有 packed verifier 要求8条网络样本及旧命名格式。因此建立显式、无损的 network-only prefix-8 投影：只选择样本0至7、移除张量名前缀 `network.`，保持每个 INT8 字节不变。投影记录源名称、样本索引、源 manifest 和选中字节的哈希。不修改原始 bundle，不放宽编译器或验证器的检查。

packed reference 的8条样本每条检查69个算子输出及12个 LUT 前值，共648个检查点。RTL 闭环选择原始 golden 样本0和1，分别使用其 PCM16、冻结整数前处理生成且对源 golden 核验的特征，以及源网络 logits。样本0是`no/e14a99a5_nohash_0.wav`，样本1是`_silence_/101.wav`；即一个关键词样本和一个silence样本，不是两种不同关键词，也不是新增准确率评估集。

## 数据接口

`PCM memory → FE AXI64 master → FE 全部定点算子 → feature memory → NPU AXI64 master → 69条网络指令 → logits memory`。

- PCM：16000个有符号16bit样本，little-endian，共32000字节、4000个64bit beat。
- 特征：INT8 `[1,1,40,101]`，外部采用 time-major 顺序 `byte_index=40*time+band`，4040字节、505个完整 beat，WSTRB=FF。
- NPU 输出：12个INT8 logits和4个零填充字节，共16字节、2个 beat。
- 两端 AXI master 均使用 ID=0，最多16 beat、不跨4KB、各自单 outstanding；本阶段主机不允许两端任务重叠。
- 测试地址非零、8字节对齐、高32bit非零，并让PCM、特征和结果各自跨4KB边界。三个区域互不重叠，特征和结果前后有16字节保护区。

共享内存模型是验证代码，不是可综合互连/DDR模型。NPU 的 RDATA 仅从该内存的实际内容取出。期望特征和期望 logits 只能参与比较，不能注入计算路径；除显式负测试外，特征只允许由 FE 的已接受 W beat 写入。

## 交接的时序和生命周期

| 边界 | 允许的行为 | 不允许的行为 |
|---|---|---|
| FE job 接受 | 锁定PCM地址、特征地址和epoch，读取PCM | 启动NPU |
| FE本地505条描述符执行结束 | 打包并写出特征 | 把本地完成当作外部完成 |
| FE最后一个匹配ID且OKAY的B被接受 | FE可发布成功DONE和feature_valid | 在B之前发布成功 |
| 主机看到成功DONE | 核验status、epoch、feature_valid，再确认DONE | 错误/abort/poison结果后启动NPU |
| FE busy及outstanding均清零 | 把同一特征地址写入NPU CSR，写START | 仍有FE事务时切换内存服务对象 |
| NPU计算完成 | 等待logits写回和最终B | 仅凭core完成就认为外部结果有效 |
| NPU成功IRQ和终态 | 读状态、检查输出、清状态并确认IRQ | 未确认旧完成就复用下一任务 |

TB 在下降沿驱动主机控制，以上升沿 valid && ready 记接受；共享内存响应保持到握手。特征提交边界由 FE 最后B退休和DONE共同证明，NPU输出边界由最终B和CSR成功IRQ共同证明，不以固定延迟猜测。

主机软件在真实系统中还需遵循所用互连、缓存一致性和内存屏障要求；本阶段没有模拟CPU缓存，也不据此声明软件一致性集成已完成。

FE错误恢复仍遵循 [G3-A合同](kws_fe_axi_g3a_contract.md)，尤其错误结果已确认不代表missing-RLAST或错ID持有已排空。此阶段不增加硬件watchdog，不修改NPU现有晚abort拒绝和首错锁存规则。

## 验收和证据边界

两个背压seed各自连续执行两条不同PCM，不在两个任务间reset或重新加载模型。每次核对4040个特征字节、NPU实际接受的4040个输入字节、12个logits和4个零字节，检查保护区及特征未被NPU修改。

每个NPU任务的真实completion必须为success，retired=69、CIM=19、NFU=50、barriers=44、swaps=20，物理Macro发令16667次。两端最后B定向等待32个周期，其他请求/响应使用有界背压。要求AR/AW/W/R背压有非零命中，最后无在途请求或未消费R/B。

物理CIM边界使用既有 `abi2_cim_macro_model` 功能模型；其前面的NPU控制、权重编程、NFU和后处理是原RTL。FE所有算子和本地SRAM是真实RTL，不使用预计算特征替代。

负例分别翻转真实共享内存交接的首字节，以及只翻转期望logits首字节；必须各自触发指定检查器且不能出现成功标记。这是检查器有效性测试，不是硬件校验和机制。FE错误/abort如何映射为统一任务结果、两阶段边界的取消竞争，以及并发主机访问，仍属于后续统一控制面的验证范围；不把G3-A单模块异常证据等同于这些跨模块场景已覆盖。

本阶段不是UVM测试，不改变旧UVM覆盖状态；不是STA、PPA、ASIC SRAM映射或新分类准确率证据。仍需后续设计统一控制面及硬件调度/互连所有权，并把相应生命周期验证迁入UVM。

## 验证点对应实现

| 验证点 | 实现和检查位置 |
|---|---|
| checkpoint与三份源bundle一致，投影无损，新镜像不混用旧权重 | `scripts/prepare_kws_pcm_chain.py`及其源/生成物哈希 |
| 新镜像8条样本的648个数值检查点 | 原`verify_kws_w8a8_program.verify_program`，软件packed reference，不是RTL |
| 模型portal加载与程序发布次序 | `kws_pcm_chain_tb.host`，通过真实AXI-Lite adapter/CSR |
| 特征来自实际FE写回，NPU实际读入值一致 | `memory_and_observers`中的W和R握手检查 |
| 最终logits和零填充、69条完成统计 | W握手比较、core completion被动观察、CSR终态读取 |
| 4KB边界、高地址、保护区和重复任务 | 两条连续语音的host任务及地址几何检查 |
| 最后B延迟、AR/AW/W保持、有界背压 | 共享内存模型和两端非零stall计数 |
| 检查器可检出交接数据或期望结果损坏 | `CORRUPT_HANDOFF`、`CORRUPT_LOGIT`独立仿真 |
| 不接受零计数、重复结果或伪成功 | `scripts/audit_kws_pcm_chain.py`及其8项日志变异自测 |
| 不影响既有RTL/UVM | runner前后hash和审计对G3-A历史记录的交叉检查 |

