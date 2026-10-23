# NPU SoC wrapper v0.4：源码配套资产与证据

模型沿用 CAF1 v0.2，新增 NPU 侧 STR1 wrapper 和真实 SoC 边界验证。
完整范围、实际 PASS/FAIL 与局限见
[版本记录](../../docs/versioning/versions/kws-soc-npu-v0.4-20261023.md)。

`parts.json` 列出全部分包，各 `part-*/assets_manifest.json` 保存逐文件及 ZIP SHA-256。
各包互斥，按名称恢复全部分包；不要只恢复其中一包就宣称证据完整。
归档保存选中运行的冻结 source/fixture、命令/日志/report，剔除模拟器工作库、波形和缓存。
`build/kws_soc_v1/fixture` 是本轮合并的可复用 fixture；不需要重新访问原 WAV。
失败日志保持原内容；早期手动停止目录以 `manual_stop.txt` 为停止依据。

## 独立恢复

在仓库根目录创建全新的独立检出，不修改当前工作区：

```powershell
git worktree add --detach build/recovery-soc-user kws-soc-npu-v0.4-20261023
Set-Location build/recovery-soc-user
$socParts = Get-ChildItem releases/kws-soc-npu-v0.4-20261023 -Directory -Filter 'part-*' | Sort-Object Name
foreach ($socPart in $socParts) {
    python -B tools/kws_revision_archive.py verify --archive-dir $socPart.FullName
    if ($LASTEXITCODE -ne 0) { throw 'Archive verification failed' }
    python -B tools/kws_revision_archive.py restore --archive-dir $socPart.FullName
    if ($LASTEXITCODE -ne 0) { throw 'Restore failed' }
    python -B tools/kws_revision_archive.py verify --archive-dir $socPart.FullName --check-worktree
    if ($LASTEXITCODE -ne 0) { throw 'Restored hashes differ' }
}
python -B tools/gen_kws_soc_abi.py --check
python scripts/run_kws_stream_rtl.py --filelist tb/v1/soc/top_files.f --top kws_soc_top_tb --fixture build/kws_soc_v1/fixture --plusarg SAMPLES=16416 --plusarg MIXED=1 --timeout 2400
```

最后一条需要本机 XSim 2021.1；运行会建立新报告，不覆盖归档。
旧 v0.1/v0.2 软件回归需要对应版本资产，详见旧 release；不要用缺少历史资产的错误冒充新RTL失败。

## 用户 SoC 输入

完整 `soc/pulp_npu_v2` 属于用户提供工程，本提交不将整份工程导入 Git。
boundary 仿真的实际 SoC 源/头文件原字节保存在该运行的 `source/soc/` 下；
审计相关 manifests 和关键系统源码另存于 `build/kws_soc_v1/soc_inputs/`。
独立检出若要重跑 boundary，可将已恢复运行
`build/kws-stream-rtl-20261023-173152-743a7a8f/source/soc/`
下的文件按原相对路径复制到独立检出的 `soc/`，只补缺失文件，相同文件保留，冲突先停下检查。
然后运行版本文档中的 boundary 命令。该子集只支持边界测试，不足以重建完整 SoC。

恢复校验只证明保存的原字节可恢复，不等于重新运行全部 EDA 或完成物理签核。
本版没有远端发布。
