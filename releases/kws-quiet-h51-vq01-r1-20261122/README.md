# VQ01 静音模板实验构建 R1

`model/` 保存冻结的训练与留出数据、两组微调参数搜索、选定 VQ01/PQ01 模型及编译调度、模板、整数回放、官方有限分类和固定门限选定证据。`rtl/` 保存特征与 PCM fixture、可复核的 EDA 日志、命令及失败记录。两个归档按各自清单验证和恢复。

候选镜像路径为 `build/kws_quiet_h51_candidate_r1_20261122/image/model_image.bin`，SHA-256 为 `c81c8decb9983364ef1d70c817dc068f4fe4d989061c252073ec94c8e5407cb7`。调度与模板同在该目录的 `stream/`。`build/kws_quiet_h51_freeze_sw_only_20261122` 只用于同预算软件对照。

连续数据由 Google Speech Commands Dataset v0.01 的录音裁剪、缩放、混合而来。原始署名及 CC BY 4.0 许可保存在 `build/qh51_release_meta_20261122/`。

[可复现命令和构建配置](../../docs/versioning/versions/kws-quiet-h51-vq01-r1-20261122.md) · [实验报告](../../docs/verification/kws_quiet_h51_vq01_r1_20261122/README.md)
