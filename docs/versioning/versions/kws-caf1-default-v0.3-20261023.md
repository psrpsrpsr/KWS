# CAF1默认构建 v0.3（2026-10-23）

状态：默认入口修改及限定范围验收完成；SoC方案待用户认可，SoC RTL未改动。
起点`ce498d93ef471fb3d717ff1c35b340b7272f374b`，分支`codex/causal-rtl-v1`。
本版代码通过本目录对应Git提交定位；交接标签`kws-caf1-default-v0.3-20261023`
仅在独立恢复检查完成后建立，不改动任何旧tag/release。无远端推送。

## 行为与范围

- 根`rtl/v1/stream/kws_stream_profile.svh`无define时选择CAF1生成ROM。
- 通用RTL runner默认feature fixture为`build/kws_causal_fe_v1/stream_r1`；
  `kws_pcm_stream_tb`默认使用`stream_pcm_r2`。STA默认使用CAF1身份。
- 旧非因果ROM原字节保留，显式`--legacy-profile`；手工编译使用
  `KWS_STREAM_PROFILE_LEGACY`。历史P0–P4 campaign固定使用该开关。
- 自定义`--schedule-include`保留，和legacy互斥。默认配置拒绝旧fixture、
  CAU1 characterization和不匹配模型banks身份；不改变原数值ABI、模型、FE或算术。
- 构建选择不会自动初始化硬件模型SRAM；CPU/host仍需装载、核对并发布CAF1。
- 不修改用户提供的`soc/`和旧wrapper草案，不将SoC内旧NPU副本冒充最新因果RTL。
  [新接入方案](../../plans/kws_caf1_soc_integration_v1.md)已结合实际代码审查，待批准。

新增生成ROM是原认证产物的逐字节复制，未手编ROM：

| 身份 | 值 |
|---|---|
| model / program | CAF1 `0x43414631` / CFP1 `0x43465031` |
| image SHA256 | `471da8c85136cfe378605ca193ec355638417b87976414cd76b085f0c76af41f` |
| schedule SHA256 | `500423b0d59b9b02c6f51ecd397f355fbf75f3b6149d0c26a22d2eb67a612be0` |
| ROM SHA256 | `caedc0c2cb6ce82d1403b26a0c784dd8a0c27b8d844be961453866121e1b7a46` |

源模型和精度、RAM/MAC、长PCM指标继续引用v0.2且保留历史适用范围；本轮不重新标定。

## 本轮实际验证

Python使用`E:/miniconda/python.exe`，EDA使用Vivado/XSim 2021.1，串行运行。

```powershell
python -B -m unittest -v scripts.test_kws_default_profile scripts.test_kws_runner_lifecycle scripts.test_kws_causal_feature_validation
python -B build/kws_caf1_default_v03/run_checks.py
```

| 检查 | 结果及限界 |
|---|---|
| 单元测试 | 25/25 PASS；`build/kws_caf1_default_v03/tests_r2.log` |
| 默认CAF1 controller | PASS，无fixture/ROM选择参数 |
| 显式legacy controller | PASS，保留旧模型身份 |
| 默认CAF1 feature MODE=1 | PASS：3段各8帧，100224个列值、4416个PRE_LUT值、768个GAP int32；0组logits，因为尚未到首判决 |
| 默认PCM top | 编译/展开PASS，未执行PCM采样仿真 |
| 默认/legacy STA | 两种输入冻结及身份/define检查PASS（dry-run），未运行综合 |

六步汇总：`build/kws_caf1_default_v03/checks_r1/report.json`。
各child报告保留source/fixture SHA、完整命令和工具日志；本版归档同时保存冻结源码与fixture。
初次新测试使用Windows临时目录遇到ACL拒绝；改为`build/`下唯一目录并保留负fixture。
错误复现日志`tests_r1.log`和成功`tests_r2.log`同时归档，不把工具环境错误当DUT失败。

本轮没有重跑3秒PCM、长序列G4、准确率或物理时序；v0.2对应结果为历史证据。
SoC完整系统未编译/仿真，新增接入模块尚未实施。

## 归档与恢复

[本版release](../../../releases/kws-caf1-default-v0.3-20261023/README.md)保存895文件，
原始108,793,483 B，ZIP 22,689,074 B，SHA256：
`0e902a571c5e462b08b050fe2e59ca9908bc56e7ec3132a14afe84e5d542f498`。
其中21份只读SoC/旧草案输入快照仅用于方案追溯；独立top与SoC top去注释token完全相同。
原SoC目录不作为本版生产源码纳入Git。完整SoC工程须使用用户工程及后续批准的修改。

资产依赖：CAF1默认fixture来自v0.2/model-assets；测试旧模型需非因果baseline，
CAU1选择负例需v0.1归档。新版本并不重写这些资产。

独立检出`8114089`已恢复四包并通过本版895项资产原字节验证及5项profile测试，
CAF1 ROM SHA保持一致。恢复命令见release README，结果保存于
`docs/versioning/evidence/caf1_default_v03/recovery.json`。该检查只证明恢复/软件身份，
不声称在新checkout重跑过EDA。

代码提交为`5afde53`，随后`8114089`仅补充该认证ROM的`whitespace=cr-at-eol`属性：
最初暂存区diff检查将原始CRLF当作尾随空白，修正诊断属性后通过，ROM字节未改变。
最终交接提交只追加恢复证据和方案的回收超时/计数饱和分析，不再修改已验证RTL。
