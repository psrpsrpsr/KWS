# V3 SoC 合并最终源码整机验收 R1

日期：2026-11-17。状态：当前V3上的SoC时钟、裁剪和JTAG增量完成最终数字功能验收；未完成物理签核。恢复标签 `kws-v3-soc-merge-fullsoc-r1-20261117`，以标签解析实际提交，避免自引用提交号。

## 来源与代码边界

初次合并提交 `917a0a56b0723892bce3c1c837e5ac3bcb3395da` 基于 `0dbc8d66a1456873b03065a434a0bb2a9f432746`，参考 `v4-soc-jtag-debug-20261111`。本次在其上修复 `tcdm_arbiter_2x1.sv` 的request/return过程重触发，最终源码SHA为 `e835df099c944ec98b17a50bb6fee7568a7eddc2c35016969e99a63d732a6558`。

NPU仍为V3、VB31/VP31、N32/M4/R18/ACC24、ABI2、STR1 1.1。CSR、writer、FE、计算、固件等42项保护内容及schema/清单生成检查通过。schema revision6和线上常量不变；SCHEMA_SHA256按受控LF schema生成，未手改绑定。原工作区CSR、writer、schema和acceptance.c中仅换行的CRLF副本在整合时按既有eol=lf规范物化，必须逐字节匹配已测LF版本，不统一改写其他库或ROM。

完整SoC默认SYS-I2S和PER根门控，保留原除频器。CPU APB重放、CU WAIT_PER和精确归属掩码、健康会话睡眠否决保持。生产实例/filelist裁剪CPI、SDIO、HyperBus、uDMA Filter及14个HyperBus专用pin，保留32个通用IO、I2S地址/事件及SDIO错误空洞。新增SoC诊断，原CPU debug/fastboot保持；内部NPU暂停/单步/注入仍未实现。

## 实际完整CPU矩阵

执行目标为用户明确授权的 `xyxue@172.16.10.250:/home/xxypro/xyxue/Members/srpeng/kws_v3_soc_merge_20261116_r1/`，LSF `normal/asicskl33`，Questa Sim64 2021.4_2、UVM1.2、xPack RISC-V GCC10.2.0。六组全新库、原生75组清单保留CPU/FPU，不复用旧编译或采用XSim浮点分析overlay。

| LSF job | 用例 | 记录数或逐会话记录 | 结果IRQ | ISR / WFI |
|---|---|---|---|---|
| 243777 | 48k真实，batch10，32槽，门控开 | 199 | 20 | 20 / 20 |
| 243778 | 同参数，仅门控关 | 199 | 20 | 20 / 20 |
| 243779 | 48k真实，batch1，32槽 | 199 | 199 | 200 / 199 |
| 243780 | 20k，非法描述符后恢复，AXI等待 | 0后24，ERR0x100，327等待周期 | 3 | 4 / 3 |
| 243781 | 16槽满环后两次STOP，阈值12 | 24后18及18，首ERR0x104 | 10 | 11 / 11 |
| 243985 | 20k，batch10，timeout100 SYS周期 | 24 | 24 | 24 / 24 |

共9个会话（包括被拒绝描述符）、705条固件逐记录检查。每条记录8个32位字包含sequence/generation/frame/flags、12个A8 logits和reserved。IRQ计数是固件观察结果通知；终态可合并服务，因此ISR数不等于结果/终态计数之和。满环后的STOP会话实际未消费完整48k输入预算。

开启组CLOSED内36864394 SYS周期、95999串行word及19次IRQ ACK；关闭组三项0。两边CPU实际sleep为36809510周期。两边实际执行SREC相同，SHA为 `df5dd4ea174991fb48dd28367786994aa43058e9759fd0150133f80a8090ed84`，共同golden与199条完整进度对照通过。该证据来自CPU的实际字段检查，不是独立actual-payload转储。

启动先通过串行PULP TAP做入口testpattern写读，通过RISC-V DMI执行halt/DPC/resume和结束轮询；SREC及只读表经层级驱动真实debug总线并等待真实grant加速预载，随后释放。未直接poke RAM数组，也未全量串行下载/逐字回读SREC。模型、配置、任务、结果消费和错误恢复由CPU执行真实MMIO。

## 修复与验证门禁

旧仲裁器在组合块内先清req再置req，级联第二仲裁器和request限定grant后于启动sanity的63.4764微秒出现零时间循环。最终分离request/payload、return和next-state锥，保留五态/port0优先级/WAIT_GNT和WAIT_VALID/未grant port1撤销；请求使用条件选择保留X/Z行为，无额外时钟级。

- 真实LINT BIU串行旧FAIL/新PASS：LSF243733；旧6.565微秒迭代上限，新17.570微秒完成写/读/CRC，grant和response各2次。不是完整TAP指令解码微测。
- 两CANCEL配置参考差分：LSF243734，各1110，共2220项；旧源仅改module名，输入前后SHA不变。
- runner 37项正反例通过；冻结1199项实际源码/验证输入，编译身份覆盖1181项源码、75组有序参数、头文件/ROM、工具/UVM/overlay，七类运行后校验均通过。
- 后处理器2正例和27负例为软件自测，单列保存；最终6组汇总与门控共同golden对照均通过。

旧BYPASS和Tap ID检查中的ID为RISC-V DTM `0x50001db3`；PULP TAP为 `0x5fffedb3`，另由诊断定向验证。两个未实例化SimDTM编译单元的DPI导入告警仅在精确编号/函数/time0/文件上下文匹配时记录豁免；其他FAILED/Error/Fatal仍拒绝。

## 证据与失败保留

新release为 `releases/kws-v3-soc-merge-fullsoc-r1-20261117/`。共享原始2040文件源码包、两套共89项fixture、r1/r2/r3/r4精确补丁集中保存；每组1199项冻结源、43或46项fixture及静态执行文件均可按报告SHA重建。ZIP成员/SHA/CRC与归档恢复校验见release验证文件；模拟器缓存work不保存，复验需安装匹配EDA/UVM/GCC。

关键结果：[六组汇总](../../verification/kws_v3_soc_merge_fullsoc_r1_20261117/final_matrix_summary_r4.json) SHA `55b100d34b2d08be9b83bc5509fb7e8364ecacb86ef4267a4c0e6ebfacb54ceb`；[门控比较](../../verification/kws_v3_soc_merge_fullsoc_r1_20261117/gate_on_off_compare_r4.json) SHA `28c60c82dbd4c6ad0b6c471642e84e3bfc9ef1b4e03497837ea33b5d4553099f`。原始源码包SHA `a9508fe8c926f12ced1f7945e1a39c4186d6e464917443d08927351068b57b3d`，最终补丁包SHA `53d3e28d9996d2f32540a14cf5177d8bc40cec8262f8aa84cfd5b0775143b466`。

保留：r1五作业因输入扫描误含build中止（3个尚未执行）；r2五组同点循环FAIL；r3候选已启动CPU/收音但为Z传播修正中止，不算整机PASS；原/新串行微测及协议首个Z差分失败；本地后处理首次ns后缀解析失败及修复后结果。没有修改失败报告或放宽数值检查。

11月16日的16项合并定向、85项/19命令诊断与12项host检查保留旧冻结证据，不能替代本次新仲裁器/整机运行。原XSim本地限制继续保留。取证时本地SSH转发曾断开，用户恢复后从原目录取回完成报告，未重跑或改写结果；用户指定的恢复helper已记入个人持久memory。

## 边界与恢复

本轮已与主分支既有研究/文档历史合并，整合提交为 `93a0581`。主工作区1199项冻结输入逐字节匹配，42项保护与生成检查通过，原Word及删除/未跟踪状态保持，见[整合回执](../evidence/kws-v3-soc-merge-fullsoc-r1-20261117/integration_verification.json)。除前述四项，三个固件生成/等待overlay脚本和start.S/link.ld的旧CRLF或混合换行也仅规范为已测LF；Git无逻辑差异。新报告及release元数据以精确-text规则保留原始SHA，旧研究的原字节规则同时保留。

详细功能见[总结报告](../../verification/kws_v3_soc_merge_fullsoc_r1_20261117/README.md)、[Word](../../overview/KWS_V3_SoC_merge_fullsoc_report_20261117_R1.docx)、[架构](../../architecture/kws_soc_clock_prune_r1.md)及[计划](../../plans/kws_v3_soc_merge_r1.md)。本轮没有新模型、VAD、跳帧、热切钟、SYS掉电/AON或电源保持方案；不推断物理面积/mW或CDC/RDC/STA签核。旧提交/标签/release保持，主工作区用户资料与并行研究提交保留，未推送Git远端。
