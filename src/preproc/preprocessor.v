`timescale 1ns / 1ps

module preprocessor(
    input wire clk,
    input wire rst_n,

    // ========================================================
    // 1. 系统输入接口 (16bit PCM Audio)
    // ========================================================
    input  wire [15:0] s_axis_audio_tdata,
    input  wire        s_axis_audio_tlast,
    input  wire        s_axis_audio_tvalid,
    output wire        s_axis_audio_tready,

    // ========================================================
    // 2. FFT 配置接口
    // ========================================================
    input  wire [7:0]  s_axis_fft_config_tdata,
    input  wire        s_axis_fft_config_tvalid,
    output wire        s_axis_fft_config_tready,

    // ========================================================
    // 3. 最终输出接口 (Log Mel Energy)
    // ========================================================
    // 数据格式: Q16.16 Fixed Point
    output wire [31:0] m_axis_result_tdata,
    output wire        m_axis_result_tvalid,
    output wire        m_axis_result_tlast,
    input  wire        m_axis_result_tready
);

    // ========================================================
    // 内部信号声明 (AXI-Stream Interconnects)
    // ========================================================

    // --- 1. FFT Output -> Energy Quantization Input ---
    wire [63:0] w_fft_to_energy_tdata;  // {Imag, Real}
    wire [15:0] w_fft_to_energy_tuser;  // FFT Index / Overflow
    wire        w_fft_to_energy_tvalid;
    wire        w_fft_to_energy_tlast;
    wire        w_fft_to_energy_tready;

    // --- 2. Energy Quantization Output -> Mel Filter Input ---
    // 中间信号：CORDIC 输出是 64位 {Phase, Mag}，需要截取
    wire [63:0] w_cordic_dout_tdata;    
    wire [31:0] w_energy_to_mel_tdata;  // 截取后的 Magnitude
    wire        w_energy_to_mel_tvalid;
    wire        w_energy_to_mel_tlast;
    wire        w_energy_to_mel_tready;

    // --- 3. Mel Filter Output -> Log Transform Input ---
    wire [31:0] w_mel_to_log_tdata;
    wire [5:0]  w_mel_to_log_tid;       // Filter ID (0-39)
    wire        w_mel_to_log_tvalid;
    wire        w_mel_to_log_tlast;
    wire        w_mel_to_log_tready;


    // ========================================================
    // Module 1: System Processing Top (Padding -> Window -> FFT)
    // ========================================================
    // 注意：这里使用了你提供的模块名 until_fft_top
    // ========================================================
    until_fft_top u_until_fft_top (
        .clk                      (clk),
        .rst_n                    (rst_n),
        
        // Audio Input
        .s_axis_input_tdata       (s_axis_audio_tdata),
        .s_axis_input_tlast       (s_axis_audio_tlast),
        .s_axis_input_tvalid      (s_axis_audio_tvalid),
        .s_axis_input_tready      (s_axis_audio_tready),
        
        // FFT Config
        .s_axis_fft_config_tdata  (s_axis_fft_config_tdata),
        .s_axis_fft_config_tvalid (s_axis_fft_config_tvalid),
        .s_axis_fft_config_tready (s_axis_fft_config_tready),
        
        // FFT Output
        .m_axis_fft_tdata         (w_fft_to_energy_tdata),
        .m_axis_fft_tuser         (w_fft_to_energy_tuser),
        .m_axis_fft_tlast         (w_fft_to_energy_tlast),
        .m_axis_fft_tvalid        (w_fft_to_energy_tvalid),
        
        // 注意：由于 cordic_energy 没有 ready 接口，这里我们假设它总是 ready
        // 强行拉高 FFT 的输出 ready，防止死锁
        .m_axis_fft_tready        (1'b1) 
    );

    // ========================================================
    // Module 2: Energy Quantization (Magnitude Calculation)
    // 功能: Sqrt(Re^2 + Im^2) 使用 CORDIC IP
    // ========================================================
    
    // 实例化 CORDIC IP
    cordic_energy u_energy_quant (
        .aclk                    (clk),
        .aresetn                 (rst_n),
        
        // Input: Cartesian (FFT Output {Imag, Real})
        .s_axis_cartesian_tvalid (w_fft_to_energy_tvalid),
        .s_axis_cartesian_tlast  (w_fft_to_energy_tlast),
        .s_axis_cartesian_tdata  (w_fft_to_energy_tdata), // 64-bit matches FFT output
        
        // Output: Amplitude/Modulus
        .m_axis_dout_tvalid      (w_energy_to_mel_tvalid),
        .m_axis_dout_tlast       (w_energy_to_mel_tlast),
        .m_axis_dout_tdata       (w_cordic_dout_tdata)    // 64-bit output
    );

    // --------------------------------------------------------
    // 数据截取逻辑
    // --------------------------------------------------------
    // CORDIC Translate 模式输出通常是 {Phase, Magnitude}。
    // Magnitude (模值) 通常位于低位。我们需要确认 IP 配置。
    // 假设配置为输出 Modulus，且位宽对其，取低 32 位作为能量值。
    assign w_energy_to_mel_tdata = w_cordic_dout_tdata[31:0];

    // 由于 CORDIC IP 没有输入 ready 端口 (Non-blocking mode)，
    // 我们不需要(也无法)连接 w_energy_to_mel_tready 到 CORDIC。
    // 这意味着整个流水线必须保证下游 (Mel Filter) 能全速处理数据，或者 Mel Filter 也是 Non-blocking 的。

    // ========================================================
    // Module 3: Mel Filter Bank
    // 功能: Mel 滤波累加
    // ========================================================
    mel_filter_bank_top u_mel_filter (
        .clk                  (clk),
        .rst_n                (rst_n),
        
        // Input (Power/Energy Spectrum)
        .s_axis_power_tdata   (w_energy_to_mel_tdata),
        .s_axis_power_tvalid  (w_energy_to_mel_tvalid),
        .s_axis_power_tlast   (w_energy_to_mel_tlast),
        
        // Output ready 信号被悬空，因为 CORDIC 不支持反压。
        // 实际上这行可以连接到 debug 信号或者忽略
        .s_axis_power_tready  (w_energy_to_mel_tready),
        
        // Output (Mel Energy)
        .m_axis_mel_tdata     (w_mel_to_log_tdata),
        .m_axis_mel_tid       (w_mel_to_log_tid),
        .m_axis_mel_tvalid    (w_mel_to_log_tvalid),
        .m_axis_mel_tlast     (w_mel_to_log_tlast),
        .m_axis_mel_tready    (w_mel_to_log_tready)
    );

    // ========================================================
    // Module 4: Logarithmic Transformation
    // 功能: Log2(x)
    // ========================================================
    axis_log2 u_log_transform (
        .aclk                 (clk),
        .aresetn              (rst_n),
        
        // Input (Mel Energy)
        .s_axis_tdata         (w_mel_to_log_tdata),
        .s_axis_tvalid        (w_mel_to_log_tvalid),
        .s_axis_tlast         (w_mel_to_log_tlast),
        .s_axis_tready        (w_mel_to_log_tready),
        
        // Output (Final Feature)
        .m_axis_tdata         (m_axis_result_tdata),
        .m_axis_tvalid        (m_axis_result_tvalid),
        .m_axis_tlast         (m_axis_result_tlast),
        .m_axis_tready        (m_axis_result_tready)
    );

endmodule