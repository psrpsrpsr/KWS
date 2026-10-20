# 全因果 BC-ResNet-1 硬件结构筛选（2026-10-18）

**19个候选均已构造和统计，未启动训练。数字是基于RTL调度的解析估算，不是RTL仿真或硬件实测。**

## 硬件口径

- NFU/SPAD为4 lane，Macro-CIM为8输出×64输入位置。原stage通道8,12,16,20已经对齐4 lane；align4为无改动对照。align8是Macro输出组对齐及剪通道，收益不能全归因于对齐。分类输出固定12类，不能擅自改16类。
- Weight SRAM为4 bank×512行×4byte，同索引读出128bit即16byte。weight rows指占用的16byte全局行；另列动态weight row读取请求，两者不能混用。dense权重16byte对齐，depthwise4byte对齐。
- 每次存储访问指成功请求事务，不含停顿周期。SPAD另统计实际bank-word读写次数，逻辑A8入口映射到32bit物理word。PARAM按128bit记录，LUT按byte接口。总数仅为跨端口请求数之和，不能当字节数、周期数或能耗。
- 一次batch1、40×101特征、W8A8图，所有stage保留2,2,4,4块与四个transition投影；相邻stage通道相同仍保留投影/下采样。卷积MAC计入补零位置，访问数跳过补零位置。
- 计入卷积、池化、残差、SiLU LUT、post-op及一次参数preflight。未计AXI模型装载/输入DMA/输出DMA、描述符读取、内部DW缓存访问、CIM内部编程存储和额外tensor copy；这些排除项不能被当作0开销。

## 全部候选

|方案|参数量|权重行(16B)|动态权重行读|存储端口请求总数|相对基线|参数存储byte|描述符|额外容量/映射问题|
|---|---:|---:|---:|---:|---:|---:|---:|---|
|baseline_full_causal|9,232|429|438|907,938|+0.000%|27,200|69|—|
|align4_no_change|9,232|429|438|907,938|+0.000%|27,200|69|—|
|align8_down|7,660|346|351|780,468|-14.040%|24,320|69|—|
|align8_up|10,996|517|524|1,003,087|+10.480%|30,080|69|F1 bank entries 606>512; Weight SRAM 8272>8192|
|align8_s1_down|8,824|409|418|840,907|-7.383%|26,240|69|—|
|align8_s3_down|8,068|366|371|847,499|-6.657%|25,280|69|—|
|bn_all|7,760|429|438|907,202|-0.081%|15,424|69|—|
|bn_stage0|9,104|429|438|907,874|-0.007%|26,176|69|—|
|bn_stage1|9,040|429|438|907,842|-0.011%|25,664|69|—|
|bn_stage2|8,720|429|438|907,682|-0.028%|23,104|69|—|
|bn_stage3|8,592|429|438|907,618|-0.035%|22,080|69|—|
|group_all_cpg2|10,836|579|580|1,287,784|+41.836%|31,808|238|Descriptors 238>96; Weight SRAM 9264>8192|
|group_all_cpg4|14,044|726|727|1,250,271|+37.704%|31,808|141|Descriptors 141>96; Weight SRAM 11616>8192; classifier.0: Macro K=100>64|
|group_frequency_cpg2|9,784|485|498|1,205,523|+32.776%|29,376|149|Descriptors 149>96|
|group_frequency_cpg4|10,888|533|534|1,173,193|+29.215%|29,376|103|Descriptors 103>96; Weight SRAM 8528>8192|
|group_temporal_cpg2|9,784|487|488|952,528|+4.911%|29,376|149|Descriptors 149>96|
|group_temporal_cpg4|10,888|533|534|947,790|+4.389%|29,376|103|Descriptors 103>96; Weight SRAM 8528>8192|
|group_classifier_cpg2|9,732|467|476|945,615|+4.150%|27,456|78|—|
|group_classifier_cpg4|10,732|522|531|945,160|+4.100%|27,456|73|Weight SRAM 8352>8192; classifier.0: Macro K=100>64|

## 值得训练的方案

1. **优先：align8_down（8,8,16,16）**。参数9232→7660，权重429→346行，估算请求907938→780468。Macro输出有效槽占比90.60%→近100%（12类FC仍有4个空槽）。这同时是剪通道实验，不保证精度保持，不能继承旧v1/W1精度。
2. **第二：bn_all**。参数9232→7760，归一化参数记录少736条，参数SRAM27200→15424byte（省11776byte）。卷积权重和SPAD/LUT/执行期PARAM读取不变，访问总数只因preflight少736次而减少0.081%；价值主要在参数存储，不承诺明显加速。BN均使用冻结推理统计，可沿用现有普通AFFINE profile，但旧exporter写死SSN需要适配。
3. **备选：align8_s3_down（8,12,16,16）**。如果完整缩通道精度不足，再保留stage1的12通道，仅缩stage3。
4. **暂不训练group候选**。每组2/4通道逐组映射到Macro，计入组内padding，但乐观地假设输入输出已免费重排。即使不计重排，所有候选访问数仍上升；不少还超96描述符、8KiB权重或K64限制。这个结论只针对该硬件/该降低方案，不代表分组卷积普遍无效。
5. **排除align8_up**。虽然更充分占用Macro输出槽，但权重8272>8192byte，F1每bank606>512入口，访问量也增加。

## 部署边界与统计公式

**所有全因果候选都尚不能由当前ABI2直接部署**：ABI pad枚举仅VALID/SAME_ZERO/VALID_H_SAME_W，缺少causal。这里保留因果模型的真实索引，假设增加causal寻址后沿用引擎调度进行比较，没有修改RTL或宣称仿真通过。grouped还需要图降低和group-major重排，现有descriptor没有groups或任意通道步长。
- dense SPAD读：有效空间tap数×Cin×ceil(Cout/8)，与现有dense TB expected_spad_reads规则一致；每次只启用一个bank/lane。
- DW SPAD读：有效tap数×ceil(C/4)，每次处理最多4通道。权重按覆盖的16byte物理行预载一次，之后内部缓存重复使用，不按MAC数重复计Weight SRAM读取。
- dense权重读取：每8输出组分别计算覆盖行，因组边界可能跨行，不能直接用总权重byte/16代替动态读取。
- SPAD写：输出位置×ceil(Cout/4)，另计有效bank数。pool/RESADD按实际归约高度和2/3分支读取。
- 参数按compiler的OP_HEADER index mod4=3对齐，含头、body、padding。SSN每通道5条，BN每通道1条；preflight每有效头/body读一次。post-op按输出有效lane逐条读参数，SSN换BN不自动减少执行期读取。RESADD预载2/3个branch scale一次，SiLU预载LUT_META一次。

## 证据与复现

`candidate_costs.json`保留逐descriptor账本、内存分项、约束和源文件SHA；CSV便于查看。`screen_hardware_candidates.py`复用现有model_stats/ABI定义，并补充RTL规则统计；不是已有编译器支持了新图。
已通过5项单元检查：bank边界KAT、因果补零跳过计数、原模型6804权重/6864对齐byte/69描述符、BN记录减少736及执行期读取不变、等宽stage投影与容量拒绝；并验证重新构造的baseline严格加载原模型后输出完全相同。未运行新RTL仿真。

在当前rtl/v1目录激活环境后运行：

```powershell
. E:/bcresnet_runtime/activate_bcresnet.ps1
& E:/bcresnet_runtime/.venv/Scripts/python.exe -B research/bcresnet_setup/screen_hardware_candidates.py
& E:/bcresnet_runtime/.venv/Scripts/python.exe -B research/bcresnet_setup/test_hardware_screening.py
& E:/bcresnet_runtime/.venv/Scripts/python.exe -B research/bcresnet_setup/write_hardware_screening_report.py
```
