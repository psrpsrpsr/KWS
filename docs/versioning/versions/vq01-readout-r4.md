# 一秒首次响应软件评估

起点为配对 +60 步软件模型，父研究提交 `a234102`。三帧和短窗沿用既有事件读出实现。候选规则仅使用量化分数、帧有效信号与计数器。延迟读出保存 12 个有符号累加器、观察计数、释放计数与一次提交状态。开发集扫描包括三帧/4、10、27，8/20 帧滑动累计及 10/25/45 帧延迟确认，各累计系列比较门限 3/6/10/16/27。评价时限为标注词尾后 1000 ms，遇下一条语音起点即切换事件归属。固定门控与 NN 有效输出周期。

恢复父版本依赖后使用下列命令。训练折归档和开发集沿用 R5，独立集只在规则和检查点锁定后进行评分。

```powershell
$script = 'scripts/research/readout_one_second.py'
python -B $script data
python -B $script extract dev
python -B $script extract train
python -B $script sweep
python -B $script train
python -B $script stage 60
python -B $script stage 180
python -B $script lock
$step = (Get-Content -Raw docs/verification/vq01_readout_r4/lock.json | ConvertFrom-Json).tuned
python -B $script test parent
python -B $script test $step
python -B scripts/research/report_readout_one_second.py
```

使用已归档特征和模型时跳过 data 与 train。三项延迟确认边界用例覆盖提交阈值、持续音、重新允许同词、无效帧和词表外竞争。新录音来自 Pete Warden 等贡献者的 Speech Commands v0.02（CC BY 4.0），经过增益调整及构造背景混音。[结果与计分明细](../../verification/vq01_readout_r4/README.md)。

主候选开发集预锁定为原 +60 步模型，独立录音 329/400 按时首次正确且每条只提交一次，词表外触发 225/800。追加 180 步对照为 333/400、228/800。新集 220 位说话人，资格核验排除历史使用的源 PCM 和训练/开发说话人。六项读出测试通过，归档 955 项资产工作区哈希一致，SHA-256 为 `6eb404b9304ddb321c29c6feb9b779bfc250b54a78284813b0327a120398c2ce`。
