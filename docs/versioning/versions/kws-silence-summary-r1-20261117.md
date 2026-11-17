# KWS 静音门控研究总结报告 R1

日期：2026-11-17。文档总结与已有结果的只读统计复核；部署仍为V3 VB31/VP31。本次不训练、不替换模型、不新增NN或RTL实验，不推送远端。

- 交付：[九页Word报告](../../overview/KWS_NPU静音门控研究总结_20261117_R1.docx)。
- 内容：FE安静程度信息与人声检测边界、嵌入门控开销、冻结/逻辑重置/模板恢复、收尾与历史热身、R1/R2方法和矩阵、分类与事件指标、恢复与整网帧的逻辑成本、先对齐基线再诊断/微调的推进建议。
- 数字复核：R2基线252次B错误事件来自170条case，其中103条也检出正确B；807条检出且无错报、67条未检出且有错报、23条未检出且无错报。原94.32%为2906/3081有限101帧分类，不据此改写原准确率。原R2输入/输出和协议不变。
- 成本口径：主矩阵用217帧前缀等价模拟模板恢复，独立快照装入另有6900列验证，成本账本按离线预存快照；不把模拟预填当实际硬件复制时长。
- 两张正式矩阵各12行已逐单元格与冻结JSON核对；source、output、逐页PNG哈希及统计输入身份见[检查回执](../evidence/kws-silence-summary-r1-20261117/document_qa.json)与[指标澄清](../evidence/kws-silence-summary-r1-20261117/metric_clarification.json)。
- 使用工作区依赖工具指定的Python/python-docx。Windows运行时没有打包LibreOffice，适配器用隐藏的Word COM只读导出PDF，再调用打包render_docx.py的rasterize与打包Poppler生成PNG；没有调用用户桌面LibreOffice。最终九页逐页查看，未见裁切、重叠、缺字、溢出注释或空白页。
- 初次受限Word调用超时；其后原草稿分页和标题样式问题已修正并重新渲染。过程文件留在`build/kws_silence_summary_r1_20261117/`，PDF/PNG仅用于内部QA，不作为额外交付。
- 重建脚本：[文档生成器](../../../scripts/docs/build_kws_silence_summary_20261117.py)、[Windows渲染适配器](../../../scripts/docs/render_docx_word_windows.py)。文档数据由受版本管理的R1/R2证据与本次澄清JSON提供，后续重建不能用新模型或新矩阵悄悄替换本版结论。

Word SHA-256：`d7a276d32aa3a3af14c13ccf6f590ebd1c4437548dabc66e5538dc92b49e4947`。

R1研究入口为`docs/verification/kws_silence_gate_sw_r1_20261111/README.md`；R2为`docs/verification/kws_silence_gate_fair_r2_20261116/README.md`。冻结研究源码仍是`ea8c582`与`kws-silence-gate-fair-r2-20261116`标签；本版仅在其上新增报告、复核回执和文档脚本。旧release与标签未改动，用户其他未提交改动未纳入。
