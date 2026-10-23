# kws-soc-str1-v0.5-20261024

起点：`8c9d53e`，分支 `codex/causal-rtl-v1`。
范围：用户批准的 SoC、NPU 及连接联合改造；用户进一步明确仅先完成 STR1 协议与 SoC RTL 联调。
板级麦克风/时钟、CPU 工具链和启动镜像、Macro 实体暂缓，不用这些未定条件阻塞本轮。

## 变更与兼容

正式 `soc/pulp_npu_v2/rtl.json` / `sim.json` 已选根目录新 CAF1 wrapper，三项使能默认开启。
RTL 705 唯一项；SIM 804 项、803 唯一项，保留原 SIM 重复项及各组 defines/incdirs。
补入原清单遗漏但原工程已有的 gpio_input_stage 和 cv32e40p_wrapper。
旧内置 NPU 不混编；adapter 仍处于原工程目录。
用户原始 SoC 1036 个文件、13603246 B 已先冻结；原 `filelists.zip` 不变，新增独立 CAF1 清单 ZIP。
本版将完整用户 SoC 工程纳入 Git，便于独立恢复整体依赖。

STR1 schema 升级为 ABI 1.1，生成 C/SV 绑定；descriptor128、control64、record32 尺寸不变。
修复独立准入/audio-ready、能力 bit1、最终结果长度、延迟 DMA 封口、quiesce/reclaim 责任区分、
CLAIM/RELEASE 与 CPU reclaim 的竞争、真实 I2S 空闲接管和配置值。
source/retired/PCM 计数扩为 64 位，停止后读取冻结高低字。
writer 保持最终 AXI payload 稳定、拒绝 consumer 倒退、处理截断 logits 包。
最终写回 B 失败由 NPU 报 ERR_AXI；封存 control 保留更早首因，不反写已呈现请求。
CPU driver 对所有非零 mailbox error 均返回 control_valid=0，以免把部分写入当作可靠统计。

SoC 外层端口不变；内部 adapter→NPU 增 `cu_reclaim_req_i`，根 wrapper 为 148 个端口。
CPU C11 会话 API 提供准备、提交、模糊 START 回复恢复、ring 消费、STOP/ABORT/reclaim、完成与 ACK。
共享 L2 必须一致或无缓存；CPU/NPU 字段共用 cache line，不能用通用 clean/invalidate 替代合同。

模型、Hamming FE、数值算术与认证 ROM 不变：

- image SHA：`471da8c85136cfe378605ca193ec355638417b87976414cd76b085f0c76af41f`
- schedule SHA：`500423b0d59b9b02c6f51ecd397f355fbf75f3b6149d0c26a22d2eb67a612be0`

接口、CPU 流程与容量见[架构](../../architecture/kws_soc_str1_v1_1.md)、
[软件指南](../../../sw/STR1_HOST_GUIDE.md)、[实际构建入口](../../../soc/pulp_npu_v2/README_CAF1_STR1.md)。

## 实际验收

每次报告保留实际命令、冻结源码/fixture SHA 和退出状态；XSim 为 Windows Vivado 2021.1。
以下目录均相对 `build/`。生产实现提交为 `e13d979fc9edd186c94fc5ed4ecc3e8e22a41b3b`。

| 运行 | 结果和范围 |
|---|---|
| `kws-stream-rtl-20261024-015802-6cc45995` | 最终7个unit tops全部PASS；resource含pre/held CLAIM与RELEASE回收；writer/CDC/格式器/descriptor通过；lifecycle112检查、10终止会话、64位进位；mailbox5接受17拒绝；manager回收和超时隔离；APB竞争29检查 |
| `kws-stream-rtl-20261024-020212-2b633336` | 最终7个SoC子系统场景全部PASS；6种停机/重启各2会话；连续流及随后2条finite，长场景497检查 |
| `kws-soc-compile-20261024-024047-f77cd21e` | 正式RTL清单所有硬件源分组编译通过；排除2个未实例化DPI测试驱动。pulpissimo完整展开仍FAILED，XSim 2021.1在原fpnew_pkg.sv:340结构体数组字段访问处失败；未执行整芯片仿真 |
| `str1-driver-20261024-014134-842959` | C11主机mock67检查通过；最终写部分成功后的计数不可信、模糊START/ACK、ring回绕等；非CPU指令执行 |
| `kws_soc_str1_v1/python_unit_tests.log` | default-profile、runner lifecycle、causal feature validation共26项单元测试通过 |
| `kws_soc_str1_v1/final_manifest_audit/audit.json` | RTL705/SIM804、无缺失、TXT同序、各一份canonical CAF1 NPU |
| `str1-ram-ledger-20261024-015344-901046.json` | 容量账本140252B，记录来源SHA与计算公式 |

最终系统运行 `kws-stream-rtl-20261024-020212-2b633336` 的6个停机/重启场景均通过：

| 场景 | 两次会话观测 |
|---|---|
| ABORT / 监听期CPU reclaim | 各300 PCM、599槽；正常完成取消并可重启 |
| held CLAIM与启动期reclaim竞争 | 第一会话0 PCM/0槽，529周期观测完成；第二会话1200 PCM/7帧，无sticky fault |
| 实际计算忙时reclaim | 两次均在600 PCM、120特征字节、fabric_busy=1/core_phase=9触发；各535周期观测完成 |
| 软件STOP | 301/302 PCM，各40特征字节；各59110周期观测完成 |
| 外部quiesce | 各300 PCM、599槽；534周期观测完成，资源归还和外部ACK成立 |

上述周期从TB发起停止操作计至完成读取、检查并ACK后的显示点，含软件轮询开销；
25MHz下535周期=21.4us，59110周期=2364.4us，不是最坏硬件排空上界。
manager联调预算显式设为1000000周期；unit另用小预算验证超时隔离，默认65535未作最坏保证。

第7个连续场景通过20640 PCM、41279槽、5120特征字节、28条记录，完成16槽ring回绕。
同一次仿真接着通过seq101/102两条有限窗任务，497项检查在39884357周期完成。
首PCM至首条logits最后一拍为25480230周期；25MHz时1.0192092秒。
输出间隔250000～250004周期，即10～10.00016ms；不含CPU装载且不是最坏延迟保证。

中间数值运行 `kws-stream-rtl-20261024-013218-e95ef130` 已通过20640PCM、5120特征字节、
28记录及2条finite，497检查。它先于最终错误发布/早期回收修复，保留历史源码身份；
不单独用它证明后续修复的RTL。

## 失败保留及修复

- 首次全清单编译遇到 Windows `.bat` 命令行长度限制，改用分组 `.prj`；保留失败。
- 原清单带两个未被硬件顶层实例化的 DPI tbtools，XSim 不支持其中 virtual 语法；
  显式 `--exclude-unused-tbtools` 排除这两个测试驱动，不删除硬件 RTL。
- 随后展开发现清单漏列 gpio_input_stage，补入原有源文件，不使用空壳替代。
- 再次展开指出默认CPU分支引用的cv32e40p_wrapper未列入RTL清单；补入已有文件，
  不更换CPU逻辑或定义宏绕过，SIM原本已有该依赖。
- 补齐依赖后，默认展开触发XSim不支持的default disable iff断言语法；
  XSim专用runner补入原工程已有的XSIM兼容宏。正式JSON分组定义不改，
  该宏省略工具不支持的断言，不把编译展开当作SVA验证。
- 进一步展开要求混合timescale设计给出默认单位；runner与模块回归一致使用
  `--timescale 1ns/1ps`，不改生成包或硬件功能；前次错误日志继续保留。
- 完整展开继续遇到fpnew_pkg.sv:340的`FP_ENCODINGS[fmt].exp_bits`兼容问题；
  按工具建议加入`-dup_entity_as_module`后仍报XSIM43-3254/43-4542，保留failed状态。
  该文件与收到的原始SoC原字节相同，SHA256为
  `69001fae0d82846c80c2f56bb8830a38acd2703590de132a8700865eea4acb1d`。
  本机未找到更新工具或原SIM所用VCS入口；没有通过删除CPU/FPU或替换空壳取得通过。
- 初始独立 I2S 测试缺少 edge_propagator 依赖；补完整清单后暴露真实禁用 TX 写值问题并修复。
- 主联调曾因冻结时新增 supported 输入未接上而手动停止；后改用实际动态 supported 信号。
- 一组四种停机测试已通过，但随后长场景因 TB 未为两条 finite 留够看门狗预算而被提前手动停止；
  修正预算后建立新运行。整份旧报告保留 failed 状态，不把局部 PASS 改成整组通过。
- 最终交叉审计补齐启动期 held CLAIM/reclaim 和最终控制区部分写失败场景，使用新源码再验收。

## 数字口径与边界

声明 RAM 数组 140252 B（136.965 KiB），包括双模式 NPU、FE、I2S FIFO 和结果 FIFO；
不含外部 Macro、SoC L2/CPU/cache、ROM、普通控制寄存器及物理 SRAM/BRAM 映射开销。
模型覆盖位图另为12964 bit，GAP求和寄存器另为2048 bit。
每会话外部 L2：128+64+32×ring_slots B；16 槽测试使用704 B。

模型解析量24956 MAC/帧、100帧/s时2.4956 MMAC/s。
立体声32位槽输入128000 B/s、选中PCM32000 B/s、特征4000 B/s、记录3200 B/s，
均为有效载荷；不代表包含轮询、AXI协议和内部存储访问的总带宽。

第一条输出的 window_end=100，完整因果历史在216；此前 startup=1。
本轮20640采样任务对应128帧/28记录，覆盖ring回绕，但尚未跨过完整历史暖机。
历史v0.2的299帧数值证明保留其历史身份，不替代当前SoC源码的运行。

source/retired/PCM的64位扩展消除旧约37小时边界；FE帧编号仍在32位边界显式结束，
100帧/s下约497天。未进行数百天实时时间仿真。
manager默认65535周期是可配置预算，并非任意计算/背压的最坏上界；永久背压不伪造退休。
CLAIM/RELEASE竞争有专用退休处理；启动配置写或START若在reclaim冻结后才到guard，
仍可能被拒绝并进入隔离。本版没有任意启动拍都无故障取消的保证。

本轮系统测试使用真实协议控制模块与真实串行I2S接收器；CPU访问、部分互连/APB运输、
L2和Macro为行为模型。完整清单仅完成硬件源编译，完整展开尚未通过；SIM804仅审计，未整表运行。
XSim兼容宏省略不支持的断言，无SVA签核结论。后续需可兼容原SoC的工具继续完整展开及CPU执行。
功能仿真不代表综合CDC/STA/功耗签核。

## 归档、PDF和恢复

本版归档保存原始SoC、成功/失败运行、模型fixture、冻结源码、命令/日志、软件检查及容量账本。
使用 `releases/kws-soc-str1-v0.5-20261024/part-*/` 的 SHA 清单恢复，不覆盖旧 release。
共8包14492资产，原始524558896 B、ZIP合计121169484 B；各包SHA和恢复说明见
[release README](../../../releases/kws-soc-str1-v0.5-20261024/README.md)。
验收汇总 `build/kws_soc_str1_v1/acceptance.json` 与证据一起归档，绑定2份最终功能报告和
1份完整展开失败报告；1176项当前源码/SoC集成资料与对应冻结原字节一致。

PDF 为[SoC架构与运行流程](../../../output/pdf/kws_str1_soc_architecture.pdf)，8页，
已逐页目视和文字边界验收；SHA256为
`5702cc15ceca90ec4aea426a11fc3c6861d1899f8d0b0e10cf684f765140f549`。
源码及交付归档提交为 `65e3834fb4cbe2de1d47a014794e0379ffdb842a`。
在独立检出 `build/recovery-soc-str1-v05-20261024` 恢复全部8包、14492资产成功；
21份运行报告的冻结来源SHA、1176项当前源码/SoC集成资料原字节匹配。
schema、正式清单生成检查及67项C主机mock复验通过；没有重跑EDA或把完整展开失败改为通过。
证据见[recovery.json](../evidence/kws-soc-str1-v0.5-20261024/recovery.json)、
[recovery.log](../evidence/kws-soc-str1-v0.5-20261024/recovery.log)和
[恢复环境驱动报告](../evidence/kws-soc-str1-v0.5-20261024/recovery_driver.json)。
首次标签 `kws-soc-str1-v0.5-20261024` 已保存全部代码、归档和恢复JSON；
恢复日志被通用`.gitignore`排除，随后补充保存该原始日志。
最终证据补齐标签为 `kws-soc-str1-v0.5-r1-20261024`，旧标签不移动，RTL与release资产不变。
仅本地版本保存，未推送远端。
