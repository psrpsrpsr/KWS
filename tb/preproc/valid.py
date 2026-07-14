import numpy as np
import matplotlib.pyplot as plt
import os
import sys

# ================= 配置区域 =================
# Verilog 输出文件的路径
VERILOG_OUT_DIR = "E:/vivado_pj/TEST_UNTIL_FFT"
# 文件名模板
FILE_FMT_RE = "frame_{}_re.dat"
FILE_FMT_IM = "frame_{}_im.dat"

# 参数设置
INPUT_LEN = 16000
PAD_LEN = 256
FRAME_LEN = 480
HOP_LEN = 160
FFT_LEN = 512
NUM_FRAMES = 101

# 容差设置
CORR_THRESHOLD = 0.99   # 相关系数阈值 (越接近1越好)
ERROR_THRESHOLD = 5.0   # 平均相对误差阈值 (%)

def load_verilog_frame(frame_idx):
    """读取指定帧的 Verilog 实部和虚部文件"""
    path_re = os.path.join(VERILOG_OUT_DIR, FILE_FMT_RE.format(frame_idx))
    path_im = os.path.join(VERILOG_OUT_DIR, FILE_FMT_IM.format(frame_idx))
    
    if not os.path.exists(path_re) or not os.path.exists(path_im):
        return None
        
    # 读取十进制整数数据
    try:
        re_data = np.loadtxt(path_re, dtype=np.float64)
        im_data = np.loadtxt(path_im, dtype=np.float64)
        
        # 组合成复数
        # 注意：Verilog 输出可能包含截断或缩放，这里读取的是原始整数值
        return re_data + 1j * im_data
    except Exception as e:
        print(f"Error reading frame {frame_idx}: {e}")
        return None

def generate_golden_frames():
    """
    Python 模拟完整的硬件 DSP 流程
    返回: 形状为 (101, 512) 的复数数组，包含所有帧的标准 FFT 结果
    """
    print("Generating Golden Data in Python...")
    
    # 1. 生成原始输入 (0, 1, ..., 15999)
    raw_data = np.arange(INPUT_LEN, dtype=np.float64)
    
    # 2. Reflect Padding (首尾各补 256)
    # mode='reflect' 对应硬件的镜像逻辑: [0, 1, 2] -> pad 1 -> [1, 0, 1, 2]
    # 结果长度 = 256 + 16000 + 256 = 16512
    padded_data = np.pad(raw_data, (PAD_LEN, PAD_LEN), mode='reflect')
    
    print(f"  Raw length: {len(raw_data)}, Padded length: {len(padded_data)}")
    
    # 3. 准备汉明窗
    window = np.hamming(FRAME_LEN)
    
    golden_frames = []
    
    # 4. 循环切分帧
    for i in range(NUM_FRAMES):
        # 计算切片索引
        start_idx = i * HOP_LEN
        end_idx = start_idx + FRAME_LEN
        
        # 切片
        frame_data = padded_data[start_idx : end_idx]
        
        # 加窗
        windowed_data = frame_data * window
        
        # 补零 (480 -> 512)
        fft_input = np.zeros(FFT_LEN)
        fft_input[:FRAME_LEN] = windowed_data
        
        # FFT 变换
        fft_out = np.fft.fft(fft_input)
        golden_frames.append(fft_out)
        
    return np.array(golden_frames)

def compare_results(golden, verilog, frame_idx):
    """比较单帧结果"""
    # 取模（幅度）进行比较，避免相位旋转带来的直接误差
    mag_golden = np.abs(golden)
    mag_verilog = np.abs(verilog)
    
    # 1. 计算相关系数 (Correlation Coefficient)
    # 这能忽略缩放比例 (Scaling) 的影响，主要看波形形状是否一致
    corr = np.corrcoef(mag_golden, mag_verilog)[0, 1]
    
    # 2. 计算缩放比例 (假设 Verilog = Golden * Scale)
    # 使用中位数比值来估算 Scale，避免过零点影响
    valid_idx = mag_golden > 1e-5
    if np.sum(valid_idx) > 0:
        scale_factor = np.median(mag_verilog[valid_idx] / mag_golden[valid_idx])
    else:
        scale_factor = 1.0
        
    # 3. 对齐缩放后计算相对误差
    mag_verilog_norm = mag_verilog / scale_factor
    
    # 加上一个小 epsilon 防止除零
    diff = np.abs(mag_golden - mag_verilog_norm)
    avg_error_pct = np.mean(diff / (mag_golden + 1.0)) * 100
    
    return corr, avg_error_pct, scale_factor

def main():
    # 1. 生成标准结果
    golden_frames = generate_golden_frames()
    
    print(f"\nStarting Batch Verification for {NUM_FRAMES} Frames...")
    print(f"{'Frame':<6} | {'Status':<6} | {'Corr':<8} | {'Error(%)':<10} | {'Scale Factor':<12}")
    print("-" * 60)
    
    pass_count = 0
    fail_count = 0
    total_scales = []
    
    # 2. 批量验证
    for i in range(NUM_FRAMES):
        # 读取 Verilog
        v_frame = load_verilog_frame(i)
        
        if v_frame is None:
            print(f"{i:<6} | MISSING | N/A      | N/A        | N/A")
            fail_count += 1
            continue
            
        if len(v_frame) != FFT_LEN:
            print(f"{i:<6} | SIZEERR | Len={len(v_frame)} | N/A        | N/A")
            fail_count += 1
            continue
            
        # 比较
        g_frame = golden_frames[i]
        corr, err, scale = compare_results(g_frame, v_frame, i)
        total_scales.append(scale)
        
        # 判定
        if corr >= CORR_THRESHOLD:
            status = "PASS"
            pass_count += 1
        else:
            status = "FAIL"
            fail_count += 1
            
        # 打印部分日志 (为了不刷屏，只打印部分关键帧或失败帧)
        # 打印前5帧，最后5帧，以及所有失败帧
        if i < 5 or i >= NUM_FRAMES-5 or status == "FAIL":
            print(f"{i:<6} | {status:<6} | {corr:.6f} | {err:6.2f}     | {scale:.2f}")
            
    print("-" * 60)
    print(f"Summary: PASS={pass_count}, FAIL={fail_count}, Total={NUM_FRAMES}")
    
    if len(total_scales) > 0:
        avg_scale = np.mean(total_scales)
        print(f"Average Hardware Scaling Factor: {avg_scale:.4f}")
        print("Note: Verilog output is scaled standard FFT result * Scale Factor.")
    
    # 3. 绘图：画出最后一帧的对比
    if pass_count > 0:
        last_idx = NUM_FRAMES - 1
        v_last = load_verilog_frame(last_idx)
        g_last = golden_frames[last_idx]
        
        if v_last is not None:
            plt.figure(figsize=(12, 6))
            plt.subplot(2,1,1)
            plt.title(f"Frame {last_idx} Magnitude Comparison")
            plt.plot(np.abs(g_last), label='Python Golden')
            # 这里的 v_last 需要除以 scale 才能和 python 对齐显示
            plt.plot(np.abs(v_last)/avg_scale, label='Verilog (Normalized)', linestyle='--')
            plt.legend()
            plt.grid(True)
            
            plt.subplot(2,1,2)
            plt.title("Error (Difference)")
            plt.plot(np.abs(np.abs(g_last) - np.abs(v_last)/avg_scale), color='red')
            plt.grid(True)
            plt.tight_layout()
            plt.show()

if __name__ == "__main__":
    main()