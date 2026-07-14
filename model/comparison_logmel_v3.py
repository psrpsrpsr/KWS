import torch
import torchaudio
import numpy as np
import matplotlib.pyplot as plt

class CustomMelSpectrogram:
    def __init__(self, device, sample_rate=16000, hop_length=160, win_length=480, n_fft=512, n_mels=40):
        self.device = device
        self.sample_rate = sample_rate
        self.hop_length = hop_length
        self.win_length = win_length
        self.n_fft = n_fft
        self.n_mels = n_mels
        
        # 使用torchaudio的Mel滤波器组
        self.mel_transform = torchaudio.transforms.MelSpectrogram(
            sample_rate=sample_rate,
            hop_length=hop_length,
            n_fft=n_fft,
            win_length=win_length,
            n_mels=n_mels,
        ).to(device)
        
        # 获取torchaudio的Mel滤波器组
        self.mel_filters = self.mel_transform.mel_scale.fb.clone().detach()
        
        print(f"Mel filters shape: {self.mel_filters.shape}")
        print(f"Mel filters range: [{self.mel_filters.min().item():.6f}, {self.mel_filters.max().item():.6f}]")
        
    def _create_hamming_window(self, window_length):
        """创建汉明窗"""
        # 汉明窗公式: w(n) = 0.54 - 0.46 * cos(2πn/(N-1))
        n = torch.arange(0, window_length, device=self.device)
        window = 0.54 - 0.46 * torch.cos(2 * torch.pi * n / (window_length - 1))
        print(f"Hamming window created with length {window_length}")
        print(f"Hamming window range: [{window.min().item():.6f}, {window.max().item():.6f}]")
        return window
    
    def _manual_stft_detailed(self, x):
        """详细的手动STFT实现，展示每个步骤"""
        print("\n" + "="*60)
        print("Manual STFT - Detailed Steps")
        print("="*60)
        
 
          # 处理不同维度的输入
        if x.dim() == 3:
            # 三维输入：(batch, channels, time)
            batch_size, num_channels, signal_length = x.shape
            print(f"3D input: batch_size={batch_size}, channels={num_channels}, signal_length={signal_length}")

            # 如果是多声道，取平均转换为单声道（与torchaudio行为一致）
            if num_channels > 1:
                print(f"Converting {num_channels}-channel audio to mono by averaging")
                x = x.mean(dim=1)  # 沿通道维度取平均 -> (batch, time)
            else:
                x = x.squeeze(1)  # 移除通道维度 -> (batch, time)

            batch_size, signal_length = x.shape
            print(f"After channel processing: batch_size={batch_size}, signal_length={signal_length}")

        elif x.dim() == 2:
            # 二维输入：(batch, time)
            batch_size, signal_length = x.shape
            print(f"2D input: batch_size={batch_size}, signal_length={signal_length}")

        else:
            raise ValueError(f"Expected 2D or 3D input, got {x.dim()}D")
        
        # 步骤1: 信号填充 (center=True)
        pad_length = self.n_fft // 2
        print(f"Step 1: Padding - adding {pad_length} samples on both sides")
        
        padded_x = torch.nn.functional.pad(x, (pad_length, pad_length), mode='reflect')
        print(f"After padding: shape={padded_x.shape}")
        
        # 步骤2: 分帧
        num_frames = 1 + (padded_x.shape[1] - self.win_length) // self.hop_length
        print(f"Step 2: Framing - {num_frames} frames, hop_length={self.hop_length}, win_length={self.win_length}")
        
        # 使用unfold进行分帧
        frames = padded_x.unfold(1, self.win_length, self.hop_length)
        print(f"After unfolding: frames shape={frames.shape}")
        
        # 步骤3: 创建和应用汉明窗
        print(f"Step 3: Windowing - creating Hamming window of length {self.win_length}")
        window = self._create_hamming_window(self.win_length)
        
        # 扩展窗函数以匹配frames的形状
        window_expanded = window.unsqueeze(0).unsqueeze(0)  # (1, 1, win_length)
        window_expanded = window_expanded.expand(batch_size, num_frames, self.win_length)
        
        print(f"Applying window to frames...")
        windowed_frames = frames * window_expanded
        print(f"After windowing: shape={windowed_frames.shape}")
        
        # 步骤4: 零填充到n_fft长度
        pad_amount = self.n_fft - self.win_length
        print(f"Step 4: Zero-padding - adding {pad_amount} zeros to each frame")
        
        if pad_amount > 0:
            padded_frames = torch.nn.functional.pad(windowed_frames, (0, pad_amount))
        else:
            padded_frames = windowed_frames
            
        print(f"After zero-padding: shape={padded_frames.shape}")
        
        # 步骤5: 计算FFT
        print(f"Step 5: FFT - computing {self.n_fft}-point FFT for each frame")
        print(f"Using real FFT (onesided=True), output will have {self.n_fft//2 + 1} frequency bins")
        
        # 计算FFT (实数FFT，只返回正频率)
        fft_result = torch.fft.rfft(padded_frames, n=self.n_fft, dim=-1)
        print(f"After FFT: shape={fft_result.shape}, dtype={fft_result.dtype}")
        
        # 步骤6: 调整维度为 (batch, freq_bins, frames)
        fft_result = fft_result.permute(0, 2, 1)
        print(f"After permutation: shape={fft_result.shape}")
        
        # 打印一些统计信息
        magnitude = torch.abs(fft_result)
        print(f"STFT magnitude - min: {magnitude.min().item():.6f}, max: {magnitude.max().item():.6f}, mean: {magnitude.mean().item():.6f}")
        
        return fft_result
    
    def _power_spectrogram(self, stft_result):
        """计算功率谱"""
        print(f"\nStep 6: Power Spectrum - computing |STFT|^2")
        
        # |STFT|^2
        power_spec = torch.abs(stft_result) ** 2
        
        print(f"Power spectrum shape: {power_spec.shape}")
        print(f"Power spectrum range: [{power_spec.min().item():.6f}, {power_spec.max().item():.6f}]")
        
        return power_spec
    
    def _apply_mel_filters(self, power_spec):
        """应用Mel滤波器组"""
        print(f"\nStep 7: Mel Filter Bank Application")
        print(f"power_spec shape: {power_spec.shape}")
        print(f"mel_filters shape: {self.mel_filters.shape}")
        
        # 确保输入是3维的
        if power_spec.dim() == 4:
            power_spec = power_spec.squeeze(1)
        
        batch_size, freq_bins, num_frames = power_spec.shape
        
        # 正确的矩阵乘法：power_spec (batch, freq_bins, frames) 和 mel_filters (freq_bins, n_mels)
        # 使用 einsum 进行清晰的维度指定
        print("Computing: torch.einsum('bft,fn->bnt', power_spec, self.mel_filters)")
        mel_spec = torch.einsum('bft,fn->bnt', power_spec, self.mel_filters)
        
        print(f"Mel spectrum shape: {mel_spec.shape}")
        print(f"Mel spectrum range: [{mel_spec.min().item():.6f}, {mel_spec.max().item():.6f}]")
        
        return mel_spec
    
    def __call__(self, x):
        """完整的Mel频谱计算流程"""
        # 确保输入在正确的设备上
        x = x.to(self.device)
        
        print("\n" + "="*60)
        print("Custom Mel Spectrogram - Complete Pipeline")
        print("="*60)
        
        # 步骤1-5: 手动STFT
        stft_result = self._manual_stft_detailed(x)
        
        # 步骤6: 计算功率谱
        power_spec = self._power_spectrogram(stft_result)
        
        # 步骤7: 应用Mel滤波器组
        mel_spec = self._apply_mel_filters(power_spec)
        
        # 步骤8: 取对数
        print(f"\nStep 8: Log Compression - computing log(mel_spec + 1e-6)")
        log_mel_spec = torch.log(mel_spec + 1e-6)
        
        print(f"Final Log Mel spectrum shape: {log_mel_spec.shape}")
        print(f"Final Log Mel spectrum range: [{log_mel_spec.min().item():.6f}, {log_mel_spec.max().item():.6f}]")
        log_mel_spec = log_mel_spec.unsqueeze(1)  # 添加通道维度，变为 (batch, 1, n_mels, time)
        print(f"log_mel_spec shape: {log_mel_spec.shape}")
        return log_mel_spec

def generate_test_audio(duration=2.0, sample_rate=16000, freq=440):
    """生成测试音频信号"""
    t = torch.linspace(0, duration, int(sample_rate * duration))
    # 生成440Hz正弦波（A4音）
    audio = torch.sin(2 * np.pi * freq * t)
    # 添加一些噪声
    noise = torch.randn_like(audio) * 0.1
    audio = audio + noise
    return audio

def compare_results(lib_result, custom_result, tolerance=1e-5):
    """比较两种方法的结果"""
    print("\n" + "="*60)
    print("Comparison Results")
    print("="*60)
    print(f"Library result shape: {lib_result.shape}")
    print(f"Custom result shape: {custom_result.shape}")
    print()
    
    # 基本统计信息
    print("Library result statistics:")
    print(f"  Min: {lib_result.min().item():.6f}")
    print(f"  Max: {lib_result.max().item():.6f}")
    print(f"  Mean: {lib_result.mean().item():.6f}")
    print(f"  Std: {lib_result.std().item():.6f}")
    print()
    
    print("Custom result statistics:")
    print(f"  Min: {custom_result.min().item():.6f}")
    print(f"  Max: {custom_result.max().item():.6f}")
    print(f"  Mean: {custom_result.mean().item():.6f}")
    print(f"  Std: {custom_result.std().item():.6f}")
    print()
    
    # 如果形状不匹配，尝试转置自定义结果
    if lib_result.shape != custom_result.shape:
        print("Shape mismatch detected. Attempting to transpose custom result...")
        
        # 检查是否是维度顺序问题
        if (lib_result.shape[0] == custom_result.shape[0] and 
            lib_result.shape[1] == custom_result.shape[2] and 
            lib_result.shape[2] == custom_result.shape[1]):
            
            print("Transposing custom result to match library result...")
            custom_result = custom_result.permute(0, 2, 1)  # 交换第1和第2维度
            
            print(f"Custom result shape after transpose: {custom_result.shape}")
    
    # 计算差异
    if lib_result.shape == custom_result.shape:
        diff = torch.abs(lib_result - custom_result)
        max_diff = diff.max().item()
        mean_diff = diff.mean().item()
        
        print(f"Maximum absolute difference: {max_diff:.6f}")
        print(f"Mean absolute difference: {mean_diff:.6f}")
        
        # 检查是否在容差范围内
        if max_diff < tolerance:
            print("✓ Results are within tolerance!")
        else:
            print("✗ Results exceed tolerance!")
            
        return diff, custom_result
    else:
        print("Shape mismatch! Cannot compare directly.")
        print(f"Library shape: {lib_result.shape}, Custom shape: {custom_result.shape}")
        
        return None, custom_result

def visualize_comparison(lib_result, custom_result, diff=None):
    """可视化比较结果"""
    # 确保形状匹配
    if lib_result.shape != custom_result.shape:
        print("Cannot visualize: shapes don't match")
        return
    
    fig, axes = plt.subplots(2, 2, figsize=(15, 12))
    
    # 绘制库函数结果
    im1 = axes[0, 0].imshow(lib_result[0].cpu().numpy(), aspect='auto', origin='lower', cmap='viridis')
    axes[0, 0].set_title('Library Mel Spectrogram')
    axes[0, 0].set_xlabel('Time Frames')
    axes[0, 0].set_ylabel('Mel Bins')
    plt.colorbar(im1, ax=axes[0, 0])
    
    # 绘制自定义实现结果
    im2 = axes[0, 1].imshow(custom_result[0].cpu().numpy(), aspect='auto', origin='lower', cmap='viridis')
    axes[0, 1].set_title('Custom Mel Spectrogram')
    axes[0, 1].set_xlabel('Time Frames')
    axes[0, 1].set_ylabel('Mel Bins')
    plt.colorbar(im2, ax=axes[0, 1])
    
    # 绘制差异（如果存在）
    if diff is not None:
        im3 = axes[1, 0].imshow(diff[0].cpu().numpy(), aspect='auto', origin='lower', cmap='hot')
        axes[1, 0].set_title('Absolute Differences')
        axes[1, 0].set_xlabel('Time Frames')
        axes[1, 0].set_ylabel('Mel Bins')
        plt.colorbar(im3, ax=axes[1, 0])
    
    # 绘制几个示例时间帧的对比
    time_frames_to_plot = [0, lib_result.shape[2]//2, lib_result.shape[2]-1]
    for i, frame_idx in enumerate(time_frames_to_plot):
        if frame_idx < lib_result.shape[2]:
            axes[1, 1].plot(
                lib_result[0, :, frame_idx].cpu().numpy(), 
                label=f'Lib Frame {frame_idx}', 
                linestyle='-'
            )
            axes[1, 1].plot(
                custom_result[0, :, frame_idx].cpu().numpy(), 
                label=f'Custom Frame {frame_idx}', 
                linestyle='--'
            )
    
    axes[1, 1].set_title('Example Frame Comparison')
    axes[1, 1].set_xlabel('Mel Bin')
    axes[1, 1].set_ylabel('Log Magnitude')
    axes[1, 1].legend()
    
    plt.tight_layout()
    plt.savefig('mel_spectrogram_comparison.png', dpi=300, bbox_inches='tight')
    plt.show()
    print("Comparison visualization saved as: mel_spectrogram_comparison.png")

def main():
    """主测试函数"""
    # 设置设备
    device = torch.device("cuda" if torch.cuda.is_available() else "cpu")
    print(f"Using device: {device}")
    
    # 生成测试音频
    print("Generating test audio...")
    test_audio = generate_test_audio(duration=2.0, sample_rate=16000, freq=440)
    test_audio = test_audio.unsqueeze(0)  # 添加batch维度
    
    # 初始化两种实现
    print("Initializing implementations...")
    lib_mel = torchaudio.transforms.MelSpectrogram(
        sample_rate=16000,
        hop_length=160,
        n_fft=512,
        win_length=480,
        n_mels=40,
    ).to(device)
    
    custom_mel = CustomMelSpectrogram(
        device=device,
        sample_rate=16000,
        hop_length=160,
        win_length=480,
        n_fft=512,
        n_mels=40
    )
    
    # 计算Mel频谱
    print("Computing Mel spectrograms...")
    with torch.no_grad():
        # 库函数实现
        lib_result = (lib_mel(test_audio.to(device)) + 1e-6).log()
        
        # 自定义实现（使用手动STFT）
        custom_result = custom_mel(test_audio.to(device))
    
    # 比较结果
    print("\n" + "="*60)
    print("Final Comparison")
    print("="*60)
    diff, custom_result_fixed = compare_results(lib_result, custom_result, tolerance=1e-4)
    
    # 可视化比较
    if diff is not None:
        print("\nGenerating visualization...")
        visualize_comparison(lib_result, custom_result_fixed, diff)
    
    print("\nTest completed!")

if __name__ == "__main__":
    main()