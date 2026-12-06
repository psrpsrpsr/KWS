# 公开关键词识别指标与本项目的可比范围

| 场景 | 公开指标及数字 | 与本项目的对应关系 |
|---|---|---|
| 预切好的十二类单词 | MatchboxNet-3×2×64 在 Speech Commands v2 十二类任务上报告 98.19% Top-1（五次平均）。 | 本轮额外测量候选在本地 v0.01 官方 3,081 条单段录音上的 Top-1。版本、训练资料及 unknown/silence 组成不同，两项数值可作参考。连续会话的首次上报失败不能用这项数字估计。[原论文表 4](https://www.isca-archive.org/interspeech_2020/majumdar20_interspeech.pdf) |
| 一直监听的端侧芯片 | MLPerf Tiny 传统 KWS 的质量线为 90% Top-1，再比延迟、能耗。流式任务为 20 分钟、50 次 Marvin，最多 7 次漏检即至少检出 43/50（86%），同时考核误触发，并关注词尾一秒时间窗、占空比和功耗。 | 我们同时面对十种命令，并要求第一次提交的类别正确。时间约束接近。当前软件时延可以比较量级，板级占空比和功耗需要同一负载实测。[MLCommons 基准说明](https://mlcommons.org/2025/09/mlperf-tiny-v1-3-tech/) |
| 商用唤醒词引擎 | Picovoice 在背景说话声、10 dB SNR 下固定每 10 小时一次误触发来比较各引擎；厂商报告自身检出率超过 97%。 | 我们的独立集合成背景为安静或 +24/+36 dB，词表外指标按段统计。十命令首报正确率不能换算为同误报预算下的唤醒词检出率。[测试方法](https://picovoice.ai/docs/benchmark/wake-word/) · [厂商数字](https://picovoice.ai/docs/faq/porcupine/) |
| 终端声学验收 | Alexa 设备的声学测试关注正确唤醒、误唤醒以及远场声学处理。 | 本项目目前验证为数字 PCM/整数模型。面向产品还需用麦克风、实际距离、混响和连续背景测量。[Amazon 设备认证说明](https://developer.amazon.com/en-US/blogs/alexa/device-makers/2023/08/acoustic-certification-alexa-august-2023) |

本轮模型按十命令流式首次正确数选择，打平才比较确认时延。重复上报和词表外事件作为观察值。对外若要报告与其他系统的流式首报差距，需要相同连续录音、相同命令表、相同计分时限与误报工作点。

同版本 12 类的另一个参考是 NVIDIA OpenSeq2Seq。在 Speech Commands v1-12 上，它报告 Jasper-10×3 的测试 Top-1 为 96.2%，ResNet-50 为 96.6%。这些是整段模型，数据预处理和抽样采用作者的实现；差值用于判断量级。[NVIDIA 实验表](https://nvidia.github.io/OpenSeq2Seq/html/speech-commands.html)
