# 干净训练入口与 FE 完整软件执行器：阶段验收

日期：2026-09-25。承接前一节点G0/G1准备工作。

## 1. 大节点完成了什么

本轮完成了 **“训练数据候选可实际训练，并且FE descriptor可独立执行完整数值链路”** 的软件基础节点：

| 验收项 | 结果 |
|---|---|
| 新FP32训练入口 | 固定manifest，随机初始化BCResNet-1，不读旧checkpoint |
| 真实语音训练冒烟 | 两个独立run，各2个epoch、4个optimizer step，梯度有限/非零，权重state更新 |
| 重复运行一致性 | 初始、最终、best state与每epoch history逐位一致 |
| 保存/重载 | 本run best.pth重载后valid logits逐位相同 |
| 部署迁移 | 新trained state迁移到既有deploy拓扑，smoke valid logits误差通过rtol1e-4/atol1e-5 |
| 数据隔离 | 每run读取48次train、120次valid、0次test音频；augmentation仅用2个train噪声源 |
| 准备层回归 | 18/18通过 |
| 新增训练/算术门槛测试 | 13/13通过 |
| descriptor完整FE执行 | 40条输入×101帧＝4040帧 |
| 九边界逐级比较 | 360次tensor比较，8247320个标量值全部精确相等 |
| A8接口布局 | 161600输出bytes全部一致，40×4040 B |
| 非法程序 | 640个单bit变异全部拒绝 |
| 软件取消/恢复 | 10个micro-op边界取消不发布部分feature；下一epoch完整任务一致 |

**不代表新teacher已经收敛，不代表FE RTL/STA/UVM或PCM-to-logits硬件端到端完成。**
此次模型smoke只用每类2条train/valid，2/24的valid正确数仅作管线记录，不能用于准确率判断。

## 2. 训练链路落实

入口：[train_kws_clean.py](../scripts/train_kws_clean.py)。实现：[kws_clean_training.py](../tools/kws_clean_training.py)。
规则：[kws_clean_training_v0_1.md](../spec/frontend/kws_clean_training_v0_1.md)。

随机初始化→train-only augmentation→FP32 log-Mel→BCResNet训练→无增强valid选best→新checkpoint重载→deploy迁移。
保存来源链（manifest/source/父checkpoint SHA）、优化器与torch RNG、逐样本读取记录。拒绝旧checkpoint/resume/teacher参数。
只读复用旧网络结构与前处理函数，不继承旧learned weights。

本轮未打开test语音；不存在“拿test调参”的操作。两次smoke同seed，独立输出目录，report SHA也相同。
test样本仍作为manifest metadata参与全局隔离检查；这与用于训练或选模是不同的。

产物：

- [smoke A report](../build/kws-clean-smoke-20260925-a/report.json)
- [smoke B report](../build/kws-clean-smoke-20260925-b/report.json)
- [重复性与测试验收](../build/kws-clean-training-audit-20260925-011522/report.json)
- [新增13项测试日志](../build/kws-clean-training-audit-20260925-011522/unit_tests.log)
- [18项准备层回归日志](../build/kws-clean-training-audit-20260925-011522/preparation_tests.log)

`best.pth`与`deploy_candidate.pth`在两个smoke目录内，带 `smoke_only_not_teacher` 标记；不可作为下一阶段正式teacher。
旧 `hw_qat/train_qat.py` 未修改，仍不可直接用它的旧参数继续训练。

## 3. FE不再只是局部公式核对

实现：[kws_fe_executor.py](../tools/kws_fe_executor.py)。执行检查：[audit_kws_fe_executor.py](../scripts/audit_kws_fe_executor.py)。

独立读取序列化系数，先preflight完整80B程序，然后真实解码执行5条descriptor。不是从golden拷贝中间值继续计算。

| descriptor | 实现的独立计算 |
|---|---|
| FRAME_WIN | reflect地址、窗乘、一次RNE、sat16、尾补零、bit-reverse写入 |
| FFT512 | 9级radix2 DIT、每级独立ping-pong bank、复乘后一次RNE、sat32 |
| POWER | 两次signed32乘法平方、全精度相加 |
| MEL_SPARSE | 两个unsigned32 limb乘法、全精度重组，最后项提交后才进入LOG |
| LOG_RQ_PACK | 整数leading exponent/LUT、signed32乘法RNE/sat8、WHC字节顺序 |

每条输入执行 **360974条功能micro-op、1134836次32×32乘法、505次descriptor退休**。
tag包含epoch/frame/opcode/stage/index。软件生成器只在结果交回后提交相应写入，再生成下一条命令。
输入数组和ROM均复制为本job/执行器自有状态，执行器不调用tensor golden执行任何算术。

输入集合：20条已有exported PCM（仅作数值bring-up）；8条全零、正/负满幅、交替满幅、首尾冲激、随机、±1 LSB边界输入；12条新manifest valid输入（每类1条）。
独立tensor golden只在audit脚本中产生expected值。九边界含PCM、frames、windowed、FFT real/imag、power、Mel、log与network A8，全部逐元素精确一致。

证据：[FE报告](../build/kws-fe-executor-20260925-011205/report.json)、[逐样本检查与边界SHA](../build/kws-fe-executor-20260925-011205/sample_checks.json)。

### 软件模型的严格边界

- Butterfly一条功能micro-op包含4次乘法，并不是RTL一cycle做完；本轮数字不是延迟或吞吐指标。
- 随机逻辑pause seed240925测试同一个生成器在不推进时保留命令/结果；没有模拟真实ready/valid电路、可变SRAM latency或多笔在途。
- 取消仅发生在micro-op边界，检查部分输出不发布和下次epoch不污染；不是AXI drain、in-flight MAC取消或RTL reset验证。
- 输出有效表示完整4040B软件结果，不包含DMA B响应、IRQ或真实硬件FEATURE_VALID。
- 旧candidate ROM/M/S用于bring-up；新模型input_scale/M/S尚未训练确定。

## 4. 本轮遇到的问题和默认处理

1. **数据文件只读访问被沙箱拒绝**：通过审批允许的只读命令访问manifest所列语音；外部数据和代码没有写入。
2. **Windows Python TemporaryDirectory权限问题**：最初两次audit因夹具目录访问失败，不是算术或训练失败。保留失败日志，限定工作区临时目录后在正常权限重跑，最终13+18测试全部通过；没有屏蔽失败。
3. **训练前处理与FE量化参数**：选择先验证新FP32 teacher入口，不把旧input_scale强加给新模型。QAT/固定FE适配保留为后续独立节点。
4. **软件暂停与硬件时序**：明确区分功能micro-op和cycle-accurate模型，不用软件PASS替代将来的RTL handshake/STA证据。

## 5. 复现

```powershell
E:/miniconda/python.exe -B scripts/train_kws_clean.py --manifest build/kws-clean-data-20260924-173015/manifest.json --manifest-sha256 e965110818eae43a97fcefb3fa687346c759021a9d77988b773483c0daab9698
E:/miniconda/python.exe -B scripts/audit_kws_clean_training.py build/kws-clean-smoke-20260925-a build/kws-clean-smoke-20260925-b
E:/miniconda/python.exe -B scripts/audit_kws_fe_executor.py
```

所有新增产物在工作区build，脚本/规范在工作区，未修改生产RTL/UVM、旧语音或模型，没有Git提交/推送。
本轮功能验证策略落实了manifest身份、负例、训练重放和九边界oracle；流水设计策略落实了全精度乘法、复乘一次舍入、ping-pong提交和最后Mel项依赖。

## 6. 下一大节点

软件基础已经能支撑两条后续工作：

1. 干净FP32 teacher完整训练：先完整epoch试跑确认全量读取/耗时，再跑预先固定的训练配方，以valid选模，冻结后才做test；之后建立新的QAT/固定FE来源链。
2. G2 FE原语RTL：先32×32乘法、RNE/饱和、SRAM接口和FRAME_WIN；用本轮执行器作为独立参考，再扩展FFT与Mel。每个原语需要逐边沿延迟、随机stall与reset/abort检查。

G0模型资格和G1最终M/S绑定尚未关闭；本轮关闭的是干净训练入口冒烟和FE完整功能执行器这一大节点。
