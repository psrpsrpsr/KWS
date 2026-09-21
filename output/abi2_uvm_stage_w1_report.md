# ABI2 UVM 第一批构建与验证结果

日期：2026-09-12。结果：**W1 工具/UVC 基础与真实 DUT 的基础 CSR 检查通过**。尚未完成整个系统 testplan，也未执行有效模型的 AXI 端到端任务。

用户决策已落实：XSim 2021.1、保留现有 missing-RLAST 恢复限制、暂不增加硬件镜像校验或硬件 watchdog。本轮未修改生产 RTL、旧 UVM、既有回归 runner 或真实语音 fixture；43 个规划基线文件的 SHA256 保持一致。

## 1. 实际运行结果

以下四个 suite 均实际执行 seed 1 和 7。检查数包含重复发生的逐拍协议检查，不是独立用例数量。除 probe 的约束随机间隔外，当前 agent/CSR 刺激主要为定向序列，两个 seed 不代表随机覆盖关闭。

| Suite | 每个 seed 的 checks | observed | pending | 普通运行结果 |
|---|---:|---:|---:|---|
| UVM 能力 probe | 12 | 12 | 0 | PASS，UVM_ERROR/FATAL=0 |
| AXI-Lite agent 自测 | 179 | 15 | 0 | PASS，UVM_ERROR/FATAL=0 |
| AXI64 memory agent 自测 | 1,760 | 67 | 0 | PASS，UVM_ERROR/FATAL=0 |
| 真实 ABI2 AXI 顶层 CSR | 419 | 36 | 0 | PASS，UVM_ERROR/FATAL=0 |

另外：

- Probe 注错子运行准确出现一次 `CHK_PROBE_DATA`，AXIL 注错子运行准确出现一次 `AXIL_READ_DATA`；普通 verdict 均判失败，外层 harness 确认预期拒绝后通过。没有全局屏蔽 UVM_ERROR。
- SVA 正向运行及故意破坏 stalled payload 的负向检查通过，实际触发前提为3次。
- Covergroup 探针4个 bins 实测100%，生成非空 `xsim.covinfo`；这只是工具能力探针，不是 NPU 覆盖率，也不证明所有原生指标或数据库合并能力。
- Runner 判定单元测试5/5、独立证据审计单元测试9/9通过。它们是host测试，与SV UVM运行分开计数。

## 2. 已落地的代码与检查

独立源码入口：[UVM README](E:/24212020150/intern/achieve_memory/tb/v1/abi2_uvm/README.md)。没有新UVM源码进入生产RTL filelist。

AXI-Lite UVC：12-bit地址/32-bit数据、独立AW/W驱动、被动monitor、首次响应可见与最终握手区分、四态payload、不可变观察对象、reset/flush取消、active/passive模式。实际命中 AW先/W先/同拍=1/1/4，AW/W/AR/B/R stall=2/2/22/24/33，full/partial/zero WSTRB=4/1/1，两个待处理通道/事务取消点。

Memory UVC：64-bit地址/数据、ID0/SIZE3/INCR、1/16 beat、高地址、4KiB边界两burst、全/部分/零WSTRB、R/W/B背压、共同reset取消。实际 AR/R/AW/W/B=8/37/2/17/2，reset=1，取消读事务=1，R/W/B stall=47/51/6。独立byte状态与冻结快照分离，并用固定beat/byte常量额外检查共享memory helper的lane和strobe语义。

CSR集成：实例化真正的 `abi2_kws_axi_top` 和现有 `abi2_cim_macro_model`。36个请求各有一次首次可见响应和一次完成，检查VERSION、地址高位、WSTRB、descriptor/program/model寄存器区、只读/未对齐/未映射/非法控制位拒绝，以及未配置START。DUT响应来自被动monitor，不使用driver返回值充当actual。未配置START被拒绝后，payload/compute VALID累计为0，busy/IRQ保持空闲。

CSR目标没有有效模型/程序，payload返回端保持idle常量并对任何请求报错；因此它只证明控制面，不是能够执行任务的memory/core替身。真正的AXI读写从设备能力由独立memory UVC自测证明，二者在下一阶段完整任务top中接合。

## 3. 失败记录、修正与证据来源

首轮memory编译发现测试辅助函数 `check(bit,string)` 与UVM内置虚方法同名，改为 `verify`。随后对固定脚本的高地址请求数作独立重数，纠正8→7，并补充共享memory helper的独立固定值检查。修复仅涉及新TB代码。

原四suite运行整体仍保留FAIL；旧memory编译失败没有改写。另一个捕获到修正前计数版本的过期memory展开进程被定向停止，报告同样保留。修正后的memory在全新目录重新编译、展开并通过两次仿真。

最终[接受证据审计](E:/24212020150/intern/achieve_memory/build/abi2-uvm-w1-20260912-225702-f023b7da/accepted-w1-audit.json)为PASS：四个suite齐全，8次普通运行和2次checker预期拒绝。审计重新读取日志、核对当前输入哈希，并排除原运行记录中选中输入曾变化的情况；不是修改原报告状态，也没有合并native coverage数据库。

| 原始证据 | 使用范围 | 原报告状态 |
|---|---|---|
| [四suite原始报告](E:/24212020150/intern/achieve_memory/build/abi2-uvm-w1-20260912-224341-18ba4940/report.json) | 仅选取输入未变化且通过的probe、AXIL、CSR；另有SVA/covergroup能力证据 | 整体FAIL，旧memory失败仍在 |
| [修正后memory报告](E:/24212020150/intern/achieve_memory/build/abi2-uvm-w1-20260912-225702-f023b7da/report.json) | 当前memory，seed1/7 | PASS，changed_inputs为空 |

实际库日志为 `UVM-1.2`。未启用DPI的component-name checker只产生INFO，因此不声称该项已验证。部分XSim `__FILE__` 显示含Windows反斜杠转义字符；checker ID/数值结果与manifest绝对路径仍完整，不影响判定，本轮未为修饰日志修改已验证runner。

## 4. Testplan 状态与下一阶段

| 计划项 | 本轮状态 |
|---|---|
| TP-ENV-01 | PASS：工具基础能力、非空计数、预期拒绝 |
| TP-ENV-02 | PASS：AXIL/AXI两个独立UVC自测所列范围 |
| TP-CSR-01 | 基础子场景PASS；不因此宣布整个CSR空间/全部组合覆盖关闭 |
| TP-CSR-02 | 未配置START子场景PASS；busy、已配置下非法tensor地址仍待后续场景 |
| TP-LOAD/TP-E2E/TP-COMP/TP-JOB/TP-ERR/TP-ABORT/TP-RESET | 完整DUT任务及生命周期场景尚未执行 |
| 当前core100、AXI/UVM真实语音 | 本轮未运行，不继承历史通过状态 |

下一阶段W2/W3优先实现：成功配置事务collector、模型/程序shadow与不可变job快照、独立fixture reference adapter、允许expected/actual先后任意到达的任务scoreboard；通过AXI-Lite portal装载真实模型/程序，再将memory UVC接入实际top，跑sample0的505输入beat、2输出beat、12 logits+4padding、最终B与CSR/IRQ闭环。数值与恢复约定不变，不先开展新的RTL优化或ASIC集成。

## 5. 重现入口

```powershell
python scripts/run_abi2_uvm.py --suite probe --suite axil --suite memory --suite csr --seed 1 --seed 7 --stage-timeout 600
python -m unittest discover -s tools -p test_run_abi2_uvm.py
python -m unittest discover -s tools -p test_audit_abi2_uvm_runs.py
```

默认使用XSim 2021.1，EDA串行，编译快照按suite复用；每次自动生成新的独立目录并保留报告。测试超时保护不等于硬件watchdog。

本轮按 `uvm-functional-verification` 落实追溯、非空通过和负测试判定；按 `uvm-architecture-discipline` 分离component/object/HDL及观察/参考职责；按 `vivado-skills` 隔离构建、锁定工具版本并保留失败与重跑证据。
