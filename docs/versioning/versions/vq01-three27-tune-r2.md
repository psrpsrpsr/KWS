# 三帧/27 十词续训：版本与复验

独立验证的按时首次认对数为原始 VQ01 214/400、120 步起点 230/400、追加 300 步 203/400、偏召回追加 360 步 248/400。两个候选均未达到 254/400。归档通过 2,377 项资产哈希与工作区一致性检查，归档 SHA-256 为 `ec17fba2216f330030c4d78defe8456e2a9a19523d28a9205f83b088bbd8d7eb`。三项事件读出单元测试通过。

父提交为 `92ee1e0`。训练起点为上轮追加前 120 步的整数镜像，SHA-256 为 `8949e2019d1639caf8aaedba0e8032be83372fee02b0d8324880b01d6716c3f4`。原始 VQ01 作为质量对照，使用相同前端、静音门控与三帧事件程序。继续学习包括所有卷积和可学习模板，重新初始化优化器。在首个训练恢复片段上，更新前的模型逐值复现起点的 960 个整数分数及全部模板码值。

按父版本恢复 R5 分区、VQ01 和 120 步候选、官方单段校准/测试缓存。以下为从归档检查点复验的命令，训练和数据构造不必重复。

```powershell
python -B tools/kws_revision_archive.py restore --archive-dir releases/vq01-three27-tune-r2
python -B scripts/research/continue_vq01_three27.py dev 120
python -B scripts/research/continue_vq01_three27.py dev 300
python -B scripts/research/continue_vq01_three27.py dev 600
python -B scripts/research/continue_vq01_three27.py dev 180
python -B scripts/research/continue_vq01_three27.py dev 360
python -B scripts/research/continue_vq01_three27.py lock
$chosenStep = (Get-Content -Raw docs/verification/vq01_three27_tune_r2/lock.json | ConvertFrom-Json).chosen.model
python -B scripts/research/continue_vq01_three27.py test vq01
python -B scripts/research/continue_vq01_three27.py test parent
python -B scripts/research/continue_vq01_three27.py test $chosenStep
$efficacyStep = (Get-Content -Raw docs/verification/vq01_three27_tune_r2/lock.json | ConvertFrom-Json).efficacy.model
if ($chosenStep -ne $efficacyStep) { python -B scripts/research/continue_vq01_three27.py test $efficacyStep }
python -B scripts/research/report_three27_continuation.py
```

从头训练时使用隔离目录，依次运行相同入口的 `mine`、`stress`，再分别运行 `train`、`train_recall`。偏召回分支在首阶段开发结果之后加入，两分支从同一 120 步导出起点开始。补充独立数据的入口为 `data`，需要原版 Speech Commands v0.02。新测试录音源于 Pete Warden 和贡献者的语料，采用 CC BY 4.0 许可，对声音实施音量调整和构造会话混音，背景为可复现的合成稳态噪声。独立打包校验和官方单段成对测量入口为 `python -B scripts/research/report_three27_continuation.py check`，输出到尚不存在的有限测试输出目录。见[报告](../../verification/vq01_three27_tune_r2/README.md)与[协议](../../verification/vq01_three27_tune_r2/protocol.md)。
