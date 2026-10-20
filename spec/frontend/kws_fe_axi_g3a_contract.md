# G3-A 前处理 AXI64 任务接口与恢复规则

日期：2026-10-03。本合同在 G2-E 本地整任务之上增加 PCM 读入和特征写回。冻结模型仍为 `hw_qat_e2e_w8a8/deploy_best.pth`，不修改原数值算子、NPU CSR 或原 AXI DMA。

## 模块边界与任务顺序

`kws_fe_axi_job` 管理任务预检查、AXI、PCM 拆包、特征打包及完成；`kws_fe_axi_top` 例化它、原 `kws_fe_local_top` 和五块同步 SRAM。

硬件顺序是：配置 → START → 地址/程序预检查 → 4000个AXI64读beat → 16000个PCM16装载 → 一次本地计算START → 101帧/505个算子退休 → 读取4040个特征字节 → 505个AXI64写beat → 最后一个匹配ID的成功B响应 → 对外成功DONE。

本模块是独立 AXI4 master，尚未加入 AXI-Lite CSR、IRQ、描述符DDR读取、NPU模型任务联动。五条128-bit描述符通过本地配置口写入。常量表保持固化，各算子仍拥有自己的算术实例，不宣称已经共享 NPU 乘法器或绑定 ASIC SRAM 宏。

## 配置与预检查

本地配置口沿用 G2-E：完整128-bit写入、index0～4、无WSTRB。top 另外保存每个槽位是否匹配 canonical 的5-bit镜像；任意合法索引写更新相应匹配位。这个镜像用于DMA前拒绝非法程序，本地sequencer仍在计算前完整检查程序，双重检查没有替代数值参考。

忙时和待确认DONE期间锁住配置；START优先于同拍配置。reset清除配置有效性，common flush保留配置。命令必须通过ready/valid握手；忙时START不接受、不排队。START时锁存地址、epoch和预检查条件，不能在运行中改变活跃输入来重定向任务。

预检查失败返回status3/detail01，且不得发出AR或AW：

- canonical五条全部匹配且已写入。
- descriptor_count=5、frame_count=101、multiplier=1233805362、shift=47。
- 输入/输出基地址非零、8字节对齐。
- PCM区间长度32000字节，特征区间长度4040字节；两区间不得重叠，相邻允许。
- 两个独占尾地址必须可由64bit表示；使用65bit加法检查，`base+length=2^64`也拒绝，沿用D05。

## AXI及字节布局

| 项目 | 规定 |
|---|---|
| 总线 | 地址64bit、数据64bit、ID1bit，所有发起ID=0 |
| 突发 | INCR、size=3，每突发1～16beat、不跨4KB |
| 属性 | lock=0、cache=3、prot=0、qos=0 |
| 在途 | 整个master最多一笔AXI事务，读/写不并行 |
| PCM | 每RDATA低到高4个little-endian PCM16；恰好4000beat/16000sample |
| 特征 | time-major，byte offset=`40*frame+band`；每8字节按低到高组成WDATA |
| 输出 | 4040字节=505个完整beat，正常WSTRB=FF；没有logits末拍零填充规则 |
| 本地RAM | complex各512×64两块、POWER257×64、Mel40×64、feature4040×8；PCM16 RAM在local top内 |

输出remaining计数10bit，可表示505；不得复用原分类DMA的8bit输出计数。AR/AW呈现后保持到握手；W数据/strb/last从寄存器呈现，受背压及取消影响时不得改变已呈现的payload。

PCM拆包时不继续接收下一Rbeat，只有该word的四个PCM握手完成后才推进。只有全部PCM装载完并且最后AR已由匹配RLAST关闭，才向本地core发令。

## 寄存边界与所有权

无背压最早时序如下；存储/计算/AXI服务等待会延长阶段，不是恒定任务延迟或STA结论。

| 事件 | 下游最早行为 |
|---|---|
| E0 START接受 | 锁存地址/epoch并计算65bit尾地址 |
| E1 CHECK | 比较固定配置、对齐、尾地址与区间 |
| E2 READ_PREP | 寄存本次burst长度 |
| E3 AR接受 | 开始持有该读事务 |
| 某R在R0接受 | 锁存64bit数据；R1～R4依次接受4个PCM16 |
| 最后PCM在P0接受 | P1最早接受core START；完整性计数已更新 |
| 本地成功DONE在C0接受 | C1最早发出特征SRAM请求，所有权转移给读回端 |
| 特征请求在F0接受 | 同步SRAM响应最早F1接受；一个字节一次请求/响应 |
| 第8个字节响应在L0接受 | L1最早接受AW（首beat）或W（已打开burst） |
| AW在A0接受 | A1最早接受首个W |
| 最后W在W0接受 | W1最早接受B；此后成功DONE/feature_valid才可发布 |

top 仅在本地core完成并回到IDLE后把feature SRAM交给transport读回。core的epoch必须匹配；成功时retired必须为505且本地feature_valid有效，否则不发AW。读回字节的SRAM地址/tag匹配后才能加入打包寄存器。

## 完成与取消

对外 `feature_valid_o` 表示DDR目标区间已经完整写回，而不是本地SRAM已经算完。成功DONE和它同时发布；DONE确认后继续保持，新的START、接受的配置写、reset或flush使其无效。DONE背压期间status/detail/address/epoch稳定，late abort不改变已经发布的结果。

这个新模块使用独立的 `abort_i` 引脚，取消范围包括PCM读入、本地计算和特征写回，直到终态结果发布前；同周期最后B与abort，若B无错误则返回取消。**这不是修改已有NPU CSR的D06晚abort拒绝规则**，未来接CSR时必须显式映射接受窗口，不能直接把两个不同接口等同。

- IDLE的abort不取消同周期新接受START。
- 已呈现AR/AW、PCM字或本地SRAM请求不撤回，继续等待接受并收尾。
- 正常读事务取消后，丢弃剩余输入并等待匹配的RLAST，不开启下一突发。
- 计算阶段取消通过原local top排空后完成，不伪造计算成功。
- AW一旦呈现必须握手；取消后已呈现W保持原值，其余尚未呈现的W使用零数据/零WSTRB填满该burst，随后等待B，不再发下一AW。
- 已接受的有效写不能回滚；失败/取消任务的DDR输出可能是部分新值，不能消费。
- 任意响应错误优先于同周期abort；已经锁存的首个错误不被后续错误替换。

## 错误码与异常持有

status：0成功、1取消、2响应/计算/本地存储错误、3预检查失败。该编码属于FE本地任务接口，不扩展或重定义原NPU CSR错误类。

| detail | 含义 | error_address |
|---|---|---|
| 01 | 预检查失败 | 0；调用者应核对命令配置 |
| 11 | 错RID | 当前期待的读beat地址 |
| 12 | RLAST提前或缺失 | 当前期待的读beat地址 |
| 13 | RRESP非OKAY | 当前期待的读beat地址 |
| 24 | 错BID | 当前写burst基地址 |
| 25 | BRESP非OKAY | 当前写burst基地址 |
| 30 | core错误/身份/成功退休条件不符 | 0 |
| 31 | 特征SRAM读错误或tag不符 | **本地特征字节偏移**，不是DDR地址 |
| FF | 控制器非法状态兜底 | 0；不属于本轮故障注入覆盖 |

R错误选择优先级为RID、RLAST、RRESP。同一已接受读beat若错误且有匹配RID的RLAST，可以立即关闭该错误事务；否则进入POISON_R：先发布一次错误结果，但保留busy/outstanding，直到匹配ID的RLAST到达。这里错误报告消费与总线排空是两个独立条件，两个条件都满足才允许下一START。

missing-RLAST：已收到AxLEN+1个beat仍未看到匹配RLAST时，不以计数代替终止标志。错误RID的RLAST也不是本事务结束。后续错误ID数据只丢弃，不推进/释放所有权、不覆盖首错。若正确ID的RLAST永不出现，仅common-domain reset/flush能恢复，没有硬件watchdog。

错BID进入POISON_B，先发布一次错误且保留AW所有权。错误ID的B不会释放事务；之后匹配ID的B只用于关闭失败事务，不升级为成功、不发下一AW。结果先确认或总线先关闭都必须支持，不重复发布完成。

common reset/flush必须同时作用于本模块、local core/SRAM和外部AXI响应域。不得仅清空控制器后允许旧R/B响应重现；已经提交的DDR写不回滚。若互连不能共同flush，应使用soft abort并等待有界服务假设下的排空。

## 验证映射

| ID | 需求 | 用例与检查 |
|---|---|---|
| FA-01 | DMA前拒绝非法命令 | 7类地址错误、4类固定参数错误、640个descriptor单比特破坏；AR/AW计数为0 |
| FA-02 | PCM拆包完整 | 每个已接受PCM地址/数值核对，core START前4000R和16000PCM守恒 |
| FA-03 | AXI突发 | 首地址靠近4KB末尾、非零高32bit地址、长度/next-address检查、相邻区间 |
| FA-04 | 实际数值链 | REAL=1完整101帧，检查全部505个Wbeat及4040字节存储模型读回 |
| FA-05 | 完成边界 | 每个完整任务最后B人为延迟，禁止提前DONE/feature_valid |
| FA-06 | 十阶段取消 | AR、R、PCM、core发令/等待、feature请求/响应、AW、W、B；mock core |
| FA-07 | 错误矩阵 | RRESP两类/earlyLAST、BRESP两类、core四类、feature error/tag各在AW前后；mock core |
| FA-08 | 异常所有权 | missingLAST、错RID、错BID，额外foreign响应+结果先确认+匹配响应恢复；首错稳定 |
| FA-09 | common恢复 | 三个正常活动阶段flush、poison读flush、打开的写事务reset，随后完整成功；mock core |
| FA-10 | 检查器反例 | mock特征服务故意翻转1bit、counts置零，要求Fatal且无PASS |

`kws_fe_axi_transport_tb`使用mock core与固定参考特征，只证明传输/生命周期；`kws_fe_axi_full_tb`例化真正FE全部RTL。二者共享受控响应模型与握手检查，但数值结论只引用后者。它们是standalone SV，不是新增UVM覆盖率、正式AXI VIP认证、分类准确率或STA签核。

本轮不穷举任意AXI乱序/多个outstanding/任意非法slave行为，不注入生产NPU，也不声称随机覆盖率闭合。外部合法服务必须最终接受已呈现请求并返回响应，soft abort才保证能够完成。
