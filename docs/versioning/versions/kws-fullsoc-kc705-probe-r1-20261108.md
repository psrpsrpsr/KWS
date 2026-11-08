# kws-fullsoc-kc705-probe-r1-20261108

本版本冻结一次失败的完整顶层 FPGA 综合试验，不是 RTL 功能发布，也不是 KC705 容量验收通过。

- 基线：Linux `kws_v3_fullsoc_cpu_20261102`，699 个显式源码在副本适配前哈希一致；include 从权威目录补齐。
- 目标：KC705 / xc7k325tffg900-2；CPU/FPU + SoC + FE + NPU + 验证用 Macro 数字模型。
- 隔离副本适配：外部时钟端口修正、ASIC pad 三态替代（不实现上下拉）、排除 DPI 测试台、补齐头文件、修正试验 wrapper。正式 RTL 不变。
- Linux Vivado 2021.1：L2 tc_sram 不匹配 BRAM 模板，Synth 8-3391，未完成。
- Linux Vivado 2023.1.2：同样报 RAM 异步复位推断错误，后续段错误退出 139，未完成。
- 不声称容量不足，也不声称整机能放下；没有 utilization / post_synth.dcp / 布局布线报告。
- 下一步：FPGA RAM/时钟/IO 映射与 Macro 数字等效核验收，再进行整机综合及层级检查。

报告：[完整说明](../../architecture/kws_fullsoc_kc705_synthesis_probe_20261108.md)。

证据：`releases/kws-fullsoc-kc705-probe-r1-20261108/evidence.zip`，3,161,310 B；SHA-256 `a50fb8b8e20464213e99a1dbe476f37518f6261fbec8b3fdb8b7e543781d7205`。包含 1036 项源文件/脚本/日志等及 final_manifest.json，保存全部 Linux 失败尝试和最终试验源码。压缩包中的绝对路径对应本次服务器位置，复用时需替换 Tcl/runner 根目录。Windows 许可证失败日志另存。

初始生成脚本按原样归档，后续 r4–r8 修正在证据包中；请使用最终 source 和 probe_r4.tcl，不要把初始生成结果当作最终构建入口。pad_functional_before_r7.sv 与 pulpissimo_before_r5.sv 用于审查试验修改。

仅本地归档提交，不推送远程，不修改既有 release。
