# STR1 时钟扩展 R1 验收归档

Linux 权威工程：`/home/xxypro/xyxue/Members/srpeng/kws_v3_fullsoc_cpu_20261102`。

- acceptance_assets.zip：1389 项，源码、fixture、Questa 编译/仿真日志及固件；正常/STOP 和三轮接口测试通过。
- acceptance_manifest.json、verification.json：归档逐项 SHA/字节数、CRC、本地与 Linux 19 项补丁绑定的 LF 规范化一致性。
- before.zip / before_document_names.zip：远端修改前恢复备份；不要覆盖现有工作树直接解压。
- patch_manifest.json：最初安装时的 before/after 绑定；最终源码以 acceptance_manifest.json 为准（测试及版本生成工具有后续补充）。
- firmware_name_equivalence_linux.json：两项固件更名后与实际执行的 SREC 逐字节一致。
- lsf_jobs.txt：仅本任务五项作业的 LSF 记录；两项完整 SoC 作业均 DONE。
- windows_checks.zip：Windows 定向 RTL 和工具/C 回归，保留其当时源码，不冒充最后补充的 Linux 随机/复位用例。
- c_random_check.json：最终 C 时钟配置随机/逐位检查与源哈希。

线上 ABI 编码保持兼容，默认内部 SoC 供钟。永久外部失钟不伪造完成，恢复供钟或系统复位才能恢复。参考目录 pulp_npu_v3 不属于交付基线。

原来的 XSim fpnew 整机问题没有宣称修复；本轮 Windows 仅做接口/外设测试，整机由 Linux Questa 验收。没有 FPGA 整机综合/物理签核。
