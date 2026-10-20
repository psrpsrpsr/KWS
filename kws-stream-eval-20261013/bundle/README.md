# bundle/ — 网络与前端的导出包

这两份是之前参考资料的原样拷贝（未改动），放在这里是为了解包后可以直接运行：

| 目录 | 内容 | 谁用 | 核对 |
|---|---|---|---|
| `bundle/bcresnet_w8a8_v1/`（原 `bcresnet_w8a8_v1`） | BC-ResNet-1 W8A8 整数导出包：`manifest.json`、各 `*.bin`、`golden/` | `scripts/frame_plane.py`、`tests/test_frame_machine.py`、`tests/test_bcresnet.py` | `manifest.json` 的 sha256 为 `f4893bbf…c61e1f282` |
| `bundle/frontend_alternate/frontend/`（原快照的 `02_frontend_alternate`） | 前端规格包（定点 log-mel 的全部常数） | `scripts/stream_eval.py`、`tests/test_frontend.py` | `manifest.json` 的 sha256 为 `562bc322…ecac4e2d` |
| `bundle/frontend_alternate/network/` | 与该前端配套导出的整数网络 | `scripts/stream_eval.py`、`tests/test_streamexec.py`、`tests/test_hold_repeats.py` | `manifest.json` 的 sha256 为 `a60e1ee8…32818410` |
| `bundle/frontend_alternate/golden20/` | 20 条 golden 片段及前端八个阶段的抓取 | 同上 | — |

`results/` 里的数字就是用这两份生成的。换成别的版本脚本仍能运行，但数字不保证与 `results/` 一致。
