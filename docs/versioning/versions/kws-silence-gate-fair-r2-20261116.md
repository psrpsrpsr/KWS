# KWS 静音门控公平对照软件研究 R2

日期：2026-11-16。产品仍为V3，部署身份仍为VB31/VP31。本轮新增软件研究、测试、报告与恢复资产，不训练、不修改部署模型或RTL、不推送远端；R2不是新的硬件或数值ABI版本。

## 固定身份与范围

- BN/ReLU、stage通道8/8/16/16、12类；固定16kHz PCM16、480点Hamming窗、hop160、512点FFT、40维A8；ABI2 W8A8、signed RNE与饱和次序保持。
- Image SHA256：`855328fb6ecd5e43c7ed2d75d1f4e83b9f477aa84a031dbe6796af72f3b08f22`。
- Canonical bundle SHA256：`dae2cfa09e673610fca82c9d4717ffae0761b2f59b89ef73f476c4a599ae4a35`。
- Stream schedule SHA256：`f19e76d99006fb55c6ea7f820137c20303fd01d2df047d7362b5567b679a3689`。

[完整研究报告](../../verification/kws_silence_gate_fair_r2_20261116/README.md)；[计划完成状态及后续建议](../../plans/kws_silence_gate_fair_r2_20261116.md)。

## 实验与主要结果

验证60个B、测试200个B各五种条件，共300/1000个关联连续PCM case。两split的speaker和PCM隔离，A/B分别校准干净活动RMS1024 counts，加入一／三秒纯零间隔和目标B SNR +20/+10/+5 dB共享背景。该受控校准不是部署FE中的新AGC，正式1300个输入均无削顶。旧gain1草稿的721项部分输入因前后词响度失配弃用并保留，未作为正式NN证据。

正式协议r3比较 `oracle_clip`、`fe_relative` 两分支，三状态freeze/reset/template与hold0/20/50/100，加共同baseline，每case共25组。三状态每列严格共享mask，原static仅作附录。相对FE规则复用既有起始背景q99规则，依赖初始2.4秒背景先验；oracle使用完整clip标注，不是可部署人声检测器。全部cell保留，不按测试结果挑选。

| 结果 | 数值与限制 |
|---|---|
| 正式全测试基线 | A924/B910，A/B错误事件219/252；1000个case复用200个B及部分A，不是1000个独立样本。 |
| 正式oracle H50模板 | A922/B903，额外A/B漏检2/11，NN实帧更新减少36.75%；H50只保留49个低帧。 |
| 事后oracle H51模板 | 对全部300/1000例另跑，保留50个低帧。测试A924/B905，额外A/B漏检0/9、另新增4个B检出；不能称无损或新盲测。 |
| 三秒纯零组H51模板 | 200例A191/B185、B错误事件46，与该组基线一致，NN更新减少39.37%；同H51冻结B错误事件220，H100冻结48。仅该受控oracle条件支持模板候选。 |
| 实际FE H100冻结 | A924/B910，但仍有4个基线成功B变失败及4个新增检出，B错误事件260高于基线252。净检出相同不等于无损。 |

本轮全条件没有非基线策略通过“无额外A/B漏检且两窗口错误事件均不超基线”的描述性筛选，亦未做统计非劣或产品误唤醒验收。噪声下模板恢复仍有退化，历史模型训练重叠未排除，R1语料已用于开发分析。

预存模板与每次重新计算217帧是不同实现。保守快照载荷为完整state9676 B加GAP寄存器128 B，一次源读9804 B、目标写9804 B，另有元数据／协议开销。完整A→静音→B周期，H51模板比H100冻结少49个NN更新；该逻辑字节比较不包括实际SRAM端口事务、FE／DMA、retention、电源／时钟恢复和每次访问能量，不能换算成实测mW或确定硬件最优策略。

## 实际检查、失败与恢复

- 8项公平门控／时序测试、8项成本／启动与PackedStream逻辑读写核对、4项质量分析测试，共20项软件检查通过。
- 离线静音状态运行217帧后，将快照装入另一认证实例，再接100帧fixture；6900个算子列、logits、GAP、metadata及最终状态一致。该证明不代表217个硬件时钟或已实现状态装载接口。
- 测试四片各250项，严格ID并集1000；验证初始进程异常退出，原123项完整partial和无PASS状态保留，按固定缺失ID恢复177项并合并300项。每case的路径/hash、模型／协议及全部cell核对通过，没有按结果排除样本。
- H51定时补充使用独立事后协议，在全部验证与测试case上检查，三状态共享mask、baseline逐例重算一致；主r3数据和源码不覆盖。
- 新归档21个分卷保存5521项资产：原始618,789,409 B，ZIP合计439,151,452 B。新目录恢复5521项后，`test_0000_zero_gap3` 的baseline、oracle H50冻结／重置／模板以及实际FE H100冻结共五条路径的logits、valid、active逐位重放一致，认证模型SHA不变。具体身份与证据见[closure](../evidence/kws-silence-gate-fair-r2-20261116/closure.json)。
- 独立只读复核21个ZIP及5521个归档payload／新目录恢复文件，逐SHA相等且无重无漏；结论已记录在同一closure中。

这些是软件数值、方法及恢复检查，不是新RTL仿真PASS、训练精度改善、实际功耗或板级签核。保留弃用数据、草稿协议、异常partial、恢复ID清单、分片、完整预测和诊断过程。

## 保存与复现

归档入口为 `releases/kws-silence-gate-fair-r2-20261116/`，[index](../../../releases/kws-silence-gate-fair-r2-20261116/index.json)列明21包并集、数量和压缩包SHA。源脚本、测试和报告由本轮Git源码保存；旧releases与tags保持不动。

在项目根执行；NebulaCore中先进入 `targets/nc_a0_single_macro/`。使用新检出或确认目标文件一致，恢复工具拒绝覆盖不同字节，不清理用户工作：

```powershell
Get-ChildItem releases/kws-silence-gate-fair-r2-20261116 -Directory -Filter part-* | ForEach-Object {
  python -B tools/kws_revision_archive.py verify --archive-dir $_.FullName
  python -B tools/kws_revision_archive.py restore --archive-dir $_.FullName
}
python -B -m unittest tools.test_kws_silence_fair tools.test_kws_silence_cost tools.test_kws_silence_fair_analysis -v
python -B tools/kws_silence_fair.py --manifest build/silence_gate_fair_r2_20261116/data_r2/test_manifest.json --split test --output build/kws_silence_fair_replay_new
python -B tools/kws_silence_fair_exact_tail.py --manifest build/silence_gate_fair_r2_20261116/data_r2/test_manifest.json --split test --output build/kws_silence_exact_tail_replay_new
```

两条重跑命令必须使用新的输出目录。事后H51重放会核对原正式case／trace索引与baseline，因此需先完整恢复归档。受控输入、canonical与compile_r2镜像随归档保存；当前整数FE系数、软件执行器及 `stream_r1` fixture沿用源码树。重放不依赖原始完整GSC目录；从原库重新选择／生成数据仍需其源路径。

源音频Google Speech Commands v0.01的CC BY4.0许可及选择资料随既有输入保存，幅度校准、混合及拼接变换由研究脚本与数据协议记录。本轮未授权训练或硬件改造，下一步仅建议比较“模板＋约半秒收尾”与“冻结＋约一秒收尾”的软件微调候选，不能据本文自动启动。
