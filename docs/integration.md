# 单 Macro NPU v0.1 集成指南

## 1. 仓库边界与职责

```text
rtl/
  common/       公共 package、枚举和结构体
  control/      AXI-Lite、descriptor queue、单 Macro 控制器
  dma/          AXI memory DMA 命令和 payload 执行模块
  buffer/       input/weight operand buffer
  macro/        Macro 行为模型及真实 RTL 接入点
  postop/       24-bit 到 INT8 后处理
  top/          npu_top，只放系统连线
tb/
  models/       AXI memory 等 testbench-only 行为模型
  unit/         叶模块单元测试
  npu_smoke_tb.sv  descriptor-to-interrupt 测试
vectors/
  input/        可复现的输入向量
  golden/       软件 trace 和预期输出
sw/
  include/      寄存器定义和公开驱动 API
  src/          驱动实现
  tests/        host smoke 及后续软件测试
scripts/        结构检查、编译、仿真、向量和 trace 比较入口
docs/           架构、接口和集成契约
```

公共接口只能在 `npu_types_pkg.sv`、`npu_regs.h` 和本文档指定的位置定义。叶模块不得复制一份“近似相同”的 descriptor、opcode 或错误码。

建议所有人按以下责任边界协作：

- 架构/仿真负责人冻结操作语义、量化规则、golden trace 和指标。
- RTL 集成人维护公共类型、顶层、统一命令、接口评审和每日回归。
- 模块负责人交付 RTL、单元测试、边界/反压/错误用例和简短接口说明。
- trace 对比负责人维护字段定义及首个 mismatch 的诊断输出。

## 2. 本地入口

仓库统一目标以根目录 Makefile 为准：

```text
make structure   检查目录、filelist、timebase 与向量完整性
make vectors     检查向量可复现性
make compare     对比 checked-in golden trace（负例自测由 regress 执行）
make lint        静态检查
make compile     编译/elaboration
make unit        运行可用单元测试
make smoke       运行 descriptor-to-interrupt smoke
make regress     汇总全部可用检查
```

推荐本地使用 XSIM 执行完整四态回归：

```sh
make regress SIM=xsim
# Vivado 未加入 PATH 且无法自动发现时：
make regress SIM=xsim XSIM_BIN=C:/AMD/Vivado/2025.1/bin
```

`SIM=auto` 的顺序是 XSIM、Icarus、Verilator；VCS 为避免自动占用许可证，
只在 `SIM=vcs` 时启用。对于会执行 RTL 的 suite，显式选择的仿真器缺失会
让命令失败，`auto` 未找到仿真器则明确报告 `INCOMPLETE`。每个 test 使用独立工作目录和唯一 top，
所有 RTL/TB 统一为 `1ns/1ps`，从而避免两个 testbench 的 `$finish` 或工具
生成物相互影响。VCS 接入授权 Linux 环境后，应作为关键变更及每日回归的
权威结果。

如果尚未安装 RTL simulator，可先独立验证 C 控制面：

```sh
gcc -std=c11 -Wall -Wextra -Werror -pedantic -Isw/include \
  sw/src/npu_driver.c sw/tests/single_macro_smoke.c \
  -o single_macro_smoke
./single_macro_smoke
```

成功时进程退出码为 0，并打印 `PASS: single-Macro host MMIO submit/completion smoke`。该测试使用 host mock MMIO，仅覆盖寄存器提交、防止 busy 时覆盖、完成轮询和 sticky 中断清除。

## 3. 每个模块的交付合同

模块进入集成分支前至少满足：

- 端口只引用公共 package 类型，命名、位宽、signed 属性与接口文档一致；
- reset 后输出和内部 valid 有确定值；
- ready/valid 反压时 payload 稳定；
- 正常路径单元测试至少一个；
- zero/min/max、正负数或地址对齐等适用边界测试；
- 输入/输出分别被反压的测试；
- 模块支持的 error 注入和恢复测试；
- 测试有确定 seed、timeout 和明确 PASS/FAIL 退出码；
- lint 和编译无新增 warning；
- 波形中保留 state、tag、valid/ready 和 error_code 等关键观测点。

接口变更必须同时更新：RTL package/端口、C 寄存器头文件、接口文档、向量/trace schema 和受影响测试。禁止先合入单边改动再让其他成员“随后适配”。

## 4. 渐进集成顺序

每一步都保留前一步回归，不一次性替换全部 stub：

1. 公共 package、全部端口和 `npu_top` stub 可以 lint/compile。
2. AXI-Lite 写 descriptor、START、模拟 completion、IRQ clear 闭环。
3. 接入 descriptor queue 和控制 FSM，逐状态验证反压。
4. 接入 AXI DMA 和 memory model，先搬真实 weight payload，再搬 input payload，
   最后等待 write response。
5. 接入 operand buffer 和数据准确 Macro 行为模型，核对 signed DOT、
   element_count 和 tag。
6. 接入真实量化模块，覆盖 rounding 和 ±饱和边界。
7. 使用 Jackey 的软件 trace 做逐事件/逐字段比较。
8. 行为模型替换为真实 Macro RTL，并重跑同一套回归。
9. 加入错误、阻塞、超时、重复 START、非法地址和长度边界测试。

发生 mismatch 时，优先报告第一个不一致事件，并输出 descriptor tag、阶段、地址、期望值和实际值；后续级联差异不应淹没根因。

## 5. 里程碑与可宣称结果

| 里程碑 | 验收条件 | 可以宣称 |
|---|---|---|
| M0 | 结构检查、lint、全 stub compile/elaborate | 仓库骨架可集成 |
| M1 | CPU descriptor → 模拟 completion/IRQ | 控制面最小闭环 |
| M2 | AXI payload → buffer → Macro 完成固定算例 | 行为模型数据流贯通；本分支 XSIM smoke 已验证 |
| M3 | signed 24-bit → INT8 → memory writeback 通过 | 后处理/writeback 贯通；本分支 XSIM smoke 已验证 |
| M4 | 独立参考模型与 RTL actual trace 在约定 schema 下完全一致 | 当前仅固定 smoke golden trace 已比对，尚未具备独立参考模型 |
| M5 | 替换真实 Macro RTL 并通过适用回归 | 真实单 Macro 集成 |
| M6 | 反压、错误、超时和边界回归通过 | 单 Macro v0.1 端到端完成 |

M0/M1 或 host smoke 通过时，不应宣称 M2–M6 已完成。每日集成结果应记录 commit、simulator/version、seed、通过/失败/跳过数量及首个失败日志路径。

## 6. 合入前检查清单

- [ ] `VERSION`、寄存器 offset/bit 与 C/SV 两侧一致。
- [ ] descriptor 的地址、signed 参数、opcode 和 tag 位宽一致。
- [ ] START 是最后一次 descriptor 相关写，且 busy/queue full 不覆盖任务。
- [ ] 每个命令/响应在反压期间保持稳定。
- [ ] error 能到达 ERROR_CODE 和 completion IRQ。
- [ ] 正常完成可由 CPU 清 DONE 和 IRQ pending。
- [ ] golden vector/trace 可由脚本重现，不依赖个人绝对路径。
- [ ] 自动回归失败返回非零退出码，工具缺失明确标记为 skip 或 fail。
- [ ] 文档没有把 stub、host mock 或跳过的测试描述为已验证 RTL。
