# 全因果整数参考网络导出结果

已完成导出文件独立加载和官方GSC v2测试，seed0，4890条。原训练权重和量化范围均冻结，未根据整数测试结果调参。

|版本|正确数/总数|准确率|
|---|---|---:|
|全因果FP32|4706/4890|96.237219%|
|MSE W8A8 Q/DQ模拟|4708/4890|96.278119%|
|导出的整数参考网络|4706/4890|96.237219%|

整数网络相对Q/DQ差-0.040900个百分点；逐条分类一致4863/4890条，不同27条。完整混淆矩阵和耗时见integer_test_report.json，差异样本索引见full_test_agreement.json。

运行核心只加载network.json/tensors.npz，输入INT8特征、输出INT32 Q20 logits，不加载训练checkpoint或浮点模型。实际整数推理执行张量类型审计PASS，标量MAC及signed RNE检查PASS，golden导出重载逐位一致。BN/SSN为固定点仿射，SiLU为整数LUT；INT8范围操作数由CPU库扩展为INT32执行卷积，固定点乘法用INT64，不是原生INT8加速。

音频LogMel前端仍在整数核心之外使用浮点。该文件为独立软件参考，不是NebulaCore ABI2部署镜像；不是所有中间张量均INT8，早先流式缓存2616byte不适用于此整段Q20参考执行器。单seed结果不含跨seed标准误。

复现完整准确率：在项目环境激活后运行research/bcresnet_setup/evaluate_integer_export.py；独立整数样例：本目录下python run_integer.py --input golden_io.npz --output logits.npy。训练和导出工具仍保存在项目中，导出包本身不依赖训练源码。
