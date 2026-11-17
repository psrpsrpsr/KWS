# V3 SoC 合并最终源码整机证据 R1

2026-11-17。最终源码六组原生Questa真实CPU及共同golden门控对照通过，9个会话、705条固件检查记录。产品仍为V3/VB31/VP31/ABI2/STR1 1.1。恢复标签 `kws-v3-soc-merge-fullsoc-r1-20261117`；旧提交、标签和11月16日release保持。

| 文件 | 内容 |
|---|---|
| evidence.zip | 最终六组、此前失败/中止、仲裁微测、软件后处理、固件/日志、共享输入原包与补丁、报告及逐页QA图 |
| source_snapshot.zip | 本轮最终验证源码及报告/证据辅助脚本共20项；不是完整生产工程 |
| manifest.json | 每个ZIP成员的来源、字节数、SHA，以及两个归档SHA |
| summary.json | 采集范围、失败/成功原状态和成员集/SHA/CRC检查结果 |
| verification.json | 新目录独立解包及六组冻结输入字节重建校验；不代表重跑RTL |
| verify_release_restore.py | 本次独立恢复检查脚本，要求其新恢复目录尚不存在 |

evidence.zip中 `runs/final/` 为最终六组，`runs/prior/` 保留r1/r2/r3与新旧仲裁微测，`runs/postprocess/` 为软件正反例和最终汇总。失败、中止和mock软件自测的passed字段均保留原义，不能当作新的RTL通过。work仿真库和波形缓存不归档。

`extras/` 中集中保存原始2040文件源码包、两套共89项fixture，以及r1/r2/r3/r4逐版精确补丁和manifest。最终源是917a原包叠加完整r4补丁；r1/r2/r3用于恢复对应失败输入，不能连续叠加这些互有重叠的补丁。源码/fixture没有在每个run中重复存一份；每组1199项source、43或46项fixture及执行输入的SHA已与共享包逐项验证。`manifest.json`可按文件名定位每个编号extras成员。

最终正常48k三组各199条：门控开/关batch10结果IRQ各20次，batch1为199次；20k拒绝后24条及327等待周期通过；16槽满环与新会话恢复24→18→18通过；batch10+timeout100 SYS周期为24条/24次通知。开启组CLOSED内36864394 SYS周期、95999个串行word和19次IRQ ACK，关闭组三项0。结果IRQ、终态IRQ、ISR和WFI分别统计。

详细说明见 [总结报告](../../docs/verification/kws_v3_soc_merge_fullsoc_r1_20261117/README.md)、[Word](../../docs/overview/KWS_V3_SoC_merge_fullsoc_report_20261117_R1.docx)与[版本记录](../../docs/versioning/versions/kws-v3-soc-merge-fullsoc-r1-20261117.md)。同SREC/共同golden/CPU完整字段检查构成一致性证据，没有独立actual-payload dump。JTAG启动包含真实串行sanity/DMI，批量SREC通过真实debug总线加速预载；CPU真实执行模型、任务及结果校验。

## 恢复与复核

在新worktree检出恢复标签，不重置/清理有用户改动的主工作区。先用manifest核验两个ZIP的整体SHA、成员集、大小、逐项SHA和CRC，再解压到新目录RESTORE。原包与patch也各自有archive和成员SHA；不要只凭文件名判断版本。

验证脚本位于解压后的 `sources/evidence_helpers/build/fullsoc_20261117/verify_and_restore_inputs.py`。以下LOCAL_PYTHON使用Python3.10或以上：

```text
LOCAL_PYTHON VERIFY_SCRIPT --assets RESTORE --runs RESTORE/runs/final --out NEW_VERIFY.json
LOCAL_PYTHON VERIFY_SCRIPT --assets RESTORE --runs RESTORE/runs/final --out NEW_ON.json --restore-run merge_gateon_real48k_r4 --restore-out NEW_GATEON
LOCAL_PYTHON VERIFY_SCRIPT --assets RESTORE --runs RESTORE/runs/final --out NEW_OFF.json --restore-run merge_gateoff_real48k_r4 --restore-out NEW_GATEOFF
```

该检查会验证共享包全部成员，并重建source/fixture字节、核验执行文件及成功run的日志摘要；恢复选项把它们写入新run目录，不改历史report中的服务器路径。之后在标签检出工程中，用 `scripts/fullsoc/compare_soc_merge_runs.py --gate-on NEW_GATEON --gate-off NEW_GATEOFF --out NEW_COMPARE.json --expected-result-irqs 20` 可复核共同golden证据链。恢复编译本身需要匹配的Questa/UVM/GCC与许可证；归档不包含EDA程序或可复用work库。

真实重新仿真请用 `scripts/fullsoc/submit_lsf.py` 新建输出目录，参数按各run的submission.json与fixture_config.h；不复用本次失败或旧库。使用隔离恢复目录，输入包/旧release不可覆盖。重现Word需对应中文字体及渲染环境；QA图和document_visual_qa.json仅用于内部版式复核。

本轮不含板级BSP/实体Macro/ICG、物理CDC/RDC/STA或mW签核；旧静态未闭合项保持。未推送Git远端。
