# VQ03 整机 CPU 验证 R2

基线提交 `416028bb0fa36d1ba1522f10b3b403699c0e2f37`。保留 R1 的运行故障证据；修订固件后，Questa 真实 CPU 的持续监听和有限验收两个整机用例均通过。数据通路、模型和静音模板沿用 R1。恢复包包含 21 个校验对象，包括 ELF/SREC、整机日志、报告和编译检查。

[测试设置与实测结果](../../verification/vq03_fullsoc_cpu_r2/README.md)
