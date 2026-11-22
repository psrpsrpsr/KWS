# KWS V3 生产 RTL 目录整理 R1

日期：2026-10-28。产品版本仍为 V3；本轮只整理源码路径与构建工具，不改变模型、数值 ABI、RTL 逻辑或 STR1 行为。

## 当前源码入口

| 用途 | 路径 |
| --- | --- |
| SoC 挂载顶层 | `rtl/kws/soc/abi2_kws_axi_top.sv` |
| 完整生产 NPU filelist | `rtl/kws/soc/files.f` |
| 特征流 NPU | `rtl/kws/stream/kws_npu_stream_top.sv`、`rtl/kws/stream/files.f` |
| PCM 流顶层 | `rtl/kws/stream/kws_pcm_stream_top.sv`、`rtl/kws/stream/pcm_files.f` |
| 连续 FE 与表 | `rtl/kws/frontend/` |
| 共享计算引擎 | `rtl/kws/compute/` |
| AXI-Lite / CSR | `rtl/kws/control/` |
| SoC 清单 | `soc/pulp_npu_v2/rtl.json`、`sim.json`，以及对应 `.sources.txt` |

55 个源码、表头和入口文件迁移，完整映射见 [机器可读清单](kws_rtl_layout_r1.json)。
`frontend/files.f` 保留连续 FE 两个测试顶层，供独立回归；集成请使用 `soc/files.f`，其中不包含 testbench。
生产清单只引用 `rtl/kws/` 与 `generated/`。遗留有限任务/A24 模块留在 `rtl/v1/`，其 filelist 已指向共享模块的新位置。
`tb/v1/` 保留测试名称；`abi2_` 表示协议/数值 ABI，不是产品版本号。
SoC 工程名称 `pulp_npu_v2` 不在本轮改名范围，清单已实际选择 V3 生产 RTL，目录名不代表挂载旧 NPU。

## 构建与回归

所有命令从项目根目录执行；NebulaCore 中先进入 `targets/nc_a0_single_macro/`。
2026-11-05 起，`build/kws_v3/stream_r1/` 随 Git 直接检出，完整特征流 TB 无需另解压此目录；[交付与 SHA 校验](../versioning/versions/kws-v3-stream-fixture-r1-20261105.md)。其他模型/fixture 按 `releases/kws-v3-20261028/README.md` 恢复，历史文档中的旧源码路径用本页映射替换。

```powershell
python tools/check_kws_rtl_layout.py --output build/layout-check.json
python tools/build_kws_soc_manifests.py --check
python scripts/check_kws_v3.py --out build/layout-checks --gcc gcc
python scripts/run_kws_stream_rtl.py --filelist tb/v1/stream/full_files.f --fixture build/kws_v3/stream_r1 --top kws_npu_stream_tb --seed 1028
python scripts/run_kws_stream_rtl.py --filelist rtl/kws/frontend/files.f --fixture build/kws-continuous-fe-fixture-20261015 --top kws_fe_continuous_tb --top kws_fe_continuous_pcm_ring_tb --seed 1028
python scripts/run_kws_soc_compile.py --exclude-unused-tbtools
```

编译脚本会冻结实际依赖与 include；完整 SoC 快照包含新目录和遗留目录。
FE 历史证据审计支持新旧路径角色，但仍按实际文件路径和 SHA 验证内容，不把不同源码版本混为一份验收。
旧报告、研究交付副本、旧标签及 `releases/` 既有归档不改写；新版 SoC 清单包为 `filelists_v3_layout_r1.zip`。

## 验收边界

2026-11-02 补充：Linux 完整 CPU/SoC runner 在 `scripts/fullsoc/`，测试源在
`tb/v1/soc/fullsoc/`。Questa 保留 fpnew/FPU 完成了 CPU 启动、20k PCM 及主动 STOP
联调，见 [新记录](../versioning/versions/kws-v3-fullsoc-cpu-r1-20261102.md)。
下述 XSim 限制是原工具的历史结果，不能与 Linux Questa 验收混同。

见 [本轮版本与证据](../versioning/versions/kws-rtl-layout-r1-20261028.md)。
完整 SoC 的 XSim 展开仍受原 `fpnew_pkg.sv:340` 限制，本轮未宣称 CPU 启动或物理签核。
旧 `check_abi2_rtl_policy.py` 的全禁 `initial` 规则仍会拒绝 V3 已有的 Macro profile 冲突检查；
本轮更新路径白名单，保留该诊断，不删除 RTL 检查或放宽安全规则来制造通过。
