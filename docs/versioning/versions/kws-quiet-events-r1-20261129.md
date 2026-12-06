# 冻结模型的命令事件回放 R1

研究父版本为本地 R5 提交 `4f38ea1`。本次只增加软件输出判决、评分、独立测试数据与实验记录，沿用 VQ01 和 R5 的三个已冻结镜像和静音模板。部署版本、ABI 和 RTL 均沿用原版本。预登记的开发锁 SHA-256 为 `7647c6d390d771c92e03095f368ca503c6654a27a1987014b97f2de9379e8afa`。新集 242 个会话的 PCM/FE NPZ 为 `953151465b1d40e77f07384a7bd935ff4f22b4ce39b91a5dbf30e12e85d86483`。协议、软件评价器、开发分数和各个模型镜像的完整身份均在锁及归档清单中。

## 恢复与重放

使用 Python 3.13、NumPy 2.4.2，在项目根目录执行。归档带有三套分数、验证清单和新集本身，事件对比无需重算神经网络。以下工作目录独立于已归档的结果。

```powershell
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-quiet-events-r1-20261129
python -B scripts/research/evaluate_kws_quiet_events.py dev --output build/kws_quiet_events_repeat_20261129
python -B scripts/research/evaluate_kws_quiet_events.py historical --output build/kws_quiet_events_repeat_20261129
python -B scripts/research/evaluate_kws_quiet_events.py fresh --output build/kws_quiet_events_repeat_20261129
python -B build/kws_quiet_events_r1_20261129/independent_qa.py historical
python -B build/kws_quiet_events_r1_20261129/independent_qa.py fresh
python -B -m unittest discover -s tests -p test_kws_quiet_event_readout.py
```

新集的原始语音来自 Speech Commands v0.02，许可和出处见[归档说明](../../../releases/kws-quiet-events-r1-20261129/README.md)。从 PCM 以下重新生成可复用 [R5 资源恢复步骤](kws-quiet-pairs-r5-20261124.md)和原版 v0.02 tar.gz，执行 `python -B scripts/research/prepare_kws_quiet_event_holdout.py data --output build/event_fresh_repeat`，再执行同入口 `scores --output build/event_fresh_repeat`。这一步会核对旧数据排除清单，重新导出三套权重固定的逐帧分数及独立打包校验。补充的 `coverage_review.py` 还读取 R5 的历史留出 FE/PCM 文件，可通过 R5 的 folds.py 恢复。逐例文档可用 `python -B scripts/research/summarize_kws_quiet_event_swaps.py build/kws_quiet_events_r1_20261129` 重建。

## 已验证范围

- 108 个开发配置，主/宽松合计 18 个锁定点；每套留出按模型、规则、门限去重后有 26 个配置。与不导入判决器和计分器的独立实现逐项核对两批回放、126 条逐例反向见证与开发选点。
- 历史三帧/4 与原脚本在三个模型的全部开发会话共 553,332 帧、1,459 个事件上一致。新增 3 项测试覆盖稳定规则、累计排序、睡眠边界、事件归属与时限。R5 原有配对及翻转测试也通过。
- 版本归档 57 个文件全部通过 SHA 校验。在新目录恢复全部文件，仅添加三个回放源码及协议，重新从开发选点开始评估，锁、开发全网格和两套留出共 12 个输出文件均与原始结果逐字节一致。
- 新集源身份相交为零，全部 242 段 PCM/标签逐条检查，各类型独立抽查一次 FE。独立整数打包模型在同一个真实恢复点核对三组各 1,392 个分值，全部一致。两套留出各自的全负曝光不足半小时，缺少全天自然人声和物理响应时间。见[结果与决策](../../verification/kws_quiet_events_r1_20261129/README.md)。
