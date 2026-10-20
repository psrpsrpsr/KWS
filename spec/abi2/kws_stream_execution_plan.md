# KWS 持续流式 RTL 实施与验收计划

本计划以当前生产 ABI2 W8A8 模型为对象，完成可综合的特征流 NPU、连续 PCM 前端及二者的直接连接。保持现有整窗接口、整数运算规则及 dense-CIM 路由。目标是有独立数值依据、可复现仿真和测量的实现；不以 Python 周期模型替代 RTL 证据，也不把 FPGA 综合报告当作 ASIC 功耗或时序签核。

## 最终验收目标

1. 一个 session 连续输入 PCM16；前端按 16 kHz、160-sample hop 生成 40 个 signed A8，逐帧进入 NPU。
2. 生产模型的逐帧列输出、GAP 滑动和、全部有效 12-logit 结果与独立连续流参考逐位一致。绑定模型、参数、LUT、调度及 fixture 哈希。
3. 真实计算路径使用现有 N64/M8 Macro-CIM 接口、NFU 和 shared post-op，无数字 dense fallback。
4. 覆盖预热、各类 ring 多次回绕、输入/输出停顿、停止、取消、错误后重启、重复外部 session ID；不丢帧、不重算 GAP、不发布半帧或旧 session 结果。
5. 受影响的既有整窗回归通过。现有用户未提交修改保持完整。
6. 用 RTL 周期统计证明在明确时钟及有界背压条件下能持续服务 100 帧/秒；提交综合资源与时序报告，包括未收敛路径和实际限制。模型本身 58-hop 前瞻单独列出。

物理麦克风 I2S/PDM 接收器、具体 SoC DMA/CSR 地址分配、ASIC SRAM 宏替换、工艺功耗签核不属于已有资料能确定的实现契约。提供同一计算时钟域内的 PCM valid/ready 接口；不可回压的采样源须通过有容量证明的接收 FIFO，并将 overrun 显式转换为会话故障。若必须新增上述产品接口才能完成指定集成，另列具体用户决策。

## 首版冻结选择

- 单 session、单帧执行、单节点在途；输入输出采用完整帧所有权。
- 生产 canonical 网络权重与现有 image 一致；识别率实验 alternate 网络权重不作生产数值 oracle。FE 系数单独按既有整数 profile 认证。
- `hold` 状态策略；WHC/C4 存储，depth 包含最新列。GAP 源 ring 为 102 槽。
- 保留非因果模型、原 SSN/RNE/saturation/SiLU 边界；不重训、不减少 58-hop 前瞻。
- 每个有效投影帧更新 GAP；当前 RTL 固定 `decision_period=1/decision_phase=0`，每个新完整窗口输出一次，16 kHz/160-hop 输入下为每 10 ms 一次。compiler 拒绝其他 period/phase；软件 oracle 的判决降频能力不是本版 RTL 特性。
- STOP 使用 DROP_TAIL：只输出真实未来上下文充分的窗口，不在输入端追加零伪装逐层边界 padding。
- ABORT/error 排空已接受事务并使全 session 状态失效；下一 session 重新预热。无半写状态回滚承诺。
- 内部 stream context 和生成的 companion schedule 不改变既有镜像字段含义；流式入口与整窗入口独立验收。

## 分阶段工作及退出条件

| 阶段 | 实施内容 | 必须通过的检查 |
|---|---|---|
| P0 | 模型/工具基线；生成 schedule、ring allocation、连续图与 packed-image 流式参考、fixture | 输入资产哈希校验；调度/容量/分支绑定负例；两条参考逐层及 logits 一致 |
| P1 | runtime stream context；CIM/NFU 时间寻址；ring store；GAP 状态 | temporal tap、膨胀、频率 padding、SSN、RESADD、new-old 位宽；legacy mode 不变 |
| P2 | stream top/controller；完整帧输入；逐节点提交；结果 framing | 360 帧基线 202 判决；关键列/GAP/logits 全比；多个 ring wrap；无零检查 PASS |
| P3 | START/STOP/ABORT/error、会话 generation、背压、模型装载锁 | 不重复提交、不串会话、部分写后失效；随机停顿恢复；受影响旧路径回归 |
| P4 | continuous FE 算术复用；连续窗口/PCM ring；40B交接；PCM→NPU | 独立 continuous FE golden；跨 16000 样本不反射；实际 FE 字节喂 NPU；端到端与恢复 |
| P5 | 周期观测、资源/时序测量、必要瓶颈优化、独立复核 | 同一源码快照下完整报告；吞吐条件明确；优化前后数值一致；限制不隐瞒 |

## 状态和时间契约

输入已处理帧号为 n，节点逻辑输出 q=n-lag。负 q 的节点不运行，读取负逻辑帧返回零。正逻辑帧缺失不能当零。ring 只在成功的列提交后发布对应有效性；地址截断前检查容量。不同残差分支按相同 q 对齐。

GAP 使用 INT32 持久和：S += sext(new) - sext(old)，分类时沿用原 SCALE 参数及 INT64/RNE/sat8，不再次除 101。第一个完整判决发生于零基输入 n=158；n=216 起判决不再依赖启动前补零。结果携带窗口结束帧和 session 身份。

## 验证矩阵

- 数值：时间 kernel 1/3/5、dilation 1/2/4/8、频率边界、SSN 五组、残差二/三支路、A8 极值、GAP new-old 符号扩展和量化。
- 时间：启动 0/1/100/101/158/159/216/217 边界，完整/不完整末帧，所有 ring 多次回绕。
- 协议：输入第首/中/末 beat 停顿，held logits，存储/参数/宏 backpressure，稳定 stalled payload。
- 恢复：等待输入、执行、状态写、GAP 更新、结果输出阶段取消；旧 owner 排空；相同外部 ID 新 session；配置在忙时拒绝。
- 系统：连续 FE 所有中间阶段或关键分界与独立 oracle；真实 FE 输出连接 NPU，不由 golden 代替 DUT 输入。
- 报告：source/fixture 哈希、工具版本、命令、seed、退出码、比较数量、未完成队列、性能计数；一次仿真内连续性与分批仿真明确分开。

## 验收状态（2026-10-15）

本轮最终目标已完成：P0–P4 的数值、协议、取消恢复、检查器负例和 MODE3 固定采样节拍验证均通过；受影响的七项整窗回归通过。P5 资源/静态时序测量已完成，25 MHz 预算下的持续输入已用真实 RTL 验证。物理 Macro、I/O hold、布局布线和 100 MHz 收敛仍按后文明确保留为物理集成边界；本结论是 RTL 功能、吞吐条件与综合层面的验收。

当前生产 image SHA256 为 `0968073eaf6bc61befb306953c574c52a15a8f78e57ae2c45e3ed21fc224bf6f`，调度 semantic SHA256 为 `09f5eed7dde67f8b2f9fb594d2fd7491662a4d7d908578745d44ea58b005ca27`，生成的 SV include SHA256 为 `f4959a58f4a3ba5fd8eecf714dbdd06c20191834133ec62a99146542414cdcc3`。资源优化没有改变这些数值/调度身份。

| 检查 | 实际验收结果 | 证据 |
|---|---|---|
| P0 软件契约/独立参考 | 34 tests，0 skipped；连续图和 packed-image 参考一致 | `build/kws-stream-validation-20261015-024031-f1b3c52a/campaign.json` 的 P0 步骤及日志 |
| P1 NFU/CIM | 228/5 cases；含 GAP 220 帧、K63、未对齐权重、多 OC 组和背压 | `build/kws-stream-rtl-20261015-022531-a92d7c23/report.json` |
| P1 状态 SRAM | 四 bank、原子越界拒绝、held response、flush/复位保留物理 RAM | `build/kws-stream-rtl-20261015-015310-b47e07eb/report.json`；该模块源码未再改变 |
| P2 完整特征流 | 同次仿真 360+173+8 帧；217 判决；2,094,284 个 A8、13,344 个 GAP INT32 全比对；最大帧 50,866 cycles | `build/kws-stream-rtl-20261015-024055-9d7ab053/report.json` |
| P3 控制恢复 | 18 个状态分别 ABORT/flush，16 负例、2 STOP/drain；89 session、933,452 次独立地址比较 | `build/kws-stream-rtl-20261015-024807-ef071b55/report.json` |
| P4 PCM ring | 4,766 检查；并发收样/释放、满环、回绕、非法释放和 held response | `build/kws-stream-rtl-20261015-022622-2e5c2220/report.json` |
| P4 连续 FE | 主会话 22,000 PCM/137 帧；含恢复共 17 terminal jobs、820 beats；五个算子取消均实际命中；pending=0 | `build/kws-stream-rtl-20261015-022634-b2913ebb/report.json` |
| P4 实际 PCM→FE→NPU，MODE0 | 32,000 PCM→199 帧→41 判决；760,276 A8、4,512 GAP32；加恢复共 766,812 A8；七种启动/终止边界与部分特征取消通过 | `build/kws-stream-rtl-20261015-022751-d9069a53/report.json` |
| P4 已发布 logits 后取消，MODE2 | 25,504 PCM→159 帧；1 判决两拍分别停顿后完整送出；592,756 A8、3,232 GAP32；帧仍完整计入提交 | `build/kws-stream-rtl-20261015-023501-5fc768f6/report.json` |
| P4 实际 25 MHz / 16 kHz 定时输入，MODE3 | 32,000 PCM→199 帧→41 判决；7,960 feature A8、760,276 node A8、4,512 GAP32、492 logit A8 全比对；采样期限错过 0，最大接收等待 1 cycle | `build/kws-stream-rtl-20261015-024950-a2e9f748/report.json` 及 `audit.json` |
| 检查器负例 | 独立翻转一个 expected bit，分别命中 `COLUMN mismatch` 与 `CONTINUOUS_FE_CHECKER_FAIL` | 两个 campaign 的 negative 步骤：NPU `024031-f1b3c52a`，FE `022622-c4565644` |

两份 campaign 的实际范围分别是 P4（`022622-c4565644`）和 P0/P2/P3（`024031-f1b3c52a`），分别完成 5/4 个步骤，无 `not_run`。MODE3 后补为独立运行，并由同一 campaign 审计函数检查真实执行、非零比较、采样期限及冻结 fixture 绑定，记录于其 `audit.json`。P1、旧整窗回归和 P5 也单列，不冒充由这两份 campaign 执行。P0 是当前工作区软件测试记录；RTL runner 额外保留完整源/fixture 冻结副本和逐项哈希。最终 NPU、连续 FE、PCM 的 **DUT RTL/生成 ROM** 与对应综合快照一致；MODE0、MODE2 和后补 MODE3 的 TB 有明确版本差异，新增测试不改变 DUT。

旧整窗回归实际执行命令：

```powershell
python scripts/run_abi2_rtl_regression.py --test abi2_model_mem_tb --keep
python scripts/run_abi2_rtl_regression.py --test abi2_runtime_pkg_tb --test abi2_nfu_engine_tb --test abi2_cim_dense_engine_tb --test abi2_shared_postop_tb --test abi2_execute_fabric_tb --test abi2_kws_full69_e2e_tb --keep
```

两条命令退出码均为 0，分别报告 1/6 tests PASS；保留目录为 `build/abi2-rtl-regression-b4d53bba34864150ae6ab5c101546bbf` 与 `build/abi2-rtl-regression-6123c173182b456488334704693c0ec1`。旧 runner 的 PASS 输出由本次执行确认，但它没有新 runner 的逐工具持久日志/完整源快照；不将其证据格式夸大成新 campaign 格式。

## 已实现模块与数据流

| 模块/文件 | 当前职责 |
|---|---|
| `rtl/v1/stream/kws_pcm_stream_top.sv` | PCM 系统入口；先启动 NPU 并完成预检，再启动 FE；检查五拍特征包身份；统一 STOP/ABORT、子模块排空和 DONE。 |
| `rtl/v1/frontend/kws_fe_continuous_top.sv` 及 `kws_fe_continuous_pcm_ring.sv`、`kws_fe_continuous_frame_win.sv` | 1024-sample PCM ring、连续窗口地址、单 scratch/共享乘法服务、40B 完整帧发布；复用原 FFT/POWER/MEL/LOG 数值运算。具体契约见 `spec/frontend/kws_fe_continuous_contract.md`。 |
| `rtl/v1/stream/kws_npu_stream_top.sv` | 独立特征流入口；装配预检、模型存储、状态存储和 ABI2 execute fabric，并对外保留真实 Macro-CIM 引脚。 |
| `rtl/v1/stream/kws_stream_ctrl.sv` | 固定生产调度、各 tensor ring 指针、时间/残差对齐、节点提交、窗口结果 framing、会话取消与排空。 |
| `rtl/v1/stream/kws_stream_state_store.sv` | 四 lane A8 状态存储及握手、边界检查。物理旧数据可保留，使用权限由本会话的调度/有效性决定。 |
| `rtl/v1/abi2/abi2_cim_dense_engine.sv`、`abi2_nfu_engine.sv`、`abi2_execute_fabric.sv` | STREAM_SUPPORT 扩展时间寻址、持久 GAP 和 generation；保留原整窗入口。CIM 使用固定 OC/parity 权重 banks 与寄存地址流水，数值仍通过外部 Macro 完成。 |
| `tools/compile_kws_stream_schedule.py`、`tools/kws_stream_reference.py`、`tools/kws_stream_assets.py`、`tools/kws_continuous_fe_reference.py` | 生成 companion schedule 与独立期望，验证模型身份、布局和连续数值；`generated/stream/kws_stream_schedule.svh` 是生成物。 |

正常数据流为 `PCM16 → 连续 FE → 5×64-bit 特征包 → NPU 历史列/ring → CIM/NFU/post-op → INT32 GAP → 2×64-bit logits 包`。直接使用 NPU 时，host 替代 FE 提供同格式的 40B 特征帧。PCM 集成中的 feature trace 仅供观察；DUT 输入来自实际 FE 输出。

## Host 使用顺序与结果格式

所有数据传输均在时钟上升沿 `valid && ready` 时发生；被背压的 valid、payload 和身份须保持稳定。两个入口都只允许一个 session；held DONE 仍算 busy。

1. 在 idle 装载与冻结模型一致的 weight、parameter、LUT banks，等待对应 `*_load_commit_o`，检查 LUT bounds error。START 接受的同拍就锁住加载，直到 DONE 被确认并重新 idle；不能边运行边换模型。descriptor/schedule 已编译入硬件，不通过这些端口动态加载。
2. host 确认数据完整后置 `model_ready_i=1`，携带完整 32-bit `session_id_i` 和 `model_image_sha256_i` 发 START，保持到 `start_ready_o`。该 SHA 是 **host 对已装载内容的声明**：RTL 只与冻结常量比较，并检查参数/程序合法性，不在硬件中计算 bank 内容的 SHA，也不能识别“正确 SHA 配错误权重”。host 必须负责实际内容一致性。
3. 等待数据入口 ready。PCM 入口按时间顺序送 signed PCM16；NPU 入口每帧送五个 64-bit beat，帧号从零连续递增，全部五拍携带相同 `input_frame_i`，仅第五拍 `input_last_i=1`。字节 lane `b` 存 band `8*beat+b`。完整帧接收后才执行；不可把零字节当作缺失数据或静音停算指令。
4. 持续接收 logits，允许有界背压。正常结束时，直接 NPU host 应在第五拍已接受后发 STOP；半包 STOP 产生 framing 错误。PCM 系统可在任意采样边界发 STOP，该拍不接受新 PCM；FE 先输出已接受样本能组成的完整帧，再由封装 STOP NPU。STOP 不补右侧音频、特征或模型未来帧。
5. 需放弃会话时发 ABORT，并继续接收已经显示 valid 的 logits 包。内部未发布工作取消；已接受的外部事务排空；已发布两拍结果保持到 LAST。PCM 封装还会消费并丢弃已发布 FE 包的剩余拍，避免前端被堵住。ABORT/错误后重新 START 必须从帧零预热，外部 session ID 可以重复。
6. 等待 `done_valid_o`，读取 status、session 和统计，再以 `done_ready_i` 确认。DONE 前不能复用旧状态或改模型。`stop_i`/`abort_i` 是会话内请求电平，至少保持一个有效时钟边沿；直接 NPU host 将其与 START 分开，PCM 封装额外处理 START 同拍 STOP/ABORT。

每次分类输出两个 64-bit beat：第一拍包含 class 0..7 的 signed INT8 logits；第二拍低四字节包含 class 8..11，高四字节固定为零 padding。每个 beat 的低位字节对应较小 class index；`output_last_o` 仅第二拍为 1。这是模型量化输出，不是概率、softmax 或唤醒事件。

结果身份由同会话保持的 `session_id_o`、`output_window_end_o` 和 `output_startup_context_o` 共同描述，两拍及其停顿期间保持一致。输入零基帧 n 的结果窗口末帧为 `n-58`，窗口为 `[n-158,n-58]`。首个结果在 n=158，窗口 `[0,100]`；n=158..215 的 startup 标志为 1，表示仍使用启动前的层级零上下文；从 n=216 起为 0。固定 58-hop 前瞻及预热不会被流式状态复用消除。

`frames_committed_o`、`decisions_o` 是本会话完整提交数量；`fe_frames_emitted_o` 是 PCM 封装中 FE 已完成发送的完整包数，取消排空可能使其与 NPU 提交数不同。`max_frame_cycles_o` 是本次运行观察到的帧处理最大周期，包含所遇停顿，不等同于无背压计算延迟。`macro_program_count_o`/`macro_compute_count_o` 来自 CIM engine，每个 CIM command 重新计数，表示当前或最后一个 CIM op；不是整帧/整会话总量，不能直接拿它们乘能耗单价估算会话功耗。

## 状态码与取消域

| `status_o` | 含义 |
|---|---|
| `0x00` | STOP 正常完成。 |
| `0x01` | model_ready 未就绪或 host 提供的 image SHA 不匹配。 |
| `0x02` | ABORT 完成。 |
| `0x03` | 程序/参数预检拒绝。 |
| `0x04` | 特征帧号、LAST 或 STOP 时半包错误。 |
| `0x05` | 输入写入或结果读取的状态存储错误。 |
| `0x06` | 生成 descriptor 解码失败。 |
| `0x07` | 执行错误，或 retire 的身份/输出计数不匹配。 |
| `0x08` | NPU 帧计数到达不可回绕边界。 |
| `0x40` | PCM 封装报告 FE 内部错误或计数上限。 |
| `0x41` / `0x42` / `0x43` | PCM 封装分别发现 FE completion 身份、feature 包 framing、NPU completion 身份/先后关系错误。 |
| `0xff` | NPU controller 非法内部状态。 |

PCM 封装透传 NPU 错误码，真实错误优先于 ABORT，保留首次真实错误。独立 FE 的 `done_status_o` 是另一个 2-bit 编码：0=STOP，1=ABORT，2=内部错误/上限，不能按系统 status 解读。

`flush_i` 是 hard flush：立即丢弃会话和包，不产生 DONE。它必须覆盖同一取消域内的 FE、NPU、存储响应、Macro-CIM responder 和外部输出接收端。不能只清 controller 后允许旧 Macro 响应进入新 session；顶层 Macro 引脚没有替外部物理宏生成 reset。软 ABORT 则保留 responder，按已接受请求排空，不应拿 hard flush 代替。重新 START 清 logical ownership/generation/GAP；RAM 不需全阵列擦零，也不能因此允许旧 owner 继续返回数据。

## 复现和证据范围

在仓库根目录执行，需已有生产 `build/w8a8_program`、lowering IR、认证 model-bank fixture 及本地 Vivado/XSim 2021.1；脚本不下载训练数据。默认 campaign 串行执行 P0–P4，重建派生 fixture，并包含数值比较和协议检查：

```powershell
python scripts/run_kws_stream_validation.py --negative
```

已有完整 fixture 时可复用；多阶段只使用一个 `--stage`，后接所选阶段。`--smoke` 是短测，不能代替完整网络或发布 logits 后 ABORT 的验收：

```powershell
python scripts/run_kws_stream_validation.py --skip-fixtures --negative
python scripts/run_kws_stream_validation.py --stage P0 P2 P3 --skip-fixtures --negative
python scripts/run_kws_stream_validation.py --stage P4 --skip-fixtures --smoke
```

完整 P4 包含 PCM ring、长连续 FE、PCM 系统 MODE0、独立 MODE2（首个 logits 两拍分别背压后 ABORT）以及 MODE3（25 MHz 实际仿真时钟、16 kHz 定时 PCM 输入）。单独复现 MODE3：

```powershell
python scripts/run_kws_stream_rtl.py --filelist tb/v1/stream/pcm_files.f --top kws_pcm_stream_tb --plusarg MODE=3
```

MODE3 检查每个采样截止期及数值结果，仍须用独立 STA 证据证明相同时钟下的硬件路径可实现。负例只在命中特定数值 checker fatal 时通过，编译失败、缺 fixture、watchdog 或其他 fatal 不算负例成功。Python 测试跳过、只编译未执行、零比较或缺 PASS 计数均不能形成 campaign PASS。

独立 OOC 综合/静态时序测量使用相同 part 及报告中明示的临时 I/O budget：两个子 top 以 10 ns 检查，完整 PCM 集成 top 以 40 ns（25 MHz）检查。调度限制为一次一个 XSim、一次一个 Vivado；可允许不同工具并行，但分别保留冻结输入与报告：

```powershell
python scripts/run_kws_stream_sta.py --targets npu frontend
python scripts/run_kws_stream_sta.py --top kws_pcm_stream_top --filelist tb/v1/stream/pcm_files.f --period-ns 40
```

最终证据索引逐项记录：阶段/top、命令和 mode/seed、DUT RTL/生成调度/TB/fixture 各自哈希、执行/退出状态、比较计数、恢复/背压命中、预期失败 marker、报告路径。campaign 的 `excluded_stages` 与 `not_run` 必须显式保留；既有整窗回归和 P5 单独列出。P5 同时给出内部寄存路径与外部 I/O 路径、资源口径、约束和未收敛项；工具执行成功不代表时序通过。合并最终证据须确认 DUT RTL 与生成调度内容一致；同一 DUT 的不同 TB 版本可分别证明不同场景，但需注明 TB 变化，不能宣称整个 source tree 哈希相同。不同 DUT 版本的历史数值不合成当前版本的验收结论。

本交付仍是同 clock 的 PCM/feature valid-ready 与 Macro-CIM 逻辑边界：不覆盖 I2S/PDM、CDC、板级复位、真实麦克风无法停采时的 FIFO 容量证明、SoC 总线寄存器映射、物理 Macro 时序、布线后签核和功耗。实际采样丢失必须显式终止并重启会话；当前 PCM ring 不保证无限输出背压下仍能接收。当前固定模型拒绝不匹配的身份，尚不是可热切换任意网络的通用运行时。

## P5 资源与时序实测

以下均为 Vivado 2021.1、`xc7a100tcsg324-1`、OOC 综合后未布局布线结果。LUT 使用 `report_utilization` 的 Slice LUTs 口径，BRAM 使用 36 Kb 等效 tile（一个 RAMB18 算半个）；不混用 LUT primitive 数量。外部 Macro-CIM 保留为引脚，本表不含物理计算宏面积。

| 测量对象 | 时钟约束 | Slice LUT | FF | BRAM tile | DSP | setup WNS |
|---|---:|---:|---:|---:|---:|---:|
| 初版流式 NPU 原型，优化前 | 10 ns | 116,685 | 81,077 | 19 | 103 | −17.609 ns |
| 优化后流式 NPU | 10 ns | 20,507 | 11,960 | 27 | 91 | −11.843 ns |
| 优化后连续 FE | 10 ns | 4,141 | 4,329 | 5.5 | 4 | +0.929 ns |
| 优化后完整 PCM→NPU | 40 ns | 25,065 | 16,630 | 32.5 | 95 | +18.157 ns |

首行是本次实施的初版流式原型，不是改动前整窗 NPU 的面积基线。优化后的独立 NPU LUT 减少约 82.4%，代价是权重 RAM 明确映射 BRAM、缓存转置和地址流水增加周期；必须结合下节真实周期判断吞吐。CIM 自身从 74,785 LUT 降至 1,983 LUT；model memory 从 65,850 FF 降至 10 FF；controller 从 8,202 LUT 降至 3,186 LUT。状态 SRAM 已分配地址容量为 4×4,895=19,580 B，包括当前列、中间列及 C4 对齐空间；它与算法报告的 14,752 B 纯历史状态不是同一口径，不能把字节下降直接当作 FPGA/ASIC 面积或功耗下降。

报告索引：

- 原型基线：`build/kws-stream-sta-20261015-015214-6a42a386/summary.json`。
- 优化 NPU：`build/kws-stream-sta-20261015-022011-f4b40ba7/summary.json` 中 **npu target**。该批次 frontend 因 Vivado 读取安装目录 Tcl 文件的瞬时失败未完成，不能将整个批次标为 PASS；随后独立重跑成功。
- 优化 FE：`build/kws-stream-sta-20261015-022559-a14ea115/summary.json`。
- 完整 PCM：`build/kws-stream-sta-20261015-022845-c2fa67b7/summary.json`；各 target 的 `reports/` 内保留 utilization、check_timing、setup/hold paths、实际 XDC 和 checkpoint。

完整 PCM 顶层资源占参考器件 LUT 的 39.53%、BRAM 的 24.07%、DSP 的 39.58%。`check_timing` 没有缺时钟、内部未约束 endpoint、缺输入/输出 delay 或组合环；未推断 latch，也无未解析 blackbox。内部寄存器间 hold 最差 +0.090 ns；临时 I/O budget 下整体 hold 仍为 −0.389 ns，主要在输入直达 RAM 的路径，须由真实边界时序及布局布线解决。OOC 未绑定实际时钟源位置，报告中的 clock delay/skew 也是估算值。

100 MHz 的 NPU setup 尚未收敛：当前关键路径为 controller 节点 ROM → descriptor 合法性/地址解码 → command 寄存器使能，数据路径 21.357 ns。本轮选 25 MHz 作为实时验证的计算预算，40 ns 综合 setup 为正；这不等于布线后的频率或 hold 签核。后续若产品要求 100 MHz，需拆分 descriptor 解码/合法性流水，并连同 shared post-op 等后续路径继续收敛；没有通过 false-path 或 multi-cycle 例外掩盖这些路径。

## 周期与 Macro 条件

25 MHz 下每 10 ms hop 有 250,000 cycles。MODE0 快源 PCM 测试的 199 帧会话使用 16,155,644 cycles，实际 feature LAST→LAST 最大间隔 80,909 cycles，NPU 帧处理最大 50,857 cycles。这些是 10 ns 仿真时钟下的周期计数，25 MHz 此处仅作预算换算；真实 25 MHz、16 kHz 固定供样另用 MODE3 验证。MODE0 证据为 `build/kws-stream-rtl-20261015-022751-d9069a53/03-xsim.log`。特征交接间隔包括 FE、NPU 交接和所遇背压；FE 算下一帧时可与 NPU 当前帧重叠。不能把两者解释成彼此独立的固定延迟，也不能把观察最大值当作任意外设的 WCET。

上述会话从实际 Macro 引脚计得 224,032 次 program、31,178 次 compute。绑定的 `tb/v1/models/abi2_cim_macro_model.sv` 是功能模型：program ready 恒为 1，受理后下一拍由 engine 看见 done；compute ready 每四拍仅一拍为低，受理后第四个后续边沿由 engine 采到结果。输出 ready 使用七拍周期、其中四拍接收的模式。真实物理宏若延迟/背压更大，必须重新计入预算；本报告不把模型时序当作物理宏实测。

当前模型的正常算术循环由 descriptor 和窗口阶段决定，没有按 PCM 值跳算：FFT 固定九级、POWER 257 项、MEL 493 项、LOG 40 项，量化和前导位搜索也保持固定阶段。外部握手和供样相位仍影响等待；固定节拍 MODE3 的结果另列于最终验收索引。算法本身保留 58-hop 前瞻；第一组完整 logits 至少需 25,504 个 PCM 样本（约 1.594 s），不是几万计算周期就能消除的启动等待。

MODE3 使用实际 40 ns 仿真时钟，样本到达间隔交替为 1,562/1,563 cycles。START 后先等预检完成、PCM ingress ready，再固定采样 epoch；此后 deadline 不随 ready 重新安排。启动 arming 为 3,381 cycles（135.24 μs），明确不是已经开始连续接收的时间。32,000 个样本的采样区间为 50,000,001 cycles，整个会话为 50,003,394 cycles；无采样期限丢失，只有一次 1-cycle 接收等待。相邻完整 feature 交接最大间隔为 250,000 cycles，NPU 最大帧处理为 50,854 cycles。结果确认在所用 Macro 延迟、输出背压和预检后开始供样的条件下，持续处理 16 kHz PCM / 100 feature 帧每秒成立；未扩大为任意物理宏、任意背压的通用 WCET 或无限时长形式证明。

