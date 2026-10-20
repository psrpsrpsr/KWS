# Teacher 低学习率分支训练计划

日期：2026-09-25。此计划在本轮训练结果产生前固定。

## 单一实验变量与预算

从已审计的干净 teacher epoch 9 最佳 checkpoint 分支，恢复其模型、AdamW 状态及 Torch RNG。模型结构、FP32前处理、manifest、batch64、train-only增强、weight_decay和梯度裁剪保持不变，只调整后续学习率计划。

固定12轮：首轮0.0003，cosine下降至第12轮0.00001；不根据中间结果临时延长或改变配方。沿用CPU2线程，不停止其他并行任务，也不修改外部训练仓库或RTL/UVM。

选择理由来自上一轮valid历史：最佳在epoch9，继续原学习率轨迹至epoch20没有稳定提升。因此先检验更早降低学习率的分支，而不同时改变网络、增强、损失等多项因素。这是待验证的假设，不保证精度一定提高。

## 验收标准

- 启动前校验完整父来源链；恢复后全部3080条valid必须精确重现2748条正确。
- 每轮完整遍历22056条train和3080条valid；12轮新增4140个optimizer step。
- 分支继承9×345=3105步，结束时实际optimizer step为7245，不是旧20轮6900步加4140步。
- 只按valid正确数择优，含round0原基线；平分取最早。无改善则保留原基线。
- 冻结本轮best后重复valid，logits逐位一致；浮点部署结构迁移在既定容差内一致。
- 保存源码/清单/checkpoint哈希、逐轮history、样本读取账本和最佳valid logits；独立审计重新统计选模与预测结果。

## 测试边界

这轮**不再次评估test**。此前87.61%仅属于此前冻结的epoch9模型，不能套到新checkpoint上。
test结果已经公开，后续实验是开发阶段，不重新宣称其为全新盲测。最终模型验收需另行明确封存数据或评估协议。

## 入口与产物

- [训练脚本](E:/24212020150/intern/achieve_memory/scripts/refine_kws_teacher.py)
- [独立审计脚本](E:/24212020150/intern/achieve_memory/scripts/audit_kws_teacher_refinement.py)
- [6项实验门控测试](E:/24212020150/intern/achieve_memory/scripts/test_kws_teacher_refinement.py)
- [本次运行计划](E:/24212020150/intern/achieve_memory/build/kws-teacher-refine-20260925-024412/plan.json)

旧训练报告SHA：`f1b04915c6fc874d61cbc29afa50572b7945fc4ee25ffc4786109d441ac04673`。
旧best checkpoint SHA：`99f97c2719317c2ba2fa0baf5342f1d0462e8c10d4034076bd671de42957ba53`。

## 训练后追加的单次统计诊断（执行前固定）

在本轮第7轮完成、尚未执行该诊断时确定：低学习率分支训练结束且审计通过后，固定采用它的 **last checkpoint**，仅重新估计BN/SSN运行统计，不更新任何可学习参数。不修改正在执行的12轮实验或其中的选模规则。

固定方法：全量22056条train随机顺序（seed240925），batch64，仅一次遍历，无数据增强、不使用标签做优化；整个模型eval，仅BN模块train，dropout关闭。重置BN统计后使用momentum=None累计批次统计平均。该估计器不是精确的全体样本合并方差，不能混称为精确总体统计。

BN默认在训练时更新运行统计、推理时使用这些统计；momentum=None的语义为累计平均，参见[PyTorch 2.10 BatchNorm2d说明](https://docs.pytorch.org/docs/2.10/generated/torch.nn.BatchNorm2d.html)。本地SSN内部也有BatchNorm2d，因此一并检查。

验收：先重现raw last的valid分数；校准后保存并重载candidate，valid logits逐位重放；浮点部署迁移通过既定容差；独立验证只有running_mean、running_var、num_batches_tracked变化，全部train恰好一次、test读取为0。比较校准前后valid，同时与原best比较，不能仅因优于last就声称超过原基线。

这是训练/推理统计偏差的诊断性实验，不预设会改善，不是额外的梯度训练或test评估。
