# Flash 冷启动和 UART/PER 整机验证 R1

本目录保存独立审计、原始运行证据归档和主机驱动测试结果。数据解释及问题单在项目 [版本验收报告](../../docs/versioning/versions/kws-flash-uart-wake-r1-20261129.md) 和 [问题记录](../../docs/verification/kws_flash_uart_wake_20261129/issues.md)。

基础验证源码来自 [STR1 ABI 1.2 版本归档](../kws-str1-compact-uart-cov-r1-20261124/README.md)，启动 ROM 采用 [Flash M1 修正版](../../docs/versioning/versions/kws-flash-cold-boot-bringup-r1-20261124.md)。各作业的 report.json 内有实际源码及 fixture 指纹。证据包记录所有轮次的日志、确切测试台、固件 SREC、Flash 镜像、UART 捕获、原生 UCDB 和补丁。最终验收选择的作业目录见版本报告。Python 3.6 的首版后处理错误保留在原报告，复核程序另外输出审计结果。

服务器目录为 `/home/xxypro/xyxue/Members/srpeng/kws_v3_soc_merge_20261116_r1/flash_per_20261129_r1/`。在该目录运行的独立审计需要原始长录音回归的 UART 字节作为 F2 的配对参考。新检出中的提交入口为 `scripts/fullsoc/submit_lsf.py`，冷启动用 `--flash`，门控场景用 `--wake-pattern 1..4`。使用运行报告的 arguments 恢复各项参数和输入。
