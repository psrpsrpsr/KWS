# ReLU/SiLU 模型与结果入口

这组是原版通道 `[8,12,16,20]` 的激活替换实验，不是缩通道 W1。

## 模型在哪里

- 原网络类：`../../../qualcomm_bcresnet/bcresnet.py` 中 `BCResNets`。
- ReLU 构建代码：`../../train_a1_activation.py` 的 `replace_temporal_silu()`；两模型创建在同文件 `models = {'silu': silu, 'relu': copy.deepcopy(silu)}` 附近，只对 ReLU 组替换12处时间分支激活。
- 完整实际结构打印：[relu_model_structure.txt](relu_model_structure.txt)；对照 [silu_model_structure.txt](silu_model_structure.txt)。
- 浮点权重：[relu/best.pth](relu/best.pth)，第13轮；对照 [silu/best.pth](silu/best.pth)，第7轮。
- 保存的MSE量化状态：[relu_mse/mse_all_fakequant_state.pth](relu_mse/mse_all_fakequant_state.pth)。

SiLU/ReLU没有可训练权重，单独的state_dict不包含激活类型；加载时必须先按config恢复正确结构，不能把ReLU权重直接装进默认SiLU网络。本项目测试入口明确先替换激活，再加载权重。

## 怎么测

`../../evaluate_a1_frozen_ptq.py --arm relu` 读取上述权重和已保存尺度，先重现验证混淆矩阵，再对官方测试3,081条音频评估。没有重新校准，权重和尺度前后哈希不变。正式报告已存在时脚本会拒绝覆盖。

结果：[relu_mse/official_test_report.json](relu_mse/official_test_report.json)。浮点2967/3081=96.299903%，INT8软件模拟2962/3081=96.137618%。

## 身份与结果独立复核

`../../audit_a1_identity.py` 没有调用原激活替换辅助函数，而是直接定位各个 `block.f1[0].block[2]` 并显式替换；完整重跑两组浮点与INT8官方测试。

- ReLU实际模型中 `nn.SiLU` 数量为0；SiLU对照中为12。
- 12个时间分支激活各实际执行31批。ReLU在量化前的激活输出均非负。
- 两组checkpoint内容不同；源文件哈希与原报告一致。
- 四次复跑的完整混淆矩阵均与原报告一致。

独立核验报告：[identity_audit.json](identity_audit.json)。ReLU与同预算SiLU相比INT8精度低约0.195个百分点，不能称作精度更高；其潜在价值是激活实现简单。未测实际硬件面积、时延或功耗。
