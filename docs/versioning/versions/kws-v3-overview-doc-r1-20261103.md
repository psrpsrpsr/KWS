# KWS V3 阅读说明文档 R1

日期：2026-11-03。文档整理迭代，硬件功能基线仍为 `8b3ae5a`。

交付：[KWS NPU 架构与 SoC 调试进度](../../overview/KWS_NPU架构与SoC调试进度_20261103.docx)。
生成入口：`scripts/docs/build_kws_overview_20261103.py`。

正文从音频数据流开始解释设计，先建立 FE、计算核心、CPU 的关系，再介绍因果历史、
执行单元和 RAM、会话启停，以及从子系统到完整 CPU/SoC 的调试进展。
工程路径与证据索引放在末尾，避免用模块名和日志代替解释。

事实依据为当前架构文档、V3 交付记录和 2026-11-02 的完整 CPU/SoC 验收记录。
未改 RTL、模型、ABI 或历史 release；不将本轮文字整理视为新硬件验收。
使用 bundled documents Python、python-docx、Pillow 和本机 LibreOffice 生成并渲染，
逐页检查中文、图表和分页。PDF/PNG 仅作本地排版检查，位于 `build/kws_overview_20261103/`。
首次渲染临时目录权限问题通过 workspace 临时目录及获准本地渲染解决；最终正文去除
默认标题样式装饰线，保留清晰的黑色标题和架构图。

本轮仅本地提交，不推送远端。
