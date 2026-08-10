# Documentation index

- [architecture.md](architecture.md)：v0.1 范围、模块边界、端到端状态流和完成标准。
- [interfaces.md](interfaces.md)：descriptor、寄存器、opcode、错误码及 ready/valid 契约。
- [data_path_spec.md](data_path_spec.md)：上游未冻结部分的 provisional payload、AXI、buffer、Macro 与 trace 契约。
- [integration.md](integration.md)：目录职责、统一命令、模块交付清单和 M0–M6 里程碑。
- [known_limitations.md](known_limitations.md)：当前真实 payload 闭环的验证边界和下一步缺口。

发生冲突时，应先暂停集成并同步修正 C 常量、SystemVerilog package、本文档和测试，不以任何单一副本默认为真值。
