# V3 stream_r1 fixture 直接交付 R1

日期：2026-11-05。仅补充可直接检出的仿真数据，不修改 RTL、模型数值、调度或既有发布资产。

将 `build/kws_v3/stream_r1/` 的全部 93 个文件（20,316,796 B）纳入 Git，包括 model、fixture、pcm_fixture 和 schedule 文件。原始字节全部与既有 `releases/kws-v3-model-g1-20261028/` 或 `releases/kws-v3-20261028/part-07/` 清单一致；旧归档及标签保持不动。Git 属性禁止换行转换；其他 build 产物仍忽略。

逐文件 SHA-256 见 [清单](../evidence/kws-v3-stream-fixture-r1-20261105.json)。在项目根目录（NebulaCore 中先进入 `targets/nc_a0_single_macro/`）校验：

```powershell
$m = Get-Content docs/versioning/evidence/kws-v3-stream-fixture-r1-20261105.json -Raw | ConvertFrom-Json
foreach ($f in $m.files) {
  if ((Get-Item -LiteralPath $f.path).Length -ne $f.bytes -or (Get-FileHash -LiteralPath $f.path -Algorithm SHA256).Hash.ToLowerInvariant() -ne $f.sha256) { throw "Fixture mismatch: $($f.path)" }
}
python -B scripts/run_kws_stream_rtl.py --filelist tb/v1/stream/full_files.f --fixture build/kws_v3/stream_r1 --top kws_npu_stream_tb --seed 1028
```

本轮检查范围：93 项归档与原字节匹配、源/目标 Git blob 匹配、全新导出中的文件 SHA、VB31 ROM/schedule/model 绑定以及 diff whitespace。没有重新运行 RTL 仿真，不新增功能 PASS，也不代表门级 SAIF 或物理功耗签核。

此 TB 读取 DUT 内部层次用于中间值评分；综合后名称、层次及 RAM 实现可能变化。直接提供 fixture 不会消除这一门级适配要求。`build/` 清理仍会删除工作副本，届时从 Git 检出或按旧 release 流程恢复。

本次发布只映射上述 fixture、属性和交付说明，不同步其他未提交工作或无关源码迭代。目标为 NebulaCore 的既定 feature 分支。
