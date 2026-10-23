# kws-soc-npu-v0.4-20261023

起点：`63b233ad5034258e36006003ff03c6a9f798245c`，分支 `codex/causal-rtl-v1`。
范围：用户批准的 NPU 侧 SoC 接入实现，以及后来授权的实际 SoC 清单/简单任务检查。
用户 `soc/` 工程及原有 wrapper 草案未纳入本轮源码提交；用冻结边界源保留验证身份。

## 变更与兼容

生产入口 `rtl/v1/soc/files.f`，新 top 保留原 147 个端口。
新增 dual core、FE shell、任务仲裁、模型覆盖/发布、CU AXI-Lite master、资源状态机、
65-bit 异步 FIFO、PCM 格式器、descriptor decode、AXI transfer 和结果 ring writer。
旧 finite core/CSR/非因果配置保持原样；新增 top 的邮箱完成不再受旧 CSR sticky result 阻塞。
完成 mailbox 任务后清除 cancel，避免后续 CPU 任务继承中止。

`spec/soc/kws_stream_soc_v1.json` 是 STR1 唯一字段源；生成 SV/C 绑定，不手改副本。
新增 C 模型装载和 descriptor/control 初始化辅助接口。平台负责缓存/屏障与邮箱软件。
模型 CAF1、程序 CFP1、固定 FE、量化和 ROM 算术均不变。
模型 image SHA `471da8c85136cfe378605ca193ec355638417b87976414cd76b085f0c76af41f`；
调度 SHA `500423b0d59b9b02c6f51ecd397f355fbf75f3b6149d0c26a22d2eb67a612be0`。
硬件检查装载覆盖及声明身份，不宣称硬件计算 SRAM SHA。

完整接口/停止语义见[架构](../../architecture/kws_soc_npu_v1.md)，
系统剩余改动见[实际 SoC 检查](../../architecture/kws_soc_filelist_validation_20261023.md)。

## 实际验收

工具为 Windows Vivado/XSim 2021.1；testbench Macro 为功能模型，非实体时序签核。
报告保存实际命令、source/fixture SHA、日志及运行状态。下面目录均在 `build/`。

| 运行后缀（前缀 kws-stream-rtl-20261023-） | 结果/范围 |
|---|---|
| 161723-9f99544e | shared stream mode1，24帧，100224列、4416 PRELUT、768 GAP，warmup内0 logits |
| 162121-457bff16 | shared finite 两样本逐字节通过；TB显式FIXTURE_ROOT指原路径，不能称完全隔离fixture运行 |
| 163242-d651c91c | ring writer正常5条、ring full、B错误、数据B先于producer发布 |
| 172100-5b8dbf83 | CU资源正常/早期quiesce/背压START/未订阅事件清理/副作用错误隔离 |
| 170407-32b51ecd | public loader→1200 PCM→7帧/280特征字节，正常释放，0 logits warmup |
| 172143-93a2d443 | finite→16416 PCM→finite；102帧/4080特征字节/2组logits及两条finite零差异 |
| 173152-743a7a8f | 真实SoC mailbox/adapter/DMA guard：2条finite、2条STR1拒绝；35检查，7627661周期 |
| 173938-f0710c3f | mailbox ABORT顶层通过，最终错误264、停止消费、资源释放 |
| 174040-bea65f06 | CPU quiesce顶层通过，不竞争CU RELEASE；mock CPU完成grant回收 |
| 174238-70d8e684 | 错误I2S seq顶层通过，最终错误262、停止/释放 |
| 174433-157b67e1 | CDC/格式器：低16位32样本、高16位8样本、停钟/背压/异代seq和11项descriptor检查 |
| 174526-97bae2db | 最终生产源码重跑完整mixed：两条finite、16416 PCM、4080特征字节、2组logits，75检查/15936429周期通过 |
| 175522-73b39d2a | mailbox ABORT后经CPU直接CSR START执行finite，12 logits匹配；28检查/3926793周期通过，无复位/模型重载 |

软件：26 项 default profile、runner lifecycle、causal feature validation 单元测试通过，
包括新 include-dir 的嵌套头文件冻结检查；STR1 `--check` 通过；GCC C11
`-Wall -Wextra -Werror -fsyntax-only sw/kws_soc_driver.c` 通过。
runner 增加显式 include-dir 并递归冻结使用到的头文件；不以 compile-only 当执行通过。

## 失败保留与修复

- 161004/161416：初始共享测试 reset 不完整，手动停止/看门狗失败，修复 TB。
- 165139、170206、170226、173127：分别为隐式声明、TB多行端口解析、
  XSim readmemh 字符串/错误 profile常量、边界 grant 声明顺序；均保留原运行。
- 170812：真实混合测试第二条 finite 被旧 CSR 结果保持阻塞；新增 top 分开消费 CPU/邮箱完成，
  172143 重跑通过。不能拿失败前的第一条任务证明混合通过。
- 174343：增加 descriptor 负例改变时钟相位，暴露 TB 仅等 FIFO empty 的过早判定；
  最后右声道 Gray 指针尚未同步。TB 改为先核对精确退休槽数再等 empty，174433 通过。
  生产流会话本来就同时核对源 COUNT、退休槽数和稳定空闲周期。

## 边界与后续

新 NPU 功能验收不等于原默认 SoC 可直接启动持续识别。实际旧 mailbox 长度/flags、
两层能力屏蔽、DMA quiesce门控、构建开关和 Macro 绑定仍需系统集成。
CPU固件/全互连/真实I2S时钟/中断缓存、综合面积频率功耗、CDC/STA尚未验收。
新增RAM和模型覆盖bitmap存在实际硬件代价；本版不沿用旧组合顶层RAM数作为新wrapper总RAM。
永久总线背压或不可确认的副作用保持隔离，未证明有界系统回收时延。
长会话在槽计数接近0xffff0000时主动失败停止，软件应提前轮换，未模拟37小时真实时间。

## 归档与恢复

本版所有选中成功/失败运行的报告、日志、冻结源码和fixture，以原字节保存到
`releases/kws-soc-npu-v0.4-20261023/part-*/`，逐文件及ZIP SHA见各manifest，
总分包索引见 `parts.json`。模型不重新训练；本版合并fixture在归档中独立保留。
实现提交为 `58933dd0835b0764d9b07c92d8257ba5a463c538`。独立检出该提交后，9包共3625项资产
恢复与SHA校验通过；23份成功/失败报告所绑定的 source/fixture 全部核实。
检出后的61份生产RTL/生成文件与最终mixed运行的冻结源码原字节一致。
STR1生成检查、嵌套include单测、C11严格语法检查复验通过，见
[恢复记录](../evidence/kws-soc-npu-v0.4-20261023/recovery.json)及同目录可重跑脚本。
后续恢复记录提交不改变RTL；交接标签为 `kws-soc-npu-v0.4-20261023`。
恢复验证不等于重新运行全部 RTL；未推送远端。
