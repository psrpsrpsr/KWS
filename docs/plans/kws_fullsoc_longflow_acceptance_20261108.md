# 完整 CPU/SoC 持续流验收推进（2026-11-08）

以 Linux `kws_v3_fullsoc_cpu_20261102` 为权威源码；Windows pulp_npu_v3 仍只作参考。使用正式仿真 SRAM，不将前次 FPGA 临时适配混入功能验收。

## 本轮验收节点

| 场景 | 判据 | 最终作业与结果 |
|---|---|---|
| 合成 PCM 48k 长流 | 299 FE 帧、199 records，前116条warmup、后83条完整历史，所有12 logits相同、环回绕、释放/ACK | 46162 已PASS：199条，48k PCM，95999串行slots |
| 同一 CPU 启动两会话＋CPU消费延迟 | 每会话20k PCM/24 records；序号1→2，模型generation保持1；第二会话从同一输入重新开始且逐条相同 | 46402 已PASS：24+24条，积压10+10条；46214取消保留 |
| 真实 WAV 48k | 冻结 down/go/yes 拼接的原始PCM经相同I2S pad通路，使用VB31重新生成golden，199 records逐字节相同 | 46233 已PASS：199条，48k PCM，95999串行slots |
| C裸机＋真实WAV＋AXI等待＋拒绝恢复 | 非法描述符失败并归还资源/ACK；随后正确任务20k PCM/24 records；5通道插入等待且计数非零 | 46484 已PASS；24条，327等待周期（此前失败/替代运行保留） |

| C裸机＋运行时环满恢复＋主动STOP | 第一会话停止消费直到0x104报错，读完已发布24条并ACK；第二会话正常慢消费并主动STOP，验证重新开始 | 46915 已PASS：错误任务24条/积压16，恢复任务15条/积压5；46485失败保留 |

本轮五项最终用例已于2026-11-09全部通过。判据是报告PASS、完整logits比较、末尾idle/release/ACK及源/fixture哈希。结果与恢复入口见 [版本记录](../versioning/versions/kws-fullsoc-longflow-r1-20261108.md)。

## 测试基础设施变化

- 原2秒 watchdog 改为输入时长×会话数＋1秒，避免48k输入3秒被测试台提前停止。
- runner/固件显式传入samples、sessions、consumer-delay，LSF可配置墙钟上限。
- 每会话重置control/descriptor和golden指针，任务序号递增；generation继续绑定当前已发布模型。
- CPU第9条记录比较后、发布consumer前延迟100000次循环；这是软件变慢，不是强制内部ready信号。
- 临时AXI overlay各通道握手后关闭3拍再开放，开放后保持至握手，valid/ready双向一致，payload不修改。只在测试输出目录生成，不改生产适配器。
- overlay首版信号声明位于使用之后，引发隐式声明重复；已将声明移至模块头部。失败作业保留，不能称为DUT功能故障。

## C 工具链与启动边界

用户确认尚无指定工具链，先采用可用裸机工具链。现场未找到现成RISC-V GCC，使用官方xPack GNU RISC-V Embedded GCC 10.2.0-1.2（兼容CentOS7），独立目录安装，不改系统PATH。

发布地址：https://xpack-dev-tools.github.io/riscv-none-elf-gcc-xpack/blog/2021/11/11/riscv-none-embed-gcc-v10-2-0-1-2-released/

Linux x64压缩包SHA-256：`d72bdcd1eee41dc5a208a8a03976b70d014510deb5890c9e8738e804ba23f985`，本地与服务器解压前均核验。

编译目标RV32IMC/ILP32。`sw/fullsoc/start.S`建立栈并调用C main；链接脚本限定代码区域，并拒绝未显式初始化的BSS。模型写入表/golden作为只读测试数据经原fastboot路径预装，真实CPU执行全部模型MMIO写入和任务/结果事务。

这是C验收固件和MMIO接口验证，不声称板级Flash/ROM启动、供应商BSP或已有通用host驱动全部得到验证。

## 真实输入边界

保留此前冻结的WAV源与来源JSON，仅重新计算当前VB31模型的整数参考。不能使用此前CAF1的logits。样本用于连续输入功能验证，不作为识别准确率、误唤醒率或量产阈值证明。

唤醒阈值、连续命中/去抖策略仍须独立定义并通过正负音频验收；输出分类结果不自动等于产生唤醒事件。

## 已定位与修正的问题

1. 新验收固件曾在每个会话前无条件 AUTHORIZE/OFFER；资源在任务结束后可保持 offered+idle、owner=NONE，第二次 OFFER 因不归CPU所有而返回5。依据既有 `kws_stream_prepare_i2s()` 修正：已offered则复用；未offered且owner=NONE则先RECLAIM再OFFER。46324实际复现了此问题；这是验收固件的资源生命周期错误，不是RTL死锁。
2. C固件读取producer后，completion可能才到达。观察到completion后再次读取producer并排空，可避免用之前的producer快照漏读最后一条记录。这是代码审查发现的潜在竞态，未宣称已在RTL日志中复现。
3. 第一版测试专用AXI等待overlay的声明位置引发Questa隐式net重复声明；修正后重新全编译。生产RTL未修改。

4. 较重C消费延时使16槽ring实际填满，46485返回0x104（ERR_RING_FULL），不是所期望的正常STOP。检查RTL确认：刷新consumer后仍满即错误终止，不使用内部FIFO无限延长等待。新增明确的环满错误/ACK/重启测试；正常慢消费用较短延时，仍要求实际积压至少2条。保留原ring满策略，不修改生产RTL。
5. 新增环满选项后，关闭该选项的C正常恢复程序与46484已PASS程序的完整装载SREC字节相同，SHA-256均为`905e17115ad584baf45f2d9203edf3b73029a98f2a5a039e93bfc9e77ab5bda3`。C元数据去除未执行的汇编listing，保留C反汇编、ELF与源码身份。

## 已确认的范围

用户于本轮明确：尚未指定工具链，先用可用裸机工具链；唤醒词、阈值和去抖要求尚未确定，先完成流式功能验收。因而本轮不自行选择产品唤醒策略。

所有用例使用原仿真SRAM及完整CPU/FPU，未混入上一轮FPGA的临时BRAM写法。本轮未改模型、数值ABI或生产RTL；验证发现的问题已在验收固件或测试判据中处理，未发现需要在本轮修改生产RTL的问题。
