# kws-fullsoc-longflow-r1-20261108

## 身份与范围

- 日期：2026-11-08 开始，跨至 2026-11-09。
- 状态：本轮完整SoC功能验收通过，已归档；不代表板级或物理签核。
- 起始提交：`656bc38`；分支：`codex/kws-rtl-layout-r1`。
- 版本标签：`kws-fullsoc-longflow-r1-20261108`，用该标签解析交接提交；旧标签不移动。
- 权威工程：Linux `/home/xxypro/xyxue/Members/srpeng/kws_v3_fullsoc_cpu_20261102`。
- 产品仍为 V3 / VB31 / VP31 / N32M4 / ABI2 / STR1；模型、调度和生产 RTL 未改动。
- CPU发布的VB31 image身份：`855328fb6ecd5e43c7ed2d75d1f4e83b9f477aa84a031dbe6796af72f3b08f22`，与本机用于生成真实PCM参考的原image文件SHA一致；Linux运行使用已冻结的模型bank fixture。
- Linux VB31 ROM源SHA：`0f07b7b26f2d324736d1bc0e1776155e55509f5ed4b789f533935b5bfa4d9df5`；SoC ABI schema SHA：`969b067b3949ac5f63dd4b683b75616333a8698c7067cd10875a4099677ed10d`。
- 使用原仿真 SRAM、完整 CPU/FPU/SoC 与 Macro 数字模型，不使用临时 FPGA BRAM 适配。

## 修改与行为

增加可配置样点数、会话数和 CPU 延迟；watchdog 随音频时长调整。新增 RV32IMC/ILP32 C 验收固件、最小启动和链接脚本，以及仅用于测试的 AXI 等待 overlay。正常任务、非法 descriptor 和运行时 ring 满分别具有独立的判据。

修正新增固件重复 OFFER 的错误，按资源 owner/offered/idle 状态准备后续会话；修正 C 在 completion 到达时重新读取 producer 的排空流程。后者来自代码审查，未宣称故障已实际复现。修正 overlay 声明顺序引发的编译失败。C 元数据移除未执行的汇编指令清单，以 ELF/反汇编和实际 SREC 为准。

详细解释与使用边界见 [完整 SoC 长流说明](../../architecture/kws_fullsoc_longflow_acceptance_20261108.md)，复现入口见 [runner README](../../../scripts/fullsoc/README.md)。

## 实际验收

| 作业 | 状态 | 实际覆盖 |
|---|---|---|
| 46162 | PASS | 合成48k PCM；199条含83条完整历史；释放、ACK与整机空闲 |
| 46233 | PASS | down/go/yes真实48k PCM；199条；全部logits与元数据一致 |
| 46402 | PASS | 两会话24+24条；实测积压10+10；任务序号1→2，generation仍为1 |
| 46484 | PASS | C编译程序；非法descriptor ACK后正常20k任务，24条、327等待周期 |
| 46915 | PASS | 环满错误任务24条/积压16，ACK后恢复任务15条/积压5；主动STOP、释放与整机空闲 |

已定位的失败与替代运行必须保留：

| 作业 | 状态/原因 |
|---|---|
| 46214 | 取消；固件无条件重复 OFFER 已知会在第二会话失败 |
| 46301 | FAIL；AXI 等待 overlay 的信号声明位置错误 |
| 46324 | FAIL；非法 descriptor ACK 后再次 OFFER 返回 5 |
| 46401、46430 | 取消；由修正 completion/producer 排空竞态后的 C 固件替代 |
| 46485 | FAIL；较重 C 延时实际触发0x104环满，原用例却要求正常STOP |

环满用例没有把正常用例的错误全局忽略：显式启用 `--overflow-first` 的第一任务要求0x104、16条积压、24条已发布结果、正确FAILED状态、释放和ACK；随后正常任务仍要求零错误，并验证主动STOP。

## 工具与证据绑定

Questa 2021.4_2，通过 LSF normal/asicskl33 运行。独立安装 xPack GNU RISC-V Embedded GCC 10.2.0-1.2；发行包 SHA-256：`d72bdcd1eee41dc5a208a8a03976b70d014510deb5890c9e8738e804ba23f985`。不改系统 PATH，不包含板级 BSP。

新增环满选项关闭时，最终 C 正常恢复固件与 46484 已通过用例的装载 SREC 完全一致，SHA-256 都是 `905e17115ad584baf45f2d9203edf3b73029a98f2a5a039e93bfc9e77ab5bda3`。该比较针对实际装载字节，不用不同输出目录造成的 ELF 调试路径差异代替程序差异。

每个用例保留实际固件、生成TB、命令、日志和模型/fixture/DUT源哈希。后期用例还冻结 validation_inputs，运行中相关输入被修改则拒绝PASS。早期用例通过修改前快照和已生成二进制追溯，不将后续脚本版本当作它们的执行输入。

证据：`releases/kws-fullsoc-longflow-r1-20261108/evidence.zip`，9,141,926 B，2,033项文件；SHA-256 `2c16084307efb548ad9d00f67692a164d7177790fd5aaa89697d579f42c1ca68`。Windows取回后逐项校验大小和SHA均通过，见同目录 `verification.log`。旧 release 未修改；编译库、波形和编译器发行包不进入本轮证据包。

最终Python源码末尾空行清理后，双会话汇编固件重新生成并与46402实际装载SREC逐字节一致，SHA-256均为`774966d6da5be80b81d6a5fb2976836ac721c9a6f2ce88ced3a3182f559d82d2`。全部fullsoc Python脚本语法编译通过。恢复方式见 [归档README](../../../releases/kws-fullsoc-longflow-r1-20261108/README.md)。

## 边界和后续

用户确认先完成流式功能验收，唤醒词、阈值和去抖策略待定。最长单会话3秒，不能等同小时级耐久测试。多会话用同一 generation=1，未测试模型更新或 generation 回绕。真实音频通过不等于准确率或误唤醒率证明。

16槽ring满时当前设计报错终止；故障恢复需要新会话和新的warmup，不是无损续接。产品软件需要根据消费时限选择ring容量和服务调度。本轮不更改这个策略。

板级Flash/ROM启动、通用驱动全部路径、中断模式、实体Macro、物理时序/功耗及临时FPGA SRAM替代后的整机回归不在本轮通过范围内。
