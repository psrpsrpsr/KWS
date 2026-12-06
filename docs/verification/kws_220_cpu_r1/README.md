# 220 步模型的静音恢复与 CPU 确认固件

## 部署契约

VQ03/PQ03 取自扩充录音微调的 220 步检查点。保持 16 kHz PCM、160 采样点帧移、12 个 A8 有符号分数和原有 STR1 记录格式。前端活动分数使用 −2200 唤醒、−2240 关闭门限，连续低活动约 50 帧后暂停 NN。恢复使用同一检查点导出的 9,676 字节状态 SRAM、32 个 GAP 累加值与 70 个环指针。三份表逐字节等于原软件候选。构建包固定镜像、调度和模板三项 SHA-256。

NPU 将每个有效结果写入共享环。硬件计数满 10 通知，非空尾批可因超时、会话结束或环压力提前通知。固件读取生产者指针，按发布顺序取尽可用记录。确认窗口可以在一个批次开始，在另一个批次结束。窗口使用记录的源帧号，休眠间隔会中止未完成的窗口。

固件在任一关键词排名第一且领先至少 3 个整数分时启动窗口。包含该帧在内，累计连续 10 个有效帧的 12 路原始分数。累计第一名属于十个关键词且领先第二名至少 60 时，上报该词和第十帧的源帧号。上报后，连续 15 个无有效提示的帧使状态重新就绪。静音和 unknown 都参与排名。临界值使用整数比较。

## 验证范围

- **静音唤醒与逐帧数值**。XSim 2019.2 跑通 PCM→FE→静音门控→NPU→AXI 结果环，55,360 个 PCM 样本得到 345 帧、13,800 个正确 FE 字节。第 267～282 帧跳过，第 283 帧恢复模板。229 条记录的 2,748 个有符号整数分数逐项相同；其中包括恢复后直至第 344 帧的全部 744 个分数。首个恢复帧的 12 类分数为 `[61, -3, -6, -4, -6, -7, -9, -7, -6, -4, -5, -5]`。[逐帧结果摘要](replay.json)
- **实际结果环重放**。229 条记录分成 24 次通知，静音前的部分批含 7 条，任务结束的尾批含 2 条，其余 22 批各 10 条。用实际分批边界送入 C 驱动后，C 与 Python 都在源帧 178 确认 go、321 确认 stop。两个确认窗口均跨批。加速 PCM 测试台中，这两帧发布后分别再过 80,914、80,907 个 SYS 周期触发批通知。该用例通过握手加速供样，产品音频节拍的毫秒数采用下面独立的 CSR 对照。[端到端回放](replay.json)
- **成套重建**。从冻结的软件检查点重新导出，502 个模型文件和 20 个 PCM fixture 文件全部逐字节复现。给所选模板另加一个换行后，绑定校验按预期因 ROM 摘要不同而拒绝。发布包保留成功回归及早期 XSim 启动和编译失败的诊断。[重新导出核对](reexport.json)
- **C 驱动与 Python**。620 条独立会话，221,354 条有效记录。以每批最多十条写入模拟的 32 槽 STR1 环，使用实际 C 驱动读取并与既有 Python 规则逐事件比较。双方产生 549 次事件，其中 488 次跨批次；所有类别、源帧号、次序均相同。该数字度量实现一致性，不是识别正确率。[回放计数](holdout.json)
- **通知的额外等待**。用生产 CSR RTL 对比 batch=1 和 batch=10。按 12.288 MHz 系统时钟换算，每 122,880 拍发布一条记录，对每次 IRQ 执行 W1C。完整十条中，额外等待依次为 90、80、70、60、50、40、30、20、10、0 ms，均值 45 ms。再只发一条且保持会话活动，实测 1,228,800 拍后拉起 IRQ，即 100 ms。时延从分数发布算起。词尾到确认的算法时间、CPU 的 WFI 唤醒与 ISR 执行应另行计时。[逐拍对照](cadence.json)
- **目标固件**。使用 Zig 0.13.0 的 C 交叉编译器构建 RV32IMC/Zicsr、ILP32 的持续监听固件和 PCM 验收固件，核对小端 RISC-V ELF 身份与入口 0x1C008000。当前执行证据来自 NPU/AXI 包装层 RTL、生产 CSR RTL 和宿主机执行的 C 驱动。本版两份 ELF 尚无完整 SoC CPU 启动或板级运行记录。

## 使用

在本版本源码根目录恢复资产并检查哈希。编译 PULP SoC 时，在 RTL 文件前加入生成的 `build/str220/soc_include/vq03.f`，并沿用具备 CU、音频任务及结果 IRQ 的 STR1 SoC 配置。该文件指定 N32/M4、VQ03 调度与静音模板，以及适配器的门控开关。模板为编译期 ROM，修改模板时要重新构建 RTL。

```text
python tools/kws_revision_archive.py restore --archive-dir releases/kws-220-cpu-r1-20261203
python tools/kws_revision_archive.py verify --archive-dir releases/kws-220-cpu-r1-20261203 --check-worktree
python scripts/prepare_vq03_soc.py build/str220
```

持续监听镜像为 `build/str220/live/firmware.srec`，包含从 L2 启动的程序和 CPU 使用的模型装载表，无运行时 golden 分数。通过现有 SoC 的 L2/SREC 装载路径运行，入口 0x1C008000。其结果环为 32 槽，采样上限为零。该参考固件在 0x1C010140 写最后一个词的类别，在 0x1C010144 写源帧号，最后递增 0x1C01013C 的事件计数。需要将每个事件传给业务代码时，可直接消费 `kws_stream_next_command` 返回的事件，和接受新 IRQ 的前台任务共用同一个会话对象。

`build/str220/firmware/firmware.srec` 是 55,360 个 PCM 采样点的有限验收镜像，附带逐帧 golden，供后续整机联调。两个版本的模型装载、WFI/IRQ 和确认函数相同。不可将仅有代码的 ELF 单独作为包含模型写入表的镜像。重编时分别运行下列命令，第二次选择 `--live`。

```text
python scripts/fullsoc/build_vq03_firmware.py --zig <zig.exe> --fixture build/str220/fixture --out build/str220/firmware
python scripts/fullsoc/build_vq03_firmware.py --zig <zig.exe> --fixture build/str220/fixture --out build/str220/live --live
```

重新验证须使用本版本对应的计算 RTL 和一个新的输出目录。开发录音和留出集使用 Google Speech Commands v0.02，资产包内含来源说明及许可。

```text
python scripts/run_kws_stream_rtl.py --filelist tb/v1/soc/top_files.f --fixture build/str220/fixture --top kws_soc_top_tb --define KWS_SOC_TOP_QUIET_TEST --define KWS_220_BATCH_TRACE --macro-profile n32_m4 --schedule-include build/str220/candidate/stream/kws_stream_schedule_rom.svh --quiet-template-include build/str220/candidate/stream/quiet_template/kws_quiet_template.svh --xsim-bin <Vivado-bin> --timeout 3600 --out build/str220_new_axi
python scripts/research/verify_kws_220_firmware.py --holdout build/vq01_expanded_r5/holdout_220.npz --rtl-log build/str220_new_axi/03-xsim.log --out build/str220_replay.json
python scripts/fullsoc/measure_result_cadence.py --xsim-bin <Vivado-bin> --out build/str220_new_cadence
```
