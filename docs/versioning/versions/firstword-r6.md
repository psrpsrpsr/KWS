# 首报训练 A/B 与复验

父研究提交 5a31494。训练从追加 220 步整数模型和对应的恢复模板重新初始化优化器。复用固定 FE、部署模型量化格式、10 帧延迟确认和 15 帧重新允许提交的规则。等量开发集每词 20 条，新盲测集每词 100 条。每条语音的分母保留无动作样本。数据来自 GSC v0.02（Pete Warden 及贡献者，CC BY 4.0），使用增益调整、安静或合成背景。不同录音可能属于历史留出说话人，当前三个分区之间按人和 PCM 分离。

```powershell
$p='scripts/research/firstword_r6.py'
python -B $p expand
python -B $p data balanced
python -B $p data blind
python -B $p score train 220
python -B $p examples
foreach ($arm in 'A','B') {
    python -B $p fit $arm
    foreach ($n in 150,300,600) { python -B $p score balanced "$arm$n" }
}
foreach ($n in '220','60') { python -B $p score balanced $n }
python -B $p select
$lock=Get-Content -Raw docs/verification/firstword_r6/lock.json | ConvertFrom-Json
foreach ($n in '220','60',$lock.A,$lock.B,('A'+$lock.main.Substring(1))) { python -B $p score blind $n }
foreach ($action in 'audit','report','finite') { python -B scripts/research/report_firstword_r6.py $action }
```

从归档恢复后直接从 score 开始可复验导出模型。批量等待统计按理想十条通知的源帧时间差估算，未涵盖固件调度、FIFO 压力与超时提前中断。未进行板级中断延迟测量。

独立验证 B300 为 829/1000，220 步为 828/1000，+60 步为 840/1000。相对 220 步修复 30 条、损失 29 条。B300 单段整数 Top-1 为 2914/3081。理想十条通知的 P95 额外源帧等待为 90 ms。归档 SHA-256 为 `9b479eb4d1f3f1a5a3f44a971678225f08a50fec87826234b4b55b35d79039d9`。抽查 22 条模板恢复训练输入，更新前的 38,280 个整数分数逐值对齐。首次确认窗口边界通过每条评估会话与原解码器交叉核验。
