# Batch reset default 10 — 2026-11-11

用户明确要求硬件复位默认十条。abi2_kws_csr.sv将stream_batch_q复位值改为
32'd10，其他计数、超时、pending、使能和软件可配置语义不变。C原默认即10。

LSF 106864 / normal / asicskl19 / Questa：legacy、IRQ、writer、guard四组通过。
IRQ组233项检查，新增复位读回10、不配置门槛时第十条触发，然后显式配置1
重跑逐条通知场景。源码在sources目录冻结并逐项SHA复核，ZIP CRC通过。

证据：releases/kws-batch-reset10-r1-20261111/evidence.zip
SHA256：9f383ab50505f8416a0a93f9a446f69b58009cd86971aac6940368a33073c116。
Linux当前工程kws_v3_batch_irq_20261110已同步；本次未重跑完整SoC或静态CDC，
不能把昨日的整机PASS作为本次新增证明。旧release/tag未修改。

同时保存FIFO/整机CDC后续方案：docs/plans/kws_fifo_soc_cdc_closure_20261111.md。
该方案尚未全执行，功能测试通过不授权全模块豁免。当前70条静态诊断仍待关闭。
仅本地提交，不推送远端。
