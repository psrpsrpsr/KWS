# 当前部署模型静音门控软件研究 R1

日期：2026-11-11。产品仍为V3，部署身份仍为VB31/VP31；新增软件研究工具、测试、报告与证据归档，不改变RTL或模型资产。

## 范围与结果

- 固定BN/ReLU、8/8/16/16通道、40维固定Hamming FE、ABI2 W8A8；认证image SHA为 `855328fb6ecd5e43c7ed2d75d1f4e83b9f477aa84a031dbe6796af72f3b08f22`。
- 300条源语音（验证70/测试230）和4个背景源，实验split之间speaker/PCM不交叉；历史checkpoint训练重叠仍未排除。
- 连续PCM主实验228个验证、760个测试关联case，另有FE、延迟入睡、背景、unknown、相对背景探索和历史替换检查。多个条件重用源语音，不能称988个独立样本。
- 固定能量阈值在真实背景下几乎不休眠；简单冻结增加旧词残留，合法重置增加冷启动漏检。相对背景core减少21.04%真实NN帧更新，但未证明无损或物理节能。
- 三秒纯零间隔40例，hold100的检出40/40、错误事件4，与基线相同，实帧更新减少25.51%；仅为后续候选，不外推真实设备。

[完整研究报告](../../verification/kws_silence_gate_sw_r1_20261111/README.md)；[计划状态](../../plans/kws_silence_gate_software_r1_20261111.md)。

## 实际检查

- 连续FE：零/低幅/满幅63帧与独立标量参考一致，chunk划分一致。
- 加速NN：897408个中间值零差异；baseline/freeze/reset logits与PackedStream逐位一致。
- 5项执行器定向测试及4项因果门控/有效事件测试通过；模板边界、冷启动和不重发旧结果覆盖。
- 延迟入睡hold20在228/760例的mask/logits/valid/指标严格复现；追加相对背景分支988例复用baseline指标重算一致。
- 304个选择音频文件SHA再次核对，原始run源快照与源SHA一致，逐例trace数量与报告一致；当前部署image SHA未变。
- 新归档5个分卷保存4009项资产，逐ZIP与逐文件SHA校验；新目录恢复4009项后，四策略logits/valid和门控mask重放零差异，见本版evidence中的[closure记录](../evidence/kws-silence-gate-sw-r1-20261111/closure.json)。被源SHA绑定的CRLF研究脚本由Git属性保留原字节。

这些不是新RTL PASS、训练精度改善、SRAM读写功耗测量或产品误唤醒验收。没有微调；相对背景追加为重复测试的探索性分析，假定初始2.4秒无人声。

## 保存与恢复

新归档为 `releases/kws-silence-gate-sw-r1-20261111/`。包含全部研究输入/派生证据/成功失败与弃用记录、选择音频及其原许可、当前canonical和编译镜像、原clean数据清单；源代码由本次Git提交保存。分卷并集与数量见 `index.json`。

从项目根目录执行；NebulaCore中先进入 `targets/nc_a0_single_macro/`：

```powershell
Get-ChildItem releases/kws-silence-gate-sw-r1-20261111 -Directory -Filter part-* | ForEach-Object {
  python -B tools/kws_revision_archive.py verify --archive-dir $_.FullName
  python -B tools/kws_revision_archive.py restore --archive-dir $_.FullName
}
python -B -m unittest tools.test_kws_silence_stream tools.test_kws_silence_policy -v
python -B scripts/research/kws_silence_experiment.py --split test --config build/silence_gate_r1_20261111/gate_config_r1.json --output build/kws_silence_replay_new
```

恢复拒绝覆盖不同字节，冲突时使用新检出，不清理用户工作。`stream_r1` fixture及FE系数来自当前Git树；归档保留必要canonical与compile_r2 image，不要求外部原始GSC路径即可重放选择样本。数据选择脚本如需从完整源库重新选样，仍依赖原GSC目录。

源GSC v0.01为CC BY4.0，原LICENSE和README随选择音频保存；研究脚本记录缩放、混合、拼接变换。旧releases与tags保持不动；本轮仅本地提交，没有远端推送。
