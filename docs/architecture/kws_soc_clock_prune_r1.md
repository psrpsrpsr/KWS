# V3 SoC SYS I2S 与 PER 根门控架构

日期：2026-11-17。合并在当前生产 V3 上添加参考 SoC V4 的时钟、裁剪和 JTAG 增量。模型 VB31/VP31、N32/M4/R18/ACC24、ABI2 和 STR1 1.1 保持。最终仲裁修复及六组真实 CPU 验收见[整机版本记录](../versioning/versions/kws-v3-soc-merge-fullsoc-r1-20261117.md)；[11月16日初版记录](../versioning/versions/kws-v3-soc-merge-r1-20261116.md)保留当时状态。

## 生产路径与时钟

NPU 使用根 `rtl/kws/`，SoC 使用 `soc/pulp_npu_v2/rtl/`；当前 adapter 仍在该 SoC 的 `pulpissimo/working_dir/npu_v1/rtl/v1/abi2_axi/`。这些目录中的版本后缀不表示硬件产品身份。

完整 `pulpissimo` 默认 `I2S_USE_SOC_CLK=1`、`PER_CLK_GATING_ENABLE=1`。I2S 的叶门时钟根选 SYS，内部 BCLK/WS 使用原有分频器，`BCLK=f_SYS/[2*(DIV+1)]`。该选择为构建参数，无运行时热切换寄存器。若选回 PER-I2S，完整顶层禁用 PER 根睡眠。

SYS、L2、FE、NPU、结果 writer、批量 IRQ 计时器持续运行。原始 PER/FLL 源持续运行，根 ICG 只关闭 PER 下游分配树。CPU 的 WFI 与 PER 根门控独立。

SYS 12.288MHz、DIV=5、每帧64个BCLK时得到16kHz立体声采样。其他 SYS 频率必须重算 DIV，无法整除目标频率时不能声称精确16kHz。timeout=1228800 也是 SYS 周期，只有12.288MHz时约100ms。正常会话内固定SYS；变更频率先STOP/排空/归还，空闲重配后开新会话。

## 根门控与访问退休

`soc_per_root_gate` 运行于 SYS 和原始 PER，OPENING/OPEN/CLOSING/CLOSED 四态握手。关闭前在原始 PER 保持四拍以排空叶使能同步链。CLOSING 中到达新 wake 也必须先等低 ACK，再重新开启，禁止复用旧 ready。扫描模式强开，停钟不复位外设。

睡眠资格仅为健康 `RUN&&!source_stop`，再否决 abort/flush/quiesce/reclaim/fault/cancel。`soc_per_sleep_guard` 同时检查所选叶 CG VALUE/ACK、资源 busy/冻结/NPU持有/事件/故障与CPU/CU/manager wake。默认UART/QSPI不使用时可在持续收音中关闭PER。

CPU APB 在 setup 发 wake，root 未 ready 时屏蔽下游PSEL/PENABLE并等待；恢复后重放完整setup，一笔只提交一次。CU 对PER请求至少经历一拍WAIT_PER，wake保持至AXI B/R及内部response全部退休。SYS请求不依赖root ready。

## CU 构建归属合同

SoC 通过 interconnect、adapter、top 向 `kws_soc_ctrl_master` 传入 `PER_ATTR_CONFIG_VALID`、`PER_CG_MASK`、`PER_RESOURCE_MASK`、`UDMA_ACTIVE_SLOT_MASK` 和 `N_UDMA_PERIPHS`。独立实例未提供精确配置时采用保守策略；关闭门控功能时不产生功能wake。

有效SYS-I2S叶不请求PER；PER叶请求PER。manager的资源和CG位图按实际PER掩码判断，CG_CLR同样需要完整握手。uDMA全局CG替换写在CU不掌握旧值时仍保守唤醒，避免遗漏关闭旧PER位的依赖。分类在请求接受时锁存，下一笔输入不能改变在途操作。

uDMA地址字段slot0为全局控制，slot1对应物理CG bit0。I2S默认CG bit3与逻辑资源bit4不同。SYS-I2S管理命令不主动wake，并不保证START/STOP阶段PER永远关闭，因为睡眠资格独立撤销。

## 外设裁剪与软件边界

生产实例和清单移除CPI、SDIO、HyperBus、uDMA Filter，保留UART/QSPI/I2S/GPIO/CPU/FPU/L2和NPU内部FE/计算。历史库源码继续留存但不编入生产。

| 默认N_I2C=0、N_I2S=1 | 地址/身份 |
|---|---|
| UART | slot0，0x1A102080，CG bit0 |
| QSPI | slot1，0x1A102100，CG bit1 |
| 原SDIO | slot2，0x1A102180，确定错误空洞 |
| I2S | slot3，0x1A102200，CG bit3，事件12–15，资源bit4 |
| ACTIVE_SLOT_MASK | 0x0000000B |
| PER_CG_MASK / PER_RESOURCE_MASK | SYS-I2S时0x00000003 / 0x0003 |

掩码从实际配置推导，不将默认值硬编码进CU。旧uDMA stream/ext通道为0时采用合法占位/generate；独立I2S→NPU流仍保留，RX epoch/cancel/L2响应退休保持原合同。

删除14个HyperBus专用管脚，保留32通用IO及保留外设mux编码。旧CPI/SDIO选择禁用输入、输出及pull；QSPI信号名中的SDIO仍为QSPI数据线。HyperBus/SDIO boot和存储不再可用；完整CPU验证沿用JTAG/fastboot，不声称新增替代boot ROM。

## 批量结果通知保护

一条record包含12类signed A8 logits，记录32B。batch=10累计成功发布10条record后通知，不平均或丢弃分数。CSR 0x078/0x07c、复位batch10/timeout0、尾批/压力/超时、pending/W1C/同拍置位优先、会话清理、IRQ16和终态mailbox通知均保留。

当前CSR、writer和真实CPU验收C不使用V4历史副本覆盖。top/session添加门控旁带时保留published/start/end/pressure全链。CPU C默认32槽与非GCC轮询16槽仍分别保留。PER关闭时IRQ服务和L2消费必须继续完成；ISR若访问UART/QSPI，按正常APB协议唤醒PER。

schema仍为revision6，寄存器和线上常量未改变。原工作区CRLF schema绑定的摘要与干净LF检出不一致；本轮由生成器从受控LF schema重建SCHEMA_SHA256，其余绑定内容一致。`tools/gen_kws_soc_abi.py --check`验证单一schema来源。

## SoC JTAG 诊断

保留双TAP、RISC-V DM/DMI、旧调试和fastboot。PULP IR0x0a新增128位诊断帧，整链DR129位；显式DBG_INIT、TCK本地缓存、SYS原子快照、16条trace和受限32位总线访问通过新仲裁/guard连接现有保护。

冷启动先保持业务复位、实际脉冲TRST并提交INIT，TCK接受后释放业务复位，等SYS握手。普通重连不重新INIT；再INIT清缓存。SYS停钟只保证先前成功转存的TCK缓存可读。写需所有权确认且NPU空闲；超时写可能已生效，不自动重发。

NPU pause/resume/step/inject、完整内部tensor/phase、Macro直接测试及JTAG业务复位/热切钟未实现；不借CPU halt或CU quiesce替代这些语义。使用步骤见[主机工具](../../tools/jtag_debug/README.md)。

## 构建和复验

`tools/build_kws_soc_manifests.py` 从受控 `spec/integration/kws_soc_manifest_base_r1/`生成生产分组JSON/TXT及新归档`filelists_v3_soc_merge_r1.zip`，不再依赖可丢弃build输入，不覆盖历史清单ZIP。保留组defines/incdirs和唯一canonical NPU；原SIM中已有的同源分组引用继续原样保留。

```text
python tools/build_kws_soc_manifests.py --check
python tools/gen_kws_soc_abi.py --check
python tools/check_kws_soc_merge.py --output build/NEW/audit.json
python scripts/fullsoc/run_soc_merge_units.py --out build/NEW_UNITS --xsim-bin PATH
```

最终源码已通过 Linux Questa 原生75组完整编译和六组真实CPU回归，共9个会话、705条逐记录检查。48k门控开/关各199条及20次结果IRQ；batch1为199次，短超时和满环恢复均通过。开启组CLOSED内接收95999个串行word并出现19次IRQ ACK，关闭组CLOSED计数为0。共同golden、同SREC与完整字段检查的证据链见[总结报告](../verification/kws_v3_soc_merge_fullsoc_r1_20261117/README.md)，不是独立payload总线转储。

首次Questa在启动sanity串行PULP TAP写L2 testpattern时暴露级联仲裁的零时间循环。最终仲裁器分离request/payload、return及next-state组合锥，保留五态、port0优先、未grant取消和X/Z传播。真实LINT BIU串行旧FAIL/新PASS及两CANCEL配置共2220项差分通过；测试范围与命令保存在新release。

本地XSim2019.2的验证库/资源/崩溃和2021.1的原生fpnew展开、执行启动限制继续保留，没有借Questa结果声称修复本地工具。整机启动先做真实串行sanity和DMI控制，SREC/只读表通过层级驱动真实debug总线加速预载；模型、任务和结果比较由CPU实际执行。

`run_questa.py`/`submit_lsf.py`新增`--disable-per-gating`及`--per-i2s`对照选项；正常流程要求看到真实PER关闭、收音和IRQ响应。新监测只观察，不force内部音频、时钟或完成状态。源码、fixture、固件、工具、失败及PASS分别绑定在本轮版本证据中。

没有固定板卡/工艺参数时不填造XDC/SDC数值。真实时钟关系、门控单元、同步器/Gray延迟偏斜、复位恢复移除以及setup/hold需在实际目标上闭合；本轮数字功能不自动提升为物理签核或功耗结论。
