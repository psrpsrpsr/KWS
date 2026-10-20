# FE AXI-Lite 控制接口合同

日期：2026-10-12。阶段G3-C。适用 `kws_fe_csr` 和 `kws_fe_axil_top`。前处理现在通过AXI-Lite配置并启动，不再要求软件驱动本地descriptor/job引脚。该顶层仍独立于NPU：两者各有AXI-Lite与AXI64接口，统一总线译码、硬件自动调度及跨阶段取消留待下一节点。

## 固定计算配置

`kws_fe_axil_top` 复用原 `abi2_axil_adapter`、`kws_fe_axi_top` 和全部前处理数值RTL。单时钟、低有效异步reset；flush必须同时覆盖控制面、FE和外部AXI响应域。没有硬件watchdog或checksum。

复位或common flush后，CSR端依次向原FE写入五条canonical descriptor。每条必须valid && ready接受；第五条之后增加一个检查边沿，接收注册化cfg_error。初始化错误锁存，拒绝START，直到reset/flush。没有软件可写的descriptor/M/S接口，避免在冻结profile下引入不受支持的组合；五条描述符可只读检查。

固定profile：101帧，PCM16共16000样本/32000字节，INT8特征4040字节，M=1233805362，S=47，绑定model_id=`0x4b574645`。对应checkpoint仍为 `hw_qat_e2e_w8a8/deploy_best.pth`，SHA256 `815afd99d834c040abd3ab9bd28f92502f63da058a11bd01aa5f896927febca2`。这里只读显示绑定ID，不在硬件中检查NPU装载的模型身份；未来统一调度器须校验两者兼容。

## 寄存器表

地址为本FE从端的12bit字节地址，保留 `0x900` 窗口以避免与既有NPU `0x000～0x850` 冲突。尚无共享AXI-Lite地址译码器，不能把本FE从端直接当作原NPU的新增寄存器。

所有访问4字节对齐。未映射、未对齐、写只读地址返回SLVERR，无副作用。AXI PROT沿用现有adapter：安全权限由SoC防火墙负责。

| 地址 | 名称 | 属性 | 含义 |
|---|---|---|---|
| 0x900 | VERSION | RO | 0x00010000 |
| 0x904 | CONTROL | WO | bit0 START，bit1 ABORT，bit2 CLEAR_RESULT；读回0 |
| 0x908 | STATUS | RO | 位定义见下表 |
| 0x90c | RESULT_STATUS | RO | bits1:0原FE状态；bits15:8原FE detail |
| 0x910 | IRQ_ENABLE | RW | bit0使能，reset为0 |
| 0x914 | IRQ_STATUS | W1C | bit0待处理事件；不受IRQ_ENABLE影响 |
| 0x918 / 0x91c | PCM_ADDR_LO / HI | RW | 64bit输入地址 |
| 0x920 / 0x924 | FEATURE_ADDR_LO / HI | RW | 64bit特征写回地址 |
| 0x928 | EPOCH | RW | bits15:0，提交任务标识 |
| 0x92c | RESULT_EPOCH | RO | 完成结果对应的epoch |
| 0x930 / 0x934 | ERROR_ADDR_LO / HI | RO | 原FE首错地址 |
| 0x938 / 0x93c | MULTIPLIER / SHIFT | RO | 1233805362 / 47 |
| 0x940 | FRAME_COUNT | RO | 101 |
| 0x944 / 0x948 | PCM_BYTES / FEATURE_BYTES | RO | 32000 / 4040 |
| 0x94c | DESCRIPTOR_COUNT | RO | 5 |
| 0x950 | MODEL_ID | RO | 0x4b574645 |
| 0x980～0x9cc | DESCRIPTOR_ROM | RO | 5 × 128bit，低32bit在低地址 |

STATUS位定义：

| bit | 含义 |
|---|---|
| 0 | BUSY：初始化、待发job、进行中的job或FE仍busy |
| 1 | DONE：有锁存结果，包括失败/取消 |
| 2 | ERROR：锁存FE status为2或3 |
| 3 | ABORTED：锁存FE status为1 |
| 4 | FEATURE_VALID：有success结果、FE外部feature_valid且已不busy |
| 5 | POISONED：FE仍持有异常AXI事务 |
| 6 | AXI_OUTSTANDING：FE仍有AXI事务 |
| 7 | INIT_ERROR：descriptor初始化错误锁存 |
| 8 | INIT_DONE：固定描述符初始化完成且无错误 |
| 9 | READY：允许接受START |
| 10 | CANCEL_PENDING：当前任务已接受取消请求 |
| 31:11 | 保留，读0 |

FE结果状态沿用原定义：0成功、1取消、2运行/AXI错误、3预检查拒绝。detail与首错地址不重新编码。常见终态：空闲READY=`0x300`，成功=`0x112`，取消=`0x10a`，已排空错误=`0x106`，missing-RLAST持有错误=`0x167`。

## 写使能与锁定规则

地址寄存器支持逐字节WSTRB合并；EPOCH仅允许低16bit，IRQ寄存器仅允许bit0。实际被WSTRB选中的保留位写1返回SLVERR，不能部分更新后再报错。

已映射可写寄存器的WSTRB=0一律为无副作用OKAY，包括busy时的地址写和CONTROL中的START/ABORT/CLEAR。写只读或非法地址即使WSTRB=0仍为SLVERR。

CONTROL只允许有效写入值0、1、2、4。0为no-op，多个命令同时置位或其他位非零均拒绝。命令位未被WSTRB选中时不生效。

PCM/FEATURE/EPOCH的非零WSTRB写入在BUSY、DONE或IRQ_PENDING任一为1时被锁定。必须清结果并确认IRQ后才能准备下一任务，防止旧feature_valid被误解为新地址的数据。IRQ_ENABLE及IRQ_STATUS可在任务运行时访问。

## 提交和取消的边沿

| 边沿 | 行为 |
|---|---|
| N：中性CSR请求valid && ready，合法START | 锁存完整PCM/FEATURE地址和epoch，置active/pending，产生注册化响应 |
| N之后 | FE job_valid保持，payload保持；AXI-Lite写响应可先于计算完成 |
| K：FE job_valid && job_ready | 清pending，FE开始自己的预检查和DMA |
| 任意执行边沿：合法ABORT请求被接受 | 当拍组合送达FE，同时锁存cancel；取消保持至终态 |
| T：FE done_valid && done_ready | 原子锁存status/detail/error_address/epoch；置DONE与IRQ_PENDING，清active/cancel |
| T之后 | 原FE若仍POISONED/BUSY，则CSR仍BUSY，即使终态已锁存 |
| 真实AXI所有权释放后 | 可清结果、确认IRQ，重新进入READY |

START要求初始化成功、job_ready有效，且没有BUSY、DONE或IRQ_PENDING；否则返回SLVERR，不排队、不覆盖旧任务。START接受时锁存参数，后来FE job_ready暂时撤销不会改变VALID或payload。一次只允许一个任务。

地址非零、8字节对齐、65bit独占尾界和PCM/特征不重叠由原FE异步预检查。地址值不合法时，START写本身可OKAY，但任务以status3/detail1结束并产生IRQ，不能发AR/AW。不要把写响应OKAY当作任务执行成功。

ABORT只允许已接受且尚未发布终态的任务。FE已done_valid、已poison或没有active任务时返回SLVERR，不撤回结果。取消与最后AXI响应同拍时，取消信号不会额外晚一拍；同拍协议错误仍按原FE首错规则优先于取消。取消已接受不保证立刻idle，呈现中的AR/AW/W和已打开的AXI事务仍须按原规则处理。

## 结果与IRQ

DONE和结果payload保持到CLEAR_RESULT。CLEAR_RESULT仅在BUSY=0时接受；它清结果和对外FEATURE_VALID，但不确认IRQ。IRQ_STATUS bit0写1仅确认IRQ，不清结果、不释放AXI所有权。

完成事件与IRQ W1C同拍时，完成置位优先，不丢新事件。IRQ_ENABLE仅控制输出电平，不能擦除pending。禁用后再使能可重新看见尚未确认的IRQ。

结果握手只对当前active任务开放。已有结果期间不接受第二个结果，不以重复/迟到终态覆盖首错。CSR不独立诊断虚构的FE结果；FE内部的epoch、退休数和feature_valid检查保持原实现。

## missing-RLAST 与恢复

原FE收到预期最后beat但未见正确ID的RLAST时，可以先报告错误，CSR随即锁存DONE/ERROR并产生IRQ；此时BUSY、POISONED、OUTSTANDING仍可为1。IRQ W1C允许，但START、地址修改、CLEAR_RESULT、再次ABORT均拒绝。

错误ID的RLAST不能结束本事务，也不能覆盖首错。正确ID的终止RLAST到达后，FE才释放所有权；排空不会再次生成IRQ，不把原失败升级为成功。若正确终止响应永不到达，只能common reset/flush恢复；无硬件watchdog。BID相关所有权仍沿用G3-A的原FE规则。

Common flush必须取消同一域内旧R/B响应，不能只清CSR后让旧响应重现。flush清未完成任务、结果、IRQ pending及中性/AXI-Lite响应，保留地址、epoch和IRQ_ENABLE，并重新执行五条配置初始化。reset另将这些配置清零。已提交的外部内存写不会回滚。

## 软件调用顺序

1. 等STATUS.READY=1，确认固定profile与欲运行的NPU镜像兼容。
2. 写PCM地址、特征地址和epoch；按需要使能IRQ。
3. 写CONTROL.START，等待IRQ或轮询DONE。读取结果状态及RESULT_EPOCH。
4. 必须同时确认成功、FEATURE_VALID=1、BUSY=0且无OUTSTANDING/POISONED，才能让NPU读取特征。
5. 如需保留软件可查询的特征有效状态，可将结果/IRQ确认延后至NPU取走特征后；下一FE任务前必须CLEAR_RESULT和IRQ W1C。
6. 真实SoC中另按互连/缓存一致性规则执行内存屏障或缓存维护。

## 验证追踪

| ID | 需求 | 测试与检查 |
|---|---|---|
| FC01 | canonical初始化与注册化cfg_error | CSR mock endpoint检查5条配置、初始化停顿、错误和reset/flush再初始化 |
| FC02 | 地址译码、WSTRB、保留位、只读写拒绝 | CSR测试覆盖16种WSTRB及非法/未对齐地址 |
| FC03 | START原子快照及busy锁 | CSR mock延迟job握手；完整链路busy重START/改址拒绝 |
| FC04 | 取消保持、终态后取消拒绝 | CSR pending-job取消；真实transport取消AR、同拍错误+取消 |
| FC05 | DONE/IRQ分离与W1C竞争 | CSR精确同拍测试，完整链路掩码/重使能/分别确认 |
| FC06 | 首错及poison持有 | 真实missing-RLAST、foreign LAST、匹配LAST排空，重复终态mock拒收 |
| FC07 | 无效地址不DMA | 真实transport零地址、未对齐、重叠、64bit尾界溢出 |
| FC08 | common flush/reset | 真实AR前及AR后flush；CSR配置保留与reset清零 |
| FC09 | 软件接口下完整数值链路 | 两个seed各两条PCM，FE和NPU均通过AXI-Lite控制；独立特征/logits比较 |
| FC10 | 检查器有效与代码保护 | 坏寄存器期望、交接数据/输出期望负例；源码/fixture/旧304文件哈希审计 |

CSR mock测试不代表FE数值通过；真实transport早退测试不执行完整FFT；完整链路使用原物理CIM行为模型。上述均为standalone SV，不新增既有UVM覆盖结论，也不证明综合、STA或PPA。统一调度器还须处理NPU忙、跨阶段取消、IRQ归属及共享控制入口的原子锁定。

证据门禁区分实际编译源码/fixture一致性与历史工作区保护。未参与本次编译的UVM文件发生并行修改时，可以独立记录功能检查结果，但整体保护结论仍为失败，必须保留漂移路径与哈希；不能覆盖旧baseline、回滚他人工作或将总验收标为PASS。当前执行结果见 [G3-C报告](../../output/kws_fe_control_g3c_report_20261012.md)。

