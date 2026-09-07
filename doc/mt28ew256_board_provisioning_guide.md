# Micron MT28EW256 专用板级测试、安全烧录与 KWS 接入指南

> 适用器件：**Micron `MT28EW256ABA1HJS-0SIT`**（256 Mbit，x16，56-pin TSOP）
> 适用平台：ALINX AC7020 / Zynq-7020，PL 侧 100 MHz
> 安全边界：不实现 chip erase；测试镜像只允许 sector 1；音频烧录镜像只允许 sector 1–8。
> 状态说明：本文所述 RTL、仿真、综合、bit/XSA/ELF 构建可以在无 Flash 实物时完成；只有接入
> 实体芯片并执行本文第 7–9 节后，才能把“待上板验证”改为“实物验证通过”。

## 1. 为什么不能继续使用旧 TJ28 provisioning 镜像

旧的 `norflash_writer.v` / `flash_prov_main.c` 保留作历史参考，但不能用于本器件：

- 旧硬件 polling 的 OE# 高电平间隔约 10 ns，小于 MT28EW256 要求的 `tOPH >= 20 ns`；
- 旧软件默认只核对厂商 ID `0x89`，无法区分同厂商或兼容命令集器件；
- 旧软件会从 sector 0 开始自动擦除，且没有人工确认口令；
- 旧板级接口导出 27 根地址线，而 MT28EW256 x16 只使用 A[23:0]，其 RFU 引脚不应被驱动。

本次新增的 Micron 专用链路是隔离工程，不覆盖已部署的 KWS、旧 NOR 读工程或旧 provisioning
工程。

## 2. 三个互相隔离的镜像

| 镜像 | 用途 | 硬件可写范围 | 软件动作 |
|---|---|---:|---|
| MT28 test | 首次非破坏识别 + scratch 读写测试 | 仅 sector 1 | 上电先读 ID/CFI；输入完整口令后才擦写 sector 1，最后重新擦空 |
| MT28 audio provision | 写入 30 条 KWS 测试音频 | 仅 sector 1–8 | 先读 ID/CFI；输入完整口令后擦除 1–8、分块写入、全量回读 |
| MT28 KWS read | 从 Flash 取音频并运行 KWS | 只读 | 从 word `0x010000` 起读取；与编译进 ELF 的 `test_batch.h` 逐样本比较 |

三者不能混用。特别是：**scratch 测试会擦除 sector 1，必须在正式音频烧录之前执行**；音频
写好以后不要再次运行 scratch 的破坏性阶段。

## 3. 固定的数据布局

MT28EW256 在 x16 模式下按 **word address** 寻址：

- 容量：`0x1000000` words = 32 MiB；有效地址 A[23:0]；
- 均匀 sector：每 sector `0x10000` words = 128 KiB；
- KWS 音频基址：`0x010000`（sector 1 起点）；
- 每个样本槽：`0x4000` words，其中前 16000 words 有效；
- 样本 `t` 的地址：`0x010000 + t * 0x4000`；
- 30 个样本的 exclusive end：`0x088000`，覆盖 sector 1–8，不触及 sector 0 或 sector 9。

Flash 中每个音频 word 保存一个有符号 16-bit PCM 样本；在 PS 中读回后直接按 `int16_t`
搬入 DMA 输入缓冲。由于外部总线本身为 x16，本布局不存在字节拼接或 byte-address/word-address
换算。

## 4. 接线与上电前检查

### 4.0 必须另行取得的原厂资料

MT28EW256 datasheet 本体不在本仓库或交付包中。接线前必须从
[Micron 完整料号页面](https://www.micron.com/products/storage/nor-flash/parallel-nor/part-catalog/part-detail/mt28ew256aba1hjs-0sit)
或 [Micron data-sheet 检索页](https://www.micron.com/sales-support/downloads)另行取得与
`MT28EW256ABA1HJS-0SIT` 匹配的原厂文件，核对标题 `MT28EW`、Rev. G、05/18、文档标识
`09005aef85477990`。没有完成完整料号、封装方向和每个 pin 的原厂核对时，停止在断电检查，
不得给 Flash 转接板上电。本文的 AC7020 逻辑映射不能替代器件 pinout。

Auto Select/CFI 能确认 `MT28EW256ABA` 器件族和几何，但不能电子识别订购后缀
`1HJS-0SIT`（封装、速度和温度等级）。因此上电前还必须由实物丝印、采购 BOM 与包装标签
三者核对完整料号；软件 probe 不能替代这一步。

### 4.1 电气要求

1. VCC、VCCQ 均使用 3.3 V，并与 AC7020 共地；芯片附近放置去耦电容。
2. BYTE# 拉高，固定 x16 模式。
3. VPP/WP# 仅按普通 3.3 V 逻辑使用；本方案**不使用 9 V/VHH 加速电压**。
4. RST# 由 FPGA 控制；上电时控制器先保持低电平，再等待恢复时间。
5. RY/BY# 本版不接 FPGA；控制器强制 `RYBY_PRESENT=0`，使用 DQ6/DQ5/DQ1 polling。
6. MT28EW256 x16 只连接 A[23:0]。TSOP56 中对 256 Mbit 器件属于 RFU 的地址/保留脚必须
   保持 NC，不能接到原 27-bit 转接板的 A24–A26 输出。
7. 转接板应对 CE#、OE#、WE#、RST#、VPP/WP#、BYTE# 提供外部上拉，使 FPGA 尚未配置、
   引脚仍为高阻时 Flash 保持非选中/非写入状态；阻值需结合板级负载确认。
8. 不得带电插拔。首次上电建议使用限流电源，并先确认 VCC/VCCQ 无短路、DQ 无总线争用。

### 4.2 AC7020 扩展口逻辑映射

Micron 专用 XDC 使用现有转接板的低 46 根信号，但删去 A24–A26 与 RY/BY#：

| AC7020 扩展口 | 信号 |
|---|---|
| J11 pins 3–18 | DQ[0]–DQ[15] |
| J11 pins 19–24 | CE#、OE#、WE#、RST#、WP#、BYTE# |
| J11 pins 25–30 | A[0]–A[5] |
| J12 pins 3–20 | A[6]–A[23] |
| 原 J12 pins 21–23 | 不用于 MT28EW256；不要连接到芯片 RFU 脚 |

上述表只描述 FPGA 扩展口一侧。TSOP56 一侧必须逐项按与完整料号匹配的 Micron datasheet
核对；不要凭封装方向或旧目标芯片的引脚名猜测。上电前至少做一次断电通断检查：相邻 DQ、
地址和控制线不得短路，VCC/GND 不得反接。

## 5. 硬件和软件的双重安全门

Micron 控制器在任何 erase/program/write-buffer 命令到达 Flash 前检查：

1. Auto Select 必须精确读到 `0089/227E/2222/2201`；
2. CFI 必须读到 `QRY`、32 MiB 容量、512-word write buffer、1 个 erase region、
   256 × 128 KiB sector；
3. 必须已退出 CFI 模式；
4. 软件必须写入 `SAFETY_MAGIC = 0x4D543238`；
5. 起始地址和操作末地址都必须落在当前 bitstream 固化的 sector 范围；
6. WRBUF 必须为 1–32 words、FIFO count 精确等于 WCOUNT 且不得跨 512-word buffer page；
7. DQ1 abort、DQ5 error 或 watchdog 会执行 reset/read-array，并撤销 CFI proof 与 arm。

SAFETY 寄存器是独立 emergency brake：控制器 busy 时写入也会立即撤销 arm；只有
IDLE/DONE 状态、完整 ID/CFI proof 和四字节 magic 同时满足时才能重新 arm。未知 opcode、
零/部分 byte-strobe 和 payload 计数不一致不会产生 Flash 写周期。

软件在这些硬件门禁之外还要求串口输入完整、大小写敏感的确认口令。启动、识别和 CFI 探测
均为非破坏操作；在口令输入完成以前不会发出 erase/program 命令。

控制器 `POLICY` 寄存器位于 `0x2C`，软件会核对 bitstream 中固化的首/末允许 sector，
防止把 test ELF 与 provision bitstream（或反过来）搭配使用。KWS 只读 reader 另在
`CAPABILITY @ 0x1C` 中编码定时复位特性和实际地址宽度；MT KWS 软件只接受 24-bit 签名。

## 6. 构建

所有命令从 `E:\vivado_pj\KWS\KWS_serial\scripts` 执行。Vivado 2019.2 用于 RTL
仿真/综合，Vivado/Vitis 2021.1 用于 BD、bitstream、XSA 和 ELF。

### 6.1 RTL 回归与 OOC 综合

```powershell
& 'E:\vivado\Vivado\2019.2\bin\vivado.bat' -mode batch -source run_norflash_mt28ew256.tcl
& 'E:\vivado\Vivado\2019.2\bin\vivado.bat' -mode batch -source run_norflash.tcl
& 'E:\vivado\Vivado\2019.2\bin\vivado.bat' -mode batch -source synth_norflash_mt28ew256.tcl
```

### 6.2 MT28 test 镜像

```powershell
$env:MT28_MODE = 'test'
& 'E:\vivado2021.1\Vivado\2021.1\bin\vivado.bat' -mode batch -source create_bd_2021_mt28.tcl
& 'E:\vivado2021.1\Vitis\2021.1\bin\xsct.bat' create_vitis_2021_mt28.tcl
```

### 6.3 MT28 audio provisioning 镜像

```powershell
$env:MT28_MODE = 'provision'
& 'E:\vivado2021.1\Vivado\2021.1\bin\vivado.bat' -mode batch -source create_bd_2021_mt28.tcl
& 'E:\vivado2021.1\Vitis\2021.1\bin\xsct.bat' create_vitis_2021_mt28.tcl
```

### 6.4 MT28 KWS 只读镜像

```powershell
Remove-Item Env:MT28_MODE -ErrorAction SilentlyContinue
& 'E:\vivado2021.1\Vivado\2021.1\bin\vivado.bat' -mode batch -source create_bd_2021_mt28_kws.tcl
& 'E:\vivado2021.1\Vitis\2021.1\bin\xsct.bat' create_vitis_2021_mt28_kws.tcl
```

Vivado 2021.1 在本机偶尔会因杀毒软件短暂锁住 IPI Tcl 文件而报告
`couldn't read file ...: No error`；该特定错误可原命令重试。其他错误必须先排查，不能用旧产物
冒充本次构建结果。

## 7. 首次上板：只做非破坏探测

1. 保持 Flash 断电，完成第 4 节全部接线与通断检查。
2. 上电并观察电源电流；异常立即断电。
3. 解压交付包，先打开 115200 8-N-1 串口；在 Vivado/Vitis 2021.1 XSCT shell 中进入
   `KWS_serial/scripts`，执行：

   ```tcl
   xsct launch_prebuilt_mt28.tcl test
   ```

   脚本只选择 `prebuilt_mt28/test` 内的配套 bit/ELF/`ps7_init.tcl`，并依次执行
   `connect`、`fpga`、选择 Cortex-A9 #0、`ps7_init`、`ps7_post_config`、`dow` 和 `con`。
4. 应用自动执行硬件 reset、完整 Auto Select 和 CFI 读取，并打印 ID、CFI 和 POLICY。
5. 必须逐项看到预期的四段 ID、`QRY`、容量/sector/write-buffer geometry，以及 test policy
   “sector 1 only”。任一值不同，应用应停止在未 armed 状态。
6. 在这一步不要输入破坏性确认口令。保存完整串口日志，先复核器件丝印、供电、BYTE#、地址
   顺序和 DQ 顺序。

如果非破坏探测失败，不得换用旧 writer 绕过检查，也不得把 EXPECT 常量改成实测值后继续
写入；应先确认收到的到底是不是该完整料号及其正确总线读数。

## 8. Scratch sector 1 板级读写测试

仅在第 7 节所有结果一致，且确认 sector 1 没有要保留的数据后进行：

1. 在 test 应用串口提示下输入它打印的完整确认口令；不要发送额外空格。
2. 应用 arm 后只允许访问 sector 1，并依次执行 sector erase、blank check、single-word
   program/readback、32-word write-buffer program/readback。
3. 测试结束会再次擦除 sector 1 并 blank-check，然后 disarm。
4. 保存日志；只有全部 PASS、无 timeout/DQ error、最后处于 disarmed，才进入正式烧录。

这一步会不可恢复地删除 sector 1 原有内容。若 sector 1 已装入 KWS 音频，请跳过破坏性
scratch 测试，或先备份并明确接受重新烧录音频。

## 9. 正式烧录 30 条 KWS 测试音频

1. 重新启动 XSCT，在 `KWS_serial/scripts` 执行：

   ```tcl
   xsct launch_prebuilt_mt28.tcl provision
   ```

   脚本只选择 `prebuilt_mt28/provision` 内的配套 bit/ELF/PS init。
2. 应用先自动重复完整 ID/CFI/POLICY 探测；POLICY 必须精确显示 sector 1–8。
3. 确认 Flash 上 sector 1–8 可全部覆盖后，输入应用打印的完整确认口令。
4. 应用擦除 sector 1–8，blank-check，按不跨 512-word page 的 32-word WRBUF 分块写入
   `test_batch.h` 的 30 × 16000 words。
5. 应用对全部 480000 个有效 word 做回读比较；首个不一致即打印样本、word 地址、期望值和
   实际值并停止。成功后 disarm，禁止继续擦写。
6. 保存完整串口日志并断电重启一次，再进行 KWS 读取验证。

本流程不会写 sector 0，也不会写 sector 9 及以上，不包含 chip erase。由于确认口令会导致
sector 1–8 被擦除，输入口令本身就是对这一区域数据覆盖的最终人工授权。

## 10. KWS 读取与端到端验证

1. 断电重启并复核接线后，在 XSCT 中执行：

   ```tcl
   xsct launch_prebuilt_mt28.tcl kws_read
   ```

   脚本只选择 `prebuilt_mt28/kws_read` 内的配套 bit/ELF/PS init。
2. reader 在 AXI reset 后先对 RST# 产生低脉冲并等待恢复，在初始化完成前不会启动读取。
3. 软件检查 reader version，且检查 `base + 30 * stride` 不超过 24-bit 容量。
4. 每个样本先从 `0x010000 + t*0x4000` 读取 16000 words，再与 ELF 内的
   `test_batch.h` 做逐字节比较；不一致的样本不得送入 KWS。
5. 一致后才通过现有 AXI DMA 送入 KWS，记录 logits、预测类别、DMA 状态及总通过数。

“Flash 数据与内嵌数组一致”证明烧录/读取链闭环；“30 条推理结果满足既有基线”才证明
Flash 已成功作为 KWS 原始输入。两类结果都应保留串口日志。

## 11. 失败处理

- ID/CFI/POLICY 不匹配：保持未 armed，断电检查接线和器件，不做写操作。
- timeout、DQ1 或 DQ5：控制器会 reset 并撤销 arm；不要在同次运行中强行继续。断电、保存
  日志、检查电源完整性和波形后，从非破坏探测重新开始。
- 回读不一致：停止 KWS 测试；记录第一个坏地址，检查地址/DQ 线、BYTE#、电源噪声、边沿和
  转接板长度。不能靠跳过 compare 掩盖。
- 任何写时序/振铃疑问：使用示波器核对 CE#/OE#/WE#/地址/DQ；XDC 的 false path 只表示
  FPGA STA 不分析异步 Flash 引脚，**不代表板级 AC 时序自动成立**。
- 需要保存既有 Flash 数据：不要输入任何破坏性口令，先用独立可靠工具完整备份。

## 12. 源码索引

- Micron 控制器：`src/norflash_mt28ew256_test_ctrl.v`
- 控制器模型/TB：`tb/flash_model_mt28ew256_prog.v`、`tb/tb_norflash_mt28ew256_test_ctrl.v`
- test/provision BD：`scripts/create_bd_2021_mt28.tcl`
- test/provision Vitis：`scripts/create_vitis_2021_mt28.tcl`
- test/provision 软件：`vitis_app/mt28_test_main.c`、`vitis_app/mt28_audio_prov_main.c`
- 共用驱动：`vitis_app/mt28ew256_ctrl.h`
- 双向引脚约束：`constraints/mt28ew256.xdc`
- KWS reader：`src/norflash_reader.v`
- MT KWS BD/Vitis：`scripts/create_bd_2021_mt28_kws.tcl`、`scripts/create_vitis_2021_mt28_kws.tcl`
- MT KWS 软件：`vitis_app/kws_main_mt28.c`
- MT KWS 只读约束：`constraints/mt28ew256_kws_read.xdc`
- 规格差异与依据：`doc/mt28ew256_vs_tj25fw02ga.md`
