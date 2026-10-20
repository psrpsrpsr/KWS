# 逐帧流式执行（BC-ResNet-1 W8A8）：参考实现、评估脚本与已有结果

打包日期 2026-10-13。内容取自 KWS-NPU 评估项目的 `main`（提交 `91a3bfe`），只含逐帧流式执行相关的部分。
`bundle/` 里带了你方提供的两份导出包（网络权重、前端常数、golden 数据）的原样拷贝，解包后可以直接运行。

## 1. 算法是什么

同一个导出的整数网络，在连续的特征帧（每 10 ms 一帧，40 个 mel 频点）上有两种执行形式：

- **整窗重算**：每次判决把最近 101 帧从头算一遍；每个卷积在窗口两端做时间方向的零填充。
- **逐帧流式**：每来一帧，只算每个张量新的一列；后面还要读的列留在 ring 里（状态）。
  分类器前的时间平均改成最近 101 帧上的滑动和，其后的层只在判决时运行，最快每帧判决一次。

算术（权重、量化、舍入）与导出的整数模型完全相同，流式只改变“每一层看到哪些帧”：
流的内部没有时间方向的零填充，因此流式的判决与整窗的判决**不是逐位相同的**，识别率要分别测（见第 4 节）。

状态分三类（定义见 `src/kwsnpu/streamform.py` 文件头）：`line`（时间方向有核的卷积要保留的过去帧）、
`delay`（残差相加处较早到的一路等待的帧）、`window`（时间平均保留的 101 帧）。

## 2. 目录

| 路径 | 内容 |
|---|---|
| `src/kwsnpu/streamexec.py` | 流式执行的参考定义（115 行，先读这个）：`stream_logits`（流式）、`window_logits`（整窗重算）、`running_sum` |
| `src/kwsnpu/framemachine.py` | 真正一帧一帧执行、带显式状态 ring 的模型：`schedule`（各节点的滞后与 ring 深度）、`program`（一帧的步骤）、`FrameMachine.push`（逐帧执行）、`cost`（周期）。其 logits 与 `stream_logits` 逐位相同 |
| `src/kwsnpu/bcresnet.py` | 导出包的加载与整数执行（`load_bundle`、`run_integer`），以及 `cumulative_context`、`streaming_buffers` |
| `src/kwsnpu/frontend.py` | 定点 log-mel 前端 |
| `src/kwsnpu/streamform.py`、`gapring.py`、`winstream.py` | 不依赖权重的计数模型：状态、访存、滞后，整窗与流式随判决间隔的对比 |
| `src/kwsnpu/` 其余文件 | 上面几个模块的依赖（`mapping`、`mapexec`、`cimsched`、`cimmacro` 是 `framemachine` 把一帧映射到 PE 上时用的；`aon`、`memcim`、`npu`、`model`、`execplane`、`scenario`、`utils`） |
| `scripts/stream_eval.py` | 识别率评估：前端核对、孤立片段、拼接成流后的整窗与流式 → `results/stream/` |
| `scripts/frame_plane.py` | 逐帧执行的时序、状态、步骤、周期，与 `stream_logits` 的逐位比对 → `results/frame_plane/` |
| `scripts/window_stream.py` | 整窗与流式的开销对比 → `results/window_stream/` |
| `tests/` | 上述模块与脚本的测试 |
| `configs/` | 脚本读的配置（JSON）。`memcim.json` 里的能耗常数是占位假设 |
| `results/` | 已有的运行结果（第 3 节） |
| `docs/window_vs_stream_note38.md` | 设计笔记“整窗重算与逐帧流式”一节的原文：结论一览、逐个问题、还没有量的、方法与来源 |
| `docs/terms.md` | 用词表 |
| `bundle/` | 两份导出包的原样拷贝，见 `bundle/README.md` |

## 3. 已有结果

每个目录有自己的 `README.md`（生成命令、各文件含义）和一份 `.md` 报告；`.html` 可离线打开。

| 目录 | 内容 | 本包内能否重新生成 |
|---|---|---|
| `results/stream/` | 识别率：孤立片段、整窗重算、流式；按窗口偏移、按判决间隔 | 能（需要数据集） |
| `results/frame_plane/` | 逐帧执行：各节点滞后、状态清单、一帧的步骤、周期、逐位比对 | 能 |
| `results/window_stream/` | 整窗与流式：每次判决的 MAC、访存、存储、周期，随判决间隔的变化，冷启动，状态的保持与读写 | 能（只读本包内的其他结果） |
| `results/kws_patterns/` | 多个 KWS 网络流式执行时共有的数据流形式；输入不变时停算 | 否，仅数据 |
| `results/quiet_stats/` | 安静输入下重复帧的实测 | 否，仅数据 |
| `results/stream_chain/` | 音频到事件的整条流式链路（前端、网络、控制器） | 否，仅数据 |
| `results/exec_plane/`、`results/access_trace/`、`results/hw/nc_probe/`（只带了说明和 `descriptors.csv`） | `window_stream.py` 和 `frame_plane.py` 读的输入（整窗数据通路的计数与 RTL 仿真读数） | 否，仅数据 |

`results/` 里只有计数和统计量，没有权重、activation 或特征的数值；输入用 sha256 标识。

## 4. 几个主要读数（范围写在每行里）

对象都是 BC-ResNet-1，INT8，hop 10 ms，窗口 101 帧。

- **计算量**（图上的计数）：整窗一次 2,482,156 MAC；流式稳态一帧 24,956 MAC，是前者的 1/99.5。
  这是每帧都判决时的比值；每 k 帧判决一次时比值按 `window / (frame × k + decision)` 缩小，k = 101 时持平。
- **流式状态**（计数，`hold` 策略）：14,752 B；`recompute` 策略 10,992 B，一帧 27,416 MAC。
- **逐位一致**（`results/frame_plane/bit_exact.csv`）：`FrameMachine` 喂 360 帧，202 个判决、9,664 个池化输入值与 `stream_logits` 相比差 0 个。
- **识别**（现有权重，没有重训；公开 Speech Commands v0.02 测试集的 4,890 个孤立片段无间隔拼成一条流；`results/stream/aligned_accuracy.csv`）：

  | 窗口位置 | 窗口数 | 孤立片段判对 | 整窗重算判对 | 流式判对 |
  |---|---|---|---|---|
  | 与片段对齐 | 4,890 | 4,716 | 4,713 | 4,689 |
  | 晚 25 帧 | 4,889 | 4,715 | 4,133 | 4,429 |

- **冷启动**（计数）：流式第一个池化了完整窗口的判决在第 158 帧（从 0 数），整窗在 101 帧后。

没有覆盖的：真实连续音频、误唤醒率、任何实测的硬件功耗或面积。
`results/` 和笔记里所有 µW、nJ 都是建立在占位能耗常数（`configs/memcim.json` 的 assumed 字段）上的一阶模型，不是实测；
“已有整窗数据通路”的周期与访存，整窗一侧是 RTL 仿真，每帧一侧是按列折算的模型。

## 5. 运行

需要 Python 3.12、numpy、pytest（页面测试另需 node，没有则自动跳过）。都在本目录下运行。

```bash
python -m pytest -q                 # 232 通过，约 1 分钟

python -B scripts/window_stream.py  # 数秒
python -B scripts/frame_plane.py    # 约 1 分钟
python -B scripts/stream_eval.py --dataset <解包后的 Speech Commands v0.02 测试集> --limit 30   # 冒烟，约半分钟
python -B scripts/stream_eval.py --dataset <同上>                                              # 全量，2 个进程约 1 小时，每个约 2 GB
```

- 脚本默认把输出写回 `results/<名>/`，会覆盖包里的结果；想保留原件就加 `--out <目录>`。
  重新生成时，`window_stream` 与 `frame_plane` 的输出与包里的逐字节相同（打包时核对过）。
- `--limit` 的输出只是冒烟，数字不能与 `results/stream/` 比。
- 数据集：`http://download.tensorflow.org/data/speech_commands_test_set_v0.02.tar.gz`，
  sha256 `cc2a00c1147c2254e9be3fa0f779d8c17421dc349b86366567a8edfa9acd51df`；脚本不会自己下载。
- `stream_eval.py` 的缓存写在 `.scratch/stream_eval/`（可用 `--cache` 改）。

最短的用法：

```python
import sys; sys.path.insert(0, "src")
from kwsnpu import bcresnet as bc, streamexec as se
bundle = bc.load_bundle("bundle/frontend_alternate/network")
# feat: int8 特征 [40, NF]，由 kwsnpu.frontend 从音频得到
logits = se.stream_logits(bundle, feat)        # [NF - 100, 12]，第 w 行对应帧 w .. w + 100
```

## 6. 与原仓库的差别

- 代码、配置、结果都是原文件的拷贝；只把导出包的默认路径改成了 `bundle/…`（脚本、测试和 README 里的路径字符串）。
- `docs/window_vs_stream_note38.md` 是设计笔记的一节，里面提到的其他章节（§36、§37 等）和若干 `results/` 目录不在本包内。
- `results/kws_patterns`、`quiet_stats`、`stream_chain` 的生成脚本没有带上。
