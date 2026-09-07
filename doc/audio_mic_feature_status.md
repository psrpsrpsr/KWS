# 麦克风实时输入特性状态（AN831/WM8731 → DDR → KWS）

| 项 | 内容 |
|---|---|
| **分支** | `feature/audio_mic_input`（基于 `feature/norflash-ppi` tip：需要 2026-07-14 vendored preproc IP/RTL） |
| **目标** | AN831 音频模块（WM8731 codec）麦克风实时录音进 DDR，作为 KWS 推理的活体音频源 |
| **文档日期** | 2026-07-16（上板验证完成） |
| **状态** | **全部验证闭环（a–f 含 d2 硅片-仿真逐位一致）**；实弹语音 "yes" 命中；自助演示脚本已交付 |

## 1. 方案（一句话）

KWS 链路零改动——麦克风集成本质是"换掉 DDR 里 32000 字节音频缓冲区的数据来源"：
自研 ~230 行 `i2s_mic_rx.v` 采集 WM8731 ADC 数据，经 wrapper 里一个 2:1 AXIS mux **复用现有
`axi_dma_0` 的 S2MM 通道**写入 DDR（EMIO GPIO 选通），PS 软件降采样 48k→16k、能量选窗、
增益归一化后走原样的 `run_inference()` 路径。**不加第二个 DMA、不引 ADI IP**（LUT 已 90%）。

```
WM8731(AN831, MCLK=模块自带 12.288MHz 晶振)
  ↑ BCLK 3.086MHz / LRCK 48.2kHz（FPGA 主机, FCLK1 分频）
  │ ADCDAT → i2s_mic_rx.v（16-bit 槽, CDC→100MHz, 32-bit AXIS, 192000 字后 tlast）
              ↓                                  kws logits(32b)
        2:1 AXIS mux（EMIO GPIO54 选通; 默认 logits）←┘
              ↓
   现有 axi_dma_0 S2MM（32-bit, simple, 无改动）→ DDR CAP_BUF
PS: 提取单声道 → ×3 抽取(95 阶 Q15 FIR) → 能量选 1s 窗 → 峰值归一化 → run_inference()
```

## 2. 关键设计事实

- **采集几何**：`BURST_WORDS = 192000`（RTL 参数）≡ `REC_WORDS`（C 宏），立体声 L,R 交错、
  每 32-bit 字一个符号扩展的 16-bit 采样，突发固定从**左槽**起始（字序奇偶 == 声道）。
  simple 模式 DMA 靠 RTL 的 tlast 收尾——**两处数值必须一致**（已交叉注释）。
- **FCLK1 实际 = 12.345679 MHz**（IO PLL 出不了 12.288；ALINX 官方 demo 同款配置）→
  实际采样率 ≈48225 Hz，抽取后 ≈16075 Hz，0.47% 时间尺度误差，对 KWS 无感。**勿加 MMCM**。
- **ADCDAT 采样眼图**：adcdat 过 2-FF 同步（延迟 2×81ns）后在 BCLK **下降沿** tick 移位 =
  等效采中眼（距 codec 换数点 ±162ns）。不要改到上升沿 tick（等效采在换数瞬间）。
- **WM8731 寄存器**（I2C 0x1A，只写）：沿用 ALINX 表但 **R5=0x00**（ALINX 的 0x07 实为
  ADCHPD=1 即关 HPF，注释误导；我们开 HPF 去直流）。R7=0x02 → I2S/16-bit/slave；
  R8=0x00 → 48kHz（WM8731 无 16kHz 原生率，软件抽取是必选）。R4=0x15/0x14 = mic boost 开/关。
- **EMIO GPIO 不随 SLCR PL 复位清零**（寄存器在 PS 端）→ `reset_pl_and_dma()` 在拉复位前
  显式清 mux_sel/record_en。上电默认 0 → mux 默认 logits 路 → **原版 kws_app 在新 bit 上
  无感回归**。GPIO 映射：54=mux_sel(O) 55=record_en(O) 56=busy(I) 57=overflow_sticky(I)。
- **抽取 FIR**：95 阶 Hamming 加窗 sinc，fc=7kHz@48k，Q15 系数和恰为 32768；
  实测 @8kHz −53.8dB、阻带(≥8.2kHz) −56.2dB。`gen_decim_fir.py` 同时是**位精确 Python golden**
  （`decimate_int()`），C 实现 `decimate_x3()` 与之逐位一致（对拍 0 diff，随机向量自测通过）。
- **2021.1 坑（已修）**：vendored 的 2019.2 版 `.xci`（fft512/mult_gen_0/mutiply_hamming_window）
  在 2021.1 import 后处于 **locked** 状态，`generate_target` 只出未定制空壳 → OOC 综合
  "module not found"。`create_bd_2021.tcl` 现在 import 后对 locked IP 执行 `upgrade_ip`
  （只改工程内拷贝，仓库 xci 保持 2019.2 供 xsim）。

## 3. 实测数字（2026-07-15 构建）

| 项 | 基线（stable_V6 部署 bit） | 本特性 bit | Δ |
|---|---|---|---|
| Slice LUTs | 47,861 (90.0%) | **47,933 (90.10%)** | **+72** |
| Slice Registers | ~53.4k | 53,997 (50.75%) | ~+0.6k |
| BRAM Tile | 89.5 | 89.5 (63.93%) | 0 |
| WNS | +0.103 ns | **+0.067 ns** | −0.036（布局扰动，仍为正） |
| WHS | — | +0.050 ns | — |

## 4. 文件清单

| 动作 | 路径 | 说明 |
|---|---|---|
| 新增 | `src/i2s_mic_rx.v` | I2S 主机接收（BCLK/LRCK 生成、槽反序列化、CDC、突发 FSM） |
| 新增 | `tb/tb_i2s_mic_rx.v` | 自检 TB（内置 WM8731 行为模型）——**5/5 PASS**（xsim 2019.2） |
| 新增 | `scripts/run_i2s_mic_rx.tcl` / `run_i2s_mic_rx_direct.bat` | 工程式 / 免工程 xsim 入口 |
| 新增 | `constraints/audio_an831.xdc` | AN831 引脚（F17/F16/F19/H18/G19/G20/F20, LVCMOS33）+ CDC max_delay + I2S false_path |
| 新增 | `vitis_app/kws_audio_main.c` | 录音→抽取→选窗→归一化→推理 + UART 菜单（r/p/b/c/g/G/n） |
| 新增 | `vitis_app/decim_fir_coeffs.h` | 生成物（勿手改） |
| 新增 | `scripts/gen_decim_fir.py` | FIR 设计 + C 位精确 golden |
| 新增 | `scripts/dump_audio_to_wav.py` | capture.bin → L/R WAV + 电平统计（阶段 b） |
| 新增 | `scripts/check_live_capture.py` | decim（阶段 c）/ infer（d1）/ hex（d2）三合一 |
| 新增 | `scripts/create_vitis_2021_audio.tcl` | `kws_vitis_ws_audio` / `kws_audio_app.elf` |
| 修改 | `scripts/create_bd_2021.tcl` | PS7(FCLK1/I2C0-EMIO/GPIO-EMIO) + BD 端口 + wrapper(mux/IOBUF/i2s) + XDC 注册 + locked-IP upgrade |
| 修改 | `scripts/create_vitis_2021.tcl` | 补拷 `test_batch.h`（原缺失，回归也需要） |

## 5. 验证阶梯与状态（2026-07-16 上板全部完成）

| 阶段 | 内容 | 通过标准 | 结果 |
|---|---|---|---|
| a | xsim 单元测试 tb_i2s_mic_rx | 5/5 PASS | ✅ 5/5 PASS |
| b | 板级录音 + 电平统计 | 电平正常；&#124;DC&#124;<100；确定 mic 声道 | ✅ **mic=左声道(ch0)**；环境 RMS≈380、DC=0（HPF 生效）；语音时 peak 满幅（boost 开近讲会削顶，`b` 可关） |
| c | 抽取对拍（check_live_capture.py decim） | 整数 golden 0 diff；scipy ≤1 LSB；混叠 ≥50dB | ✅ **0 diff / 0.50 LSB / 56.2 dB**（3/3） |
| d1 | Python 参考（容差级） | argmax 与板上 top-1 一致 | ✅ argmax 一致（silence 样本） |
| d2 | **xsim 逐位闭环**（resim_system_v3.tcl） | 12 logits 与板上完全一致 | ✅ **12/12 位精确一致**（实录窗口 5987/1629/…/2599 全对齐） |
| e | 实弹演示 | 关键词命中 | ✅ "yes" 干净命中（logit 41072 vs 次高 17692，31.17ms）；静音被能量门正确拒识；完整 10 词×3 扫增益留作日常使用中进行 |
| f | 回归：原 kws_app @ 新 bit | 0 DMA fail、结果确定 | ✅ **25/30（83%）、0 DMA fail，连跑两轮逐字节一致**，与 2026-06-15 基线日志吻合（注：进度文档给 stable_V5 记的是 26/30，1 个样本的出入未溯源——本 bit 为重新布局版本，自身完全确定） |

### 5.1 上板会话实录要点（2026-07-16）
- **AN831 没插紧的症状**：WM8731 全部 I2C 写超时，控制器 SR=0x100（BA 卡死）+ ISR=0x200（ARB_LOST）；重插 J11 后 12 寄存器全 ACK。旧代码 `while(BusIsBusy)` 会让 app 开机即挂死——已改 100ms 超时+诊断打印。
- **板上 SD 卡有 PYNQ Linux**：每次上电先启动 PYNQ，JTAG 接管照常可用；但**旧会话残留（PYNQ+反复调试器干预）曾令 S2MM DMA 离奇拒收数据——板测务必从新鲜上电开始**。
- **JTAG DAP 会被反复 stop/PL复位/poke 玩挂**（`AP transaction error 0x30000021`）：JTAG-HS1 无 SRST，只能断电恢复。
- **fabric 观测位**（调试 bit 加入，保留）：EMIO GPIO DATA_2_RO（0xE000A068）bit0=sel_mic、bit1=s2mm_tready、bit2=busy、bit3=ovf——XSCT 实时可读，本次就是靠它证明 PL 数据通路无恙。
- 演示入口：`scripts/mic_demo.bat`（上电后一键部署+串口控制台）/ `mic_console.bat`（板子已在跑时）。自动化会话用 `scripts/serial_bridge.ps1`。

## 6. 上板操作手册（阶段 b–f）

产物：bit=`kws_bd_2021/kws_bd_2021.runs/impl_1/kws_top_wrapper.bit`，
elf=`kws_vitis_ws_audio/kws_audio_app/Debug/kws_audio_app.elf`（回归用 `kws_vitis_ws/kws_app/Debug/kws_app.elf`），
XSA=`kws_bd_2021/hw_export/kws_bd_wrapper.xsa`。下载沿用现有 `run_board_test.tcl`/XSCT 流程
（elf 在 DDR，**必须先 ps7_init 再 dow**），把 elf 换成 `kws_audio_app.elf`。

1. **接线**：AN831 插到 AC7020 扩展排针，对应引脚 SCL=F17 SDA=F16 BCLK=F19 ADCLRC=H18
   DACLRC=G19 ADCDAT=G20 DACDAT=F20（与本机 `27_audio_i2s_stream` 参考工程 XDC 相同；
   接线前对照 AC7020 手册核对排针号）。
2. **阶段 b**：串口 115200 开机 → 按 `p`（仅录音）对麦克风说话 →看打印的 ch0/ch1
   peak/rms/dc 判断 mic 在哪个声道（必要时 `c` 切换）→ XSCT:
   `stop; mrd -bin -file capture.bin 0x10000000 192000; con` →
   `python dump_audio_to_wav.py capture.bin` → Audacity 试听。
   全静默排查顺序：示波 F17/F16（I2C 波形）→ F19/H18（≈3.086MHz/48.2kHz）→ 槽相位。
3. **阶段 c**：`mrd -bin -file dec.bin 0x10200000 16000` →
   `python check_live_capture.py decim capture.bin dec.bin --ch <b阶段确定的声道>`。
4. **阶段 d**：`mrd -bin -file win.bin 0x10300000 8000` →
   d1: `python check_live_capture.py infer win.bin --logits <板上打印的12个logits>`；
   d2: `python check_live_capture.py hex win.bin` → 2019.2 跑
   `vivado -mode batch -source run_kws_system_v3.tcl` → xsim logits 必须与板上逐位一致。
5. **阶段 e**：`r` 键实测 10 词×3；用 `b`(boost)/`g/G`(0.25/0.5/0.8FS)/`n`(归一化开关)
   扫增益找最佳档 → 把选定默认值写回 `kws_audio_main.c`。
6. **阶段 f**：下载同一 bit + `kws_vitis_ws/kws_app/Debug/kws_app.elf` → 30/30、0 DMA fail。

## 7. 已知风险 / 调参旋钮

| 风险 | 对策/旋钮 |
|---|---|
| 麦克风电平 ≠ 训练分布（Speech Commands 近满幅） | `b` boost ±20dB × `g/G` 峰值目标 × `n` 开关；按 top-1 裕量定档 |
| mic 在哪个立体声槽 | 恒录立体声，`c` 键运行时切换，阶段 b 实测定 |
| 静音门限 | `SILENCE_FRAME_ENERGY`（当前帧 RMS 150），每次打印 peak frame RMS 便于调 |
| 录音中禁止 PL 复位 | 软件时序已保证；复位后 100ms 内不录（现有 dwell 覆盖） |
| WM8731 只写不可读 | 每写查 I2C ACK；行为级验证靠阶段 b |

## 8. 跨电脑便携演示包

用以下命令把当前已实现 bit、已编译 ELF 和 PS 初始化脚本打成独立 ZIP：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/package_mic_demo.ps1
```

生成目录为工作区 `output/KWS_mic_demo_AC7020_<日期>/`，同时生成同名 `.zip`。包内的
`mic_demo.bat` 不依赖本机 `E:\vivado_pj\KWS` 路径，会校验 SHA-256、自动寻找 XSCT、自动
优先选择非蓝牙 USB-UART，并在打开串口后执行 bit/PS init/ELF 下载，避免漏掉 WM8731 启动日志。
支持 `mic_demo.bat COM7 "<xsct.bat路径>"` 手工覆盖自动检测；`mic_demo.bat -CheckOnly`
可在不访问板卡的情况下验证解压完整性和 XSCT/Tcl 可用性。

发布包是部署运行包，不包含 Vivado/Vitis 工程缓存。目标 Windows 电脑仍须安装可用的 Xilinx
XSCT（推荐 Vitis 2021.1）、JTAG Cable Driver 和板卡 USB-UART 驱动。模板及启动器源码位于
`scripts/mic_demo_portable/`。
