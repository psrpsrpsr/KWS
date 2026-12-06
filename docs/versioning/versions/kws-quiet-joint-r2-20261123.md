# VQ02 静音唤醒联合微调 R2

基线提交 `a56ce36`，VQ01/PQ01 镜像 SHA-256 为 `c81c8decb9983364ef1d70c817dc068f4fe4d989061c252073ec94c8e5407cb7`。本轮训练后段卷积和静音模板，并按开发集触发全网卷积对照。软件候选使用 VQ02/PQ02。生产选项、模板对应关系和接口继续以 VQ01 R1 的 [部署记录](kws-quiet-h51-vq01-r1-20261122.md) 为准。

实验条件、逐组结果和质量边界见 [联合微调报告](../../verification/kws_quiet_joint_r2_20261123/README.md)。

归档 2,484 项文件已逐项校验并在空目录完整恢复。新留出评分以锁定的 VQ01 和五个 VQ02 软件候选为准，当前保留 VQ01 作为 RTL 联调基线。

## 恢复

在独立 checkout 的项目根目录恢复 [VQ01 实验版](../../../releases/kws-quiet-h51-vq01-r1-20261122/README.md) 的模型归档，并从 [G1 基线归档](../../../releases/kws-v3-model-g1-20261028/README.md) 恢复原始整数资源和训练校准缓存。R2 归档保存新增说话人隔离留出集、候选权重、模板、逐例结果和复现日志。

```powershell
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-v3-model-g1-20261028
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-quiet-h51-vq01-r1-20261122/model
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-quiet-joint-r2-20261123
```

## 再训练与整数导出

```powershell
$base = 'build/kws_quiet_h51_candidate_r1_20261122'
$data = 'build/kws_quiet_finetune_data_rapid_20261122'
$run = 'build/kws_quiet_r2_replay_learned_s31'
python -B scripts/research/train_kws_quiet_r2.py --dataset $data --baseline $base --anchor-cache build/kws_causal_fe_v1/calibration_r1/fixed_fe_features.npz --anchor-index build/kws_causal_fe_v1/data_index/calibration.json --arm learned --scope late --seed 31 --steps 240 --threads 2 --output $run
python -B -m tools.kws_quiet_candidate_export export-software --baseline $base --overrides "$run/tensor_overrides.npz" --quiet-feature "$run/quiet_feature.npy" --provenance "$run/training.json" --out-dir build/kws_quiet_r2_replay_model
```

固定模板组使用 `--arm fixed`，整数导出省略 `--quiet-feature`。全网卷积对照使用 `--scope all --lr 0.015`，两种模板分别重跑种子 31、59、97。实际训练配置和量化后的权重模板保存在每组 `training.json` 和量化文件中。

新留出集由归档中的 `build/kws_quiet_r2_fresh_holdout_generator.py` 生成，供持有 Speech Commands 原始录音的环境复核。`evaluate_kws_quiet_r2.py` 支持 `--lock-from` 绑定选型开发报告，重复 `--select` 登记对照臂，用 `--holdout-dataset` 绑定新留出集清单。回放要求同一份模型和模板身份。选型报告、锁定记录和实际留出回放均随本版归档。
