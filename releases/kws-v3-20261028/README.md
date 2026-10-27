# V3 数字实现交付资产

配合受Git管理的源代码、`releases/kws-v3-model-g1-20261028/`模型资产使用。
本目录part-01至part-07保存7035项资产，part-08追加验收汇总与汇总工具快照。
各包`assets_manifest.json`逐项列出原字节SHA；`index.json`记录前7包的大小及ZIP SHA。
不得移动旧标签或覆盖已有资产；复验产生新build目录。

在项目根目录恢复（NebulaCore中先进入`targets/nc_a0_single_macro/`）：

```powershell
python -B tools/kws_revision_archive.py restore --archive-dir releases/kws-v3-model-g1-20261028
Get-ChildItem releases/kws-v3-20261028 -Directory -Filter part-* | ForEach-Object {
  python -B tools/kws_revision_archive.py restore --archive-dir $_.FullName
}
python -B tools/gen_kws_macro_profiles.py --check
python -B tools/gen_kws_soc_abi.py --check
python -B tools/build_kws_soc_manifests.py --check
python -B tools/summarize_kws_v3.py --selection build/kws_v3/acceptance_selection.json --out build/kws_v3/acceptance_recheck.json
```

恢复拒绝覆盖不同内容文件；冲突时使用新检出目录，不删除用户工作。
汇总命令重新认证17份通过报告及其冻结源码/fixture，并检查48k长流、四种组合、活动量和吞吐非空门槛。
这是证据复核，**不是重新运行RTL**。原失败报告也在归档中，尤其完整SoC展开失败不可改称PASS。

重新执行默认VB31/N32M4功能回归：

```powershell
python -B scripts/run_kws_stream_rtl.py --filelist tb/v1/stream/full_files.f --top kws_npu_stream_tb --seed 1028
python -B scripts/run_kws_stream_rtl.py --filelist tb/v1/stream/v3_macro_files.f --top abi2_cim_dense_engine_tb
python -B scripts/run_kws_stream_rtl.py --filelist tb/v1/soc/soc_str1_system_files.f --fixture build/kws_v3/stream_pcm_r2 --top soc_str1_system_tb --scenarios tb/v1/soc/v3_scenarios.json --seed 1028 --timeout 5400 --define XSIM --include-dir soc/pulp_npu_v2/rtl/axi/include --include-dir soc/pulp_npu_v2/rtl/common_cells/include --include-dir soc/pulp_npu_v2/rtl/uvm_1_2
```

也提供`make v3-feature`、`make v3-soc`、`make v3-check`入口。原`compile/unit/smoke`为历史代际，不能替代V3验收。
XSim默认路径适用于本机Vivado2021.1，可用`--xsim-bin`指定其他安装位置。
`scripts/check_kws_v3.py`同时运行旧工具回归，其部分旧模型测试依赖原始旧模型包或其历史归档；
这与V3冻结fixture的RTL复跑分开。数值工具需要NumPy/PyTorch；RTL只需恢复好的资产和仿真器。

活动对照的CAF1/VB31输入已冻结在`build/kws_v3/activity_inputs_r1/`，不必依赖原WAV路径才能复跑。
新模型test/validation报告及原checkpoint身份在G1归档；准确率重跑还需v0.01索引对应的原始数据/FE cache。

源码阶段为`86e9e93`，归档随后追加。独立恢复的准确提交与实际检查项见
`docs/versioning/evidence/kws-v3-20261028/recovery.json`。物理Macro、板级、CPU boot和全SoC展开边界见版本记录。
