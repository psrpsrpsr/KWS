# 静音恢复 R3 软件实验的恢复与复验

父提交为 `6f609a40dfa47be3fb0688ac1032178531f7a899`。固定基线使用 VQ01 镜像 `c81c8decb9983364ef1d70c817dc068f4fe4d989061c252073ec94c8e5407cb7`。起始权重来自 R2 后段固定模板种子 97，镜像为 `5875f79cef946eba374be77e99edfd00e3410bbca35f70596285f497c391d102`。

在独立检出的项目根目录运行以下命令。G1 提供训练校准和官方有限样本资源，VQ01 和 R2 提供基线和起始候选。R3 的数据归档包含定点 FE 特征、PCM、标注、来源及分区审计。实验归档保存阶段参数、导出和评估证据。

```powershell
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-v3-model-g1-20261028
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-quiet-h51-vq01-r1-20261122/model
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-quiet-joint-r2-20261123
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-quiet-frames-r3-20261124/data
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-quiet-frames-r3-20261124/experiment
python -m zipfile -e releases/kws-quiet-frames-r3-20261124/run_source.zip .
```

最后一行在独立检出的目录恢复训练器与评分器运行时的原始字节。Windows 运行文件的换行与 Git 规范化的 LF 有差别。已验证包内两文件与 Git 内容归一化后相同，其原始字节 SHA 分别符合训练记录和盲测锁。数据与实验归档共 4,368 项，已校验并恢复至空目录。

训练入口为 `scripts/research/train_kws_quiet_r3.py`。归档的 `build/kws_quiet_r3_training_20261124/run.py` 记录分类头、后段、对照和双种子的全网调用；再次训练应指定新的输出目录。训练只读 train 与 calibration，开发回放用 `evaluate_kws_quiet_r3.py --split dev`，盲测入口要求模型、模板、协议与数据锁一致。历史分数的诊断模式只接受已知 R2 留出集 SHA。完整评估储存有符号分数和 valid，休眠位置的存储填充值不参与评分。

第一次数据生成发现一个没有可测语音能量的 eight 录音。最终生成器在选样时提前检查能量支持并按原排序补录，该样本的路径、失败记录与最终分区一起归档。软件核证和结果见[实验报告](../../verification/kws_quiet_r3_20261124/README.md)。
