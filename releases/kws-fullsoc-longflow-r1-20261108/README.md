# 完整 SoC 长流与 C 固件验收证据

版本：`kws-fullsoc-longflow-r1-20261108`，2026-11-08～09执行。产品仍为V3，默认VB31/N32M4/STR1；生产RTL和模型未变。

`evidence.zip`：9,141,926 B，2,033项文件，SHA-256：

```text
2c16084307efb548ad9d00f67692a164d7177790fd5aaa89697d579f42c1ca68
```

`manifest.json`保存逐文件大小/SHA和包SHA；`summary.json`保存每个作业的状态、逐会话记录数、积压、时间戳及运行耗时。取回Windows后已验证全部2,033项，见`verification.log`。

## 通过的用例

| 作业 | 结果 |
|---|---|
| 46162 | 合成48k PCM，199条记录 |
| 46233 | down/go/yes真实48k PCM，199条记录 |
| 46402 | 两会话24+24条，CPU实际积压10+10条 |
| 46484 | C固件非法descriptor恢复，正常任务24条，327周期AXI等待 |
| 46915 | 环满0x104后读取24条并ACK；重启、正常慢消费及主动STOP后排空15条 |

所有记录均由真实CPU核对全部12个logits、任务序号、generation、帧号、warmup和保留字段。两项48k用例各包含83条完整历史结果。最终检查资源释放、ACK以及SoC/NPU/DMA/control空闲。

## 包含与不包含

- 成功、失败、取消运行的报告/日志，以及实际固件、生成TB、C ELF/反汇编。
- 当前编译清单源文件、可解析静态include、模型bank、两套PCM/golden、WAV来源及SHA。
- 各次修改前快照、后期用例的validation_inputs、采集脚本、LSF记录。
- 当前C默认恢复程序和已通过程序的SREC等价证明；最终汇编程序与已通过双会话程序的SREC等价证明。

不含编译work库、波形、完整音频数据集或编译器发行包。静态扫描留下的未解析include处于未启用的SELECTED模型、CV32E40P_ASSERT_ON或FORMAL/YOSYS分支，不是当前编译缺失；工具环境仍依赖现场Questa/UVM库。

失败记录不会改为PASS：46301是测试overlay声明错误；46324是验收固件重复OFFER；46485是重度C延时达到环满边界而原测试要求正常STOP。新版用独立的正常慢消费与明确故障恢复判据处理，不忽略正常场景的错误。另有三次被后续修订替代的取消运行。

## 查看和复现

先验证包SHA，在独立目录查看证据，不覆盖正在工作的工程：

```sh
sha256sum evidence.zip
python3 -m zipfile -e evidence.zip /tmp/kws-longflow-evidence
```

实际重跑建议使用本版本标签的独立checkout，再从证据包恢复两个fixture目录：

```sh
unzip -n /path/to/evidence.zip 'build/kws_v3/stream_pcm_r2/*' 'build/fullsoc_real_vb31_20261108/*' -d /path/to/clean-checkout
```

进入该checkout，按 [运行说明](../../scripts/fullsoc/README.md) 经LSF提交。使用新的输出名；归档不含work库，重跑时不传历史`--reuse-library`。报告内的绝对目录属于执行现场，迁移机器时需替换为本机路径。

C工具链为xPack GNU RISC-V Embedded GCC 10.2.0-1.2，RV32IMC/ILP32；发行包SHA：`d72bdcd1eee41dc5a208a8a03976b70d014510deb5890c9e8738e804ba23f985`。[官方发行说明](https://xpack-dev-tools.github.io/riscv-none-elf-gcc-xpack/blog/2021/11/11/riscv-none-embed-gcc-v10-2-0-1-2-released/)。现场已安装在`/home/xxypro/xyxue/Members/srpeng/kws_toolchains_20261108/`，通过`--gcc`显式指定，不依赖修改系统PATH。

源/模型依赖按各次报告与validation_inputs辨认。包中同时包含旧失败输入与最终输入，不应把它们混合成一套新测试。Git文本换行规范可能与当时原字节不同；核对历史SHA时使用归档中的原始快照。

## 验收边界

使用JTAG fastboot预装代码和只读测试数据，实际CPU执行全部NPU控制及结果事务；使用原仿真SRAM、内部供I2S时钟和Macro数字模型。不是板级Flash/ROM启动、实体Macro或物理签核。

环满会结束会话，ACK后重启重新warmup，不能视为无损续接。最长单会话3秒，不是小时级耐久测试。唤醒词、阈值和去抖尚未确定，本轮按用户选择只验收流式功能。

完整解释见 [验收说明](../../docs/architecture/kws_fullsoc_longflow_acceptance_20261108.md) 和 [版本记录](../../docs/versioning/versions/kws-fullsoc-longflow-r1-20261108.md)。
