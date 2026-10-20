# 逐级因果化：审阅入口

先看[逐级因果化交付报告](逐级因果化交付报告.md)，及stage_results.csv。三个交付部分均提供：训练代码与权重/日志、逐步准确率和标准误覆盖表、完整导出整数参考网络。

重要缺口：仅full完成3个seed，其余阶段SE尚缺；14752→5712byte未同口径复现。报告明确记录，不表示全部要求已验收。

包内project/t/a/rtl/v1/research/bcresnet_setup是代码与协议/流式/量化核验证据；runtime/runs保存8次正式训练和队列快照，runtime/data保存固定索引（无WAV）。exports/v2_full_integer_seed0在上述代码目录内。

`python -B review_check.py`：标准库核对来源文件与训练/准确率证据。

`python -B review_check.py --integer`：需torch、numpy，执行整数golden核验，无需GPU/WAV。重新跑4890条测试需数据集和路径适配。整数核心前端之外仍浮点，非NPU部署镜像。

详细环境、状态边界、源文件哈希、历史快照与现代码差异、重训入口都在主报告。未包含音频、虚拟环境和下载缓存；原历史报告绝对路径保留溯源，不保证异机可直接访问。
