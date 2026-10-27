# Hamming QAT 整数参考网络

测试结果：整数网络 **4627/4890 = 94.621677%**；QAT Q/DQ为94.539877%，FP32为94.867076%。
完整测试与混淆矩阵见integer_test_report.json，与QAT预测一致4882/4890条；不是逐位等价。

## 独立运行

本机验证环境：Python 3.10、PyTorch 2.7.1、NumPy 2.2.6。样例整数核心只需CPU，不需要CUDA、训练代码、音频或浮点检查点。

```powershell
python -B run_integer.py --input golden_io.npz --output logits.npy
python -B verify_package.py
```

输入为INT8数组[N,1,40,T]；输出INT32 logits，实际尺度2^-20。
golden_io.npz内包含8条真实音频特征对应的整数输入和期望输出。
verify_package.py检查文件SHA256、独立加载、golden逐位一致及运行时无浮点张量运算。

## 文件

- network.json、tensors.npz：网络结构、INT8权重、BN等定点系数和尺度乘子。
- integer_reference.py、run_integer.py：独立整数执行器和命令行入口。
- integer_test_report.json、test_predictions.json、integer_verification.json：完整测试和核验证据。
- evidence/qat：验证选定第18轮QAT权重、配置、20轮记录、校验和测试结果。best.pth为浮点主权重，供来源审阅，整数核心不会加载它。
- evidence/ptq：FP32重载结果和仅用960条训练样本拟合的MSE校准记录。
- PROVENANCE.json、SHA256SUMS.json：证据来源和包内文件校验。

## 范围

前端是周期Hamming，16kHz、窗480、步长160、FFT512、40 Mel、center=True。
音频到LogMel仍为网络外浮点处理；本包整数核心从INT8特征开始，输入量化尺度见network.json。
完整4890条音频未打包；复跑完整准确率需要原项目评估入口和对应官方数据/固定索引。

卷积INT8操作数由CPU库扩为INT32计算，BN/残差/池化使用Q20及检查溢出的INT64定点运算。
这不是原生INT8加速实现，不是NebulaCore ABI2部署镜像，尚未进行RTL验证。
本整段参考执行器的中间张量并非全INT8，不能用之前流式缓存2248byte表示其内存。
结果为seed0；未根据整数测试结果调整参数或重选权重。

## 模型源代码（本版新增）

model_source/combined_causal_model.py是本次BN＋ReLU＋881616模型的构造入口；
hardware_candidate_model.py、causal_bcresnet.py、train_slim_channels.py、train_w1_channel_candidate.py及原bcresnet.py/subspectralnorm.py是实际依赖，均原样复制。
train_hamming_qat.py为本次QAT训练源码快照；frontend_hamming.py和utils.py定义前端。
这些历史文件可能包含其他候选或旧实验说明，本次模型以combined_causal_model.py构造结果和evidence/qat/config.json为准。

独立加载本次QAT模型（无需原工程路径、数据或GPU）：

```powershell
python -B load_model.py
```

也可以from load_model import load_model；模型输入浮点LogMel特征，内部模拟W8A8量化。
load_model.py为便携适配器，保持原模型定义、81个量化边界与因果卷积左padding；它区别于仅整数运算的run_integer.py。
原QAT训练脚本保留项目路径和运行环境依赖，不保证解压后直接训练；本包不含数据集与完整训练环境。
Hamming前端center=True，有窗口右侧音频依赖；神经网络全因果不代表整个音频前端零前视。
