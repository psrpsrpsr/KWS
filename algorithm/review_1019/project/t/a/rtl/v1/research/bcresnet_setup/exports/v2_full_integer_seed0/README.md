# 全因果 BC-ResNet-1 整数参考网络

本目录可独立加载，不依赖训练源码、原始checkpoint或BC-ResNet浮点模型。Python 3.10、PyTorch 2.7.1、NumPy 2.2.6下验证。

- `network.json`：网络结构、定点规则、来源哈希和输入尺度。
- `tensors.npz`：仅整数数组，包括INT8权重、整数乘数/移位/偏移、SiLU整数查表。
- `integer_reference.py`：整数网络核心，CPU运行。
- `run_integer.py`：独立加载和推理入口。
- `golden_io.npz`：INT8输入与INT32输出样例，用于复核。
- `integer_verification.json`：实际执行张量类型审计、整数算术及Q/DQ对照结果。
- `integer_test_report.json`：完整官方测试结果；尚未生成时请查看`evaluation_status.json`。

独立运行：

```powershell
python run_integer.py --input golden_io.npz --output logits.npy
```

输入形状`[N,1,40,T]`、dtype INT8。输出为INT32 logits，实数比例为2^-20；分类直接对整数logits做argmax，无需转浮点。

整数核心不执行浮点神经网络算子。音频前端是外部浮点LogMel，随后按`input_feature_scale`舍入/截断成INT8。CPU卷积库将INT8范围的输入和权重符号扩展为INT32后做整数乘加，不是原生INT8加速内核；BN/SSN使用定点仿射，SiLU使用整数LUT，定点中间乘法使用有检查的INT64。不是全网所有张量均INT8，也不是NebulaCore ABI2部署镜像。

这份参考实现采用整段Q20中间张量，不能沿用之前流式INT8缓存版本的2616byte状态数字。整数近似与Q/DQ模型不保证逐位一致，最终准确率以本目录重新加载模型后的完整测试报告为准。
