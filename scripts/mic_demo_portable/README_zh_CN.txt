AC7020 BCResNet-1 麦克风实时关键词检测演示包
================================================

一、这个压缩包包含什么

本包是“部署运行包”，用于把已经验证通过的麦克风版 KWS 下载到
ALINX AC7020（Zynq-7020），然后在串口控制台中实时录音和识别关键词。

它包含：
  payload\kws_top_wrapper.bit   麦克风版 FPGA bitstream
  payload\kws_audio_app.elf     ARM 端实时录音/KWS 程序
  payload\ps7_init.tcl          PS/DDR 初始化脚本
  mic_demo.bat                  一键下载并打开串口控制台
  mic_console.bat               板卡已经运行时，仅重新打开串口控制台

它不包含 Vivado/Vitis 安装包，也不需要目标电脑上的 KWS 源代码或 Vivado 工程。


二、目标电脑的前置条件

1. Windows 10/11 64 位。
2. 安装 Xilinx Vitis 2021.1（至少要能使用 xsct.bat），并安装 Xilinx
   JTAG Cable Driver。启动器也会接受 PATH 中或手工指定的其他可用 XSCT。
3. 安装板卡 USB-UART 对应的串口驱动。
4. AC7020 的 JTAG、USB-UART 和电源已经连接。
5. AN831/WM8731 音频模块已正确、牢固地插在扩展接口上。
6. 第一次测试或曾经出现 DAP/DMA 异常时，请给板卡重新断电上电。

请先完整解压本包，不要直接在压缩软件窗口里运行 BAT。


三、一键启动

1. 给板卡全新上电。
2. 双击 mic_demo.bat。
3. 脚本会依次校验文件、寻找 XSCT、自动选择 USB 串口、下载 bit/ELF。
4. 看到：

     === KWS serial console is ready ===

   后按 r。必须等板端打印 REC (speak now...) 后，再对麦克风说关键词。

串口按键：
  r     录音并执行关键词识别
  p     只录音并打印双声道 peak/rms/dc，便于检查麦克风
  b     开/关 WM8731 +20 dB mic boost；近讲削顶时请关闭
  c     切换左/右声道
  g/G   下调/上调归一化目标增益
  n     开/关峰值归一化
  h     重新打印板端帮助

本地按 Esc 关闭控制台，也可以按 Ctrl+C。


四、自动检测失败时

指定串口：
  mic_demo.bat COM7

同时指定串口和 XSCT：
  mic_demo.bat COM7 "D:\Xilinx\Vitis\2021.1\bin\xsct.bat"

也可以设置：
  KWS_COM_PORT=COM7
  KWS_XSCT=D:\Xilinx\Vitis\2021.1\bin\xsct.bat

只做离线完整性和部署脚本检查，不访问板卡：
  mic_demo.bat -CheckOnly

板卡已经下载并运行，只打开串口：
  mic_console.bat
  mic_console.bat COM7


五、常见故障

“XSCT was not found”
  安装 Vitis 2021.1，或按上面的命令手工指定 xsct.bat。

“No serial port was found”
  检查 USB-UART 线和驱动；在 Windows 设备管理器中确认 COM 口。

“Cannot open COMx”
  关闭 PuTTY、串口助手以及其他占用该 COM 口的软件后重试。

JTAG 找不到 xc7z020 / Cable not found
  检查 JTAG 线、板卡电源和 Xilinx Cable Driver。

出现 DAP transaction error 0x30000021
  退出程序，给板卡断电数秒后重新上电，再双击 mic_demo.bat。

WM8731 I2C timeout / 录音全静音
  断电后重新插紧 AN831 模块，再上电运行。可先按 p 检查 ch0/ch1；
  当前实测麦克风通常为左声道 ch0。

语音 peak 接近 32767 且识别不稳
  按 b 关闭 mic boost，或离麦克风稍远后再试。


六、完整性

启动器每次运行都会依据 manifest.sha256 校验包内所有文件。若出现 checksum
mismatch，请重新复制或重新解压，不要继续下载损坏的 bitstream/ELF。

具体构建版本、源提交和原始产物哈希见 package_info.txt。
