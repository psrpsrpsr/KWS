# 定点前处理 G2-A：算术、存储与 FRAME_WIN RTL 节点验收

日期：2026-09-25。结论：**本地 RTL 节点通过 XSim 2021.1 初步验证；不是完整 FE、AXI/UVM 或 STA 签核。**

按用户决定，后续固定 `hw_qat_e2e_w8a8/deploy_best.pth`（SHA256 `815afd99d834c040abd3ab9bd28f92502f63da058a11bd01aa5f896927febca2`），不再推进新 teacher 训练或重复模型可靠性比较。本次只做实现正确性验证，没有训练、分类准确率复评或修改模型参数。

## 1. 实际完成

| 新增文件 | 作用 |
|---|---|
| `rtl/v1/frontend/kws_fe_mul32.sv` | signed/unsigned 32×32→64，四个寄存边界；幅值→16位部分积→合并→符号恢复；tag/背压/flush |
| `rtl/v1/frontend/kws_fe_rne_sat.sv` | INT64 RNE，shift0..63，sat8/16/32；非法宽度返回error；四个寄存边界 |
| `rtl/v1/frontend/kws_fe_sram_sp.sv` | 单口同步存储适配，读/写均返回tag和确认；一次一个在途；数据不复位 |
| `rtl/v1/frontend/kws_fe_sample_store.sv` | PCM16存储与固定Hamming表同步读取，计算期间禁止装载 |
| `rtl/v1/frontend/kws_fe_hamming_table.svh` | 从现有序列化前端导出包导入480项Q15系数，非浮点重新生成 |
| `rtl/v1/frontend/kws_fe_frame_win.sv` | 单帧reflect、480点加窗、32点补零、bit-reverse写512个complex32槽位；确认最后写后退休 |
| `tools/kws_fe_deployment.py` | 固定选定模型的M/S，将部署地址规则收口到已批准D05 |
| `spec/frontend/kws_fe_rtl_g2_contract.md` | 当前模型基线、端口/存储/逐边沿/取消合同及本节点边界 |

FRAME_WIN当前封装实例化一个乘法服务和一个RNE服务；两个服务本身可独立实例化、测试，后续FE算子共享尚待集成。32×32由四个16×16部分积实现，不能解读为已证明仅需一个物理乘法器或某个DSP资源数。

每个被接受窗点完成sample response→multiply→RNE→workspace write/ack后，才推进索引。它不是每周期一个窗点的吞吐实现。上层未来的FE sequencer负责101帧循环及FFT依赖；当前单帧RTL不冒充已经解码执行完整五描述符程序。

## 2. 已执行验证

工具：XSim 2021.1；纯SystemVerilog自检TB，不是UVM测试。seed=1、7，三个suite共6次正向仿真；每次仿真启动均复位，不宣称跨两个seed连续运行。

| 检查 | 实际结果 |
|---|---|
| 编译/展开 | 全部通过，无WARNING/ERROR/Fatal日志 |
| 独立乘法数值向量 | 1598组，包含有符号/无符号极值、部分积边界、随机值 |
| 独立RNE/饱和向量 | 8112组，覆盖全部64种shift、正负ties、INT64_MIN、三种饱和宽度和非法宽度 |
| 算术每seed检查数 | 4794个乘法结果、24336个RNE结果：无背压、flush后随机背压、reset后随机背压三轮；不是这么多独立数值向量 |
| 算术边沿/保持 | 无背压输入接受到输出接受恰好4cycle；stall输出稳定，满流水flush/reset不泄漏旧tag |
| SRAM每次检查数 | 18项读写/越界/响应保持/flush/reset检查；取消不回滚已提交写 |
| 主FRAME_WIN数据集 | 8类合成边界+4条既有真实语音，共12×101=1212个常规帧/seed |
| 常规帧逐项比较 | 每seed 581760次PCM/系数读取、620544次workspace写；所有数值、reflect地址、bit-reverse地址、tag一致 |
| 加上恢复后的成功帧 | 每seed 1235帧，其中23帧是取消/flush/reset/错误后的恢复；两个seed共2470个成功帧实例 |
| workspace回读 | 每seed 18944个64位槽位：12条输入的首/中/末帧，加1个reset恢复帧 |
| 生命周期 | 每seed 9个处理状态上的soft abort、9个共同flush、1个在途reset、读/写错误及错误tag共4项、非法frame101共1项 |
| 控制保持 | busy期间不允许PCM装载；完成背压期间结果不变；late abort和busy START不修改已完成结果 |
| host合同单测 | 4项通过：普通profile、D05最高地址、绑定M/S、相邻/重叠区间 |
| 检查器反例 | 4/4准确拒绝：乘法期望破坏、RNE期望破坏、窗输出期望破坏、零检查数量 |
| 旧RTL/UVM保护 | 283个生产ABI2/core/AXI/UVM文件前后哈希一致；没有把用户已有改动撤销或覆盖 |

每seed完整日志统计 reads=592822、writes=632327、acks=632326。写与确认相差1来自 WAIT_WRITE 共同flush场景：写已经提交，待确认响应被取消；它不是成功帧丢写。所有成功帧均逐帧要求480读、512写、512确认，完成时无在途本地响应。

输入边界包括全零、正满幅、负满幅、交替满幅、首冲激、末冲激、随机PCM、±1 LSB。golden由独立定点tensor参考生成；TB从固定文件读取expected，不使用DUT输出来生成答案。真实语音只用于数值实现比对，不重新计算分类准确率。

## 3. 本轮发现与处理

第一轮编译成功，但XSim对动态字符串拼接的`readmemh`文件名处理异常，向量未加载，仿真出现零检查的表面PASS。runner核对精确非零预期计数后拒绝该轮。
修复为：把已验签整数向量复制到每次独立仿真目录，使用固定文件名；TB验证counts已加载且非零；runner同时拒绝文件打开警告。随后两seed正向回归和故意零计数反例都通过。
失败证据保留于 `build/kws-fe-rtl-20260925-231127/report.json`，不删除或记为通过。

功能验证策略推动了非零检查数、独立oracle、事务收尾及检查器反例；流水设计策略落实了四寄存边界、tag同使能和写确认后退休；时序优化策略用于结构分级，**本轮没有执行综合或STA，不能据此宣布100MHz收敛或面积改善。**

## 4. 尚未完成

- FFT512、Power、Mel、log/requant整链路RTL。
- 五描述符硬件decoder/sequencer、FE CSR、AXI DMA及与NPU串联。
- `deploy_best.pth`新ABI2模型镜像及其NPU RTL验证：本轮只绑定前处理profile，没有把旧模型RTL成绩转记到新镜像。
- FPGA/ASIC综合、存储宏映射、面积和时序验证。
- 全PCM→特征→logits系统/UVM回归。

旧v0.1工具和历史报告保持原样，避免破坏已留存哈希。后续部署使用新的`kws_fe_deployment.py`和G2-A合同，不再执行旧文档“等待重新训练”的前置要求，也不再采用旧FE草案允许exclusive end=2^64的地址规则。

## 5. 证据与复现

- [代码说明](E:/24212020150/intern/achieve_memory/rtl/v1/frontend/README.md)
- [当前合同](E:/24212020150/intern/achieve_memory/spec/frontend/kws_fe_rtl_g2_contract.md)
- [向量及来源绑定](E:/24212020150/intern/achieve_memory/build/kws-fe-rtl-fixture-20260925-230718/report.json)
- [六次正向仿真报告](E:/24212020150/intern/achieve_memory/build/kws-fe-rtl-20260925-231513/report.json)
- [四项检查器反例与证据复核](E:/24212020150/intern/achieve_memory/build/kws-fe-checker-audit-20260925-231854/report.json)

```powershell
E:/miniconda/python.exe -B scripts/prepare_kws_fe_rtl.py
E:/miniconda/python.exe -B scripts/run_kws_fe_rtl.py --fixture build/kws-fe-rtl-fixture-20260925-230718 --seeds 1 7
E:/miniconda/python.exe -B scripts/check_kws_fe_rtl_evidence.py --run build/kws-fe-rtl-20260925-231513
E:/miniconda/python.exe -B -m unittest tools.test_kws_fe_deployment -v
```

重新生成向量或仿真时应使用各脚本新打印的目录。所有脚本创建独立时间戳输出，不覆盖原UVM构建目录。本轮未提交、未推送Git。

## 6. 下一大节点

在已经验证的乘法/RNE和存储合同上实现FFT512：先单蝶形四乘积微调度及一次RNE，再9级ping-pong读写、stage barrier与自然序输出；比较全部FFT实部/虚部，补stage切换、背压、取消和恢复。暂不通过改动FFT scaling、系数或舍入规则追求性能。
