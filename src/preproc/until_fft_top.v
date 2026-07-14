`timescale 1ns / 1ps

module until_fft_top(
    input wire clk,     
    input wire rst_n,   
        // 系统复位（低电平有效）

    // --------------------------------------------------------
    // 1. 数据输入接口 (Input -> Reflect Padding)
    // --------------------------------------------------------
    input  wire [15:0] s_axis_input_tdata,
    input  wire        s_axis_input_tlast,
    input  wire        s_axis_input_tvalid,
    output wire        s_axis_input_tready,

    // --------------------------------------------------------
    // 2. FFT 配置接口 (Config Interface)
    // --------------------------------------------------------
    input  wire [7:0]  s_axis_fft_config_tdata,
    input  wire        s_axis_fft_config_tvalid,
    output wire        s_axis_fft_config_tready,

    // --------------------------------------------------------
    // 3. 数据输出接口 (Output <- FFT Wrapper)
    // --------------------------------------------------------
    output wire [63:0] m_axis_fft_tdata,   // 高32位虚部，低32位实部
    output wire [15:0]  m_axis_fft_tuser,   // 输出 index (截取低8位)
    output wire        m_axis_fft_tlast,   // 在第 257 个点拉高
    output wire        m_axis_fft_tvalid,  // 只在前 257 个点有效
    input  wire        m_axis_fft_tready
    );

    // =========================================================================
    // 内部信号声明
    // =========================================================================

    // --- 信号: Reflect Padding -> Hamming Window ---
    wire [15:0] w_reflect_to_hamming_tdata;
    wire        w_reflect_to_hamming_tvalid;
    wire        w_reflect_to_hamming_tlast;
    wire        w_reflect_to_hamming_tready;

    // --- 信号: Hamming Window -> FFT Wrapper (原始输出) ---
    wire [31:0] w_hamming_out_tdata;
    wire        w_hamming_out_tvalid;
    wire        w_hamming_out_tlast;
    wire        w_hamming_out_tready;

    // --- 信号: Hamming Window -> FFT Wrapper (截位处理后) ---
    wire [31:0] w_fft_in_tdata; // 构造好的复数数据 {Imag=0, Real=Data}



    // =========================================================================
    // 模块 1: Reflect Padding
    // =========================================================================
    reflect_paddding u_reflect_padding (
        .clk_in           (clk),
        .rst_n_in         (rst_n),
        
        // Slave Interface (来自顶层输入)
        .s_axis_tdata     (s_axis_input_tdata),
        .s_axis_tlast     (s_axis_input_tlast),
        .s_axis_tvalid    (s_axis_input_tvalid),
        .s_axis_tready    (s_axis_input_tready),
        
        // Master Interface (发送给 Hamming)
        .m_axis_tdata     (w_reflect_to_hamming_tdata),
        .m_axis_tlast     (w_reflect_to_hamming_tlast),
        .m_axis_tvalid    (w_reflect_to_hamming_tvalid),
        .m_axis_tready    (w_reflect_to_hamming_tready)
    );

    // =========================================================================
    // 模块 2: Hamming Window
    // =========================================================================
    hamming_window_top u_hamming_window (
        .clk_in                         (clk),
        .rstn_in                        (rst_n),
        
        // Slave Interface (接收来自 Reflect 的数据)
        .slave_hamming_axis_tdata_in    (w_reflect_to_hamming_tdata),
        .slave_hamming_axis_tlast_in    (w_reflect_to_hamming_tlast),
        .slave_hamming_axis_tvalid_in   (w_reflect_to_hamming_tvalid),
        .slave_hamming_axis_tready_out  (w_reflect_to_hamming_tready),
        
        // Master Interface (输出原始 32bit 数据)
        .master_hamming_axis_tdata_out  (w_hamming_out_tdata),
        .master_hamming_axis_tlast_out  (w_hamming_out_tlast),
        .master_hamming_axis_tvalid_out (w_hamming_out_tvalid),
        .master_hamming_axis_tready_in  (w_hamming_out_tready) 
        // 注意：这里的 ready 信号来自 FFT Wrapper 的输入 ready
    );

    // =========================================================================
    // 数据流处理逻辑：截位与拼接
    // 要求：保留符号位 [31]，取 [29:15]，组合成 16bit 实部，虚部补 0
    // FFT Input Format: {Imag(16bit), Real(16bit)}
    // =========================================================================
    
    // 实部：拼接符号位和数据位
    wire [15:0] w_data_real_16bit;
    assign w_data_real_16bit = {w_hamming_out_tdata[31], w_hamming_out_tdata[29:15]};

    // 虚部：补零
    wire [15:0] w_data_imag_16bit;
    assign w_data_imag_16bit = 16'd0;

    // 组合成 FFT 所需的 32位接口数据
    assign w_fft_in_tdata = {w_data_imag_16bit, w_data_real_16bit};

    // =========================================================================
    // 模块 3: FFT Real Wrapper
    // 功能：执行 512点 FFT，但只输出前 257 个有效实数频点
    // =========================================================================
    fft_real_wrapper u_fft_wrapper (
        .clk                         (clk),
        .rst_n                       (rst_n),
        
        // 1. Config Interface (直接引出到顶层)
        .s_axis_config_tdata         (s_axis_fft_config_tdata),
        .s_axis_config_tvalid        (s_axis_fft_config_tvalid),
        .s_axis_config_tready        (s_axis_fft_config_tready),
        
        // 2. Data Input Interface (接收处理后的 Hamming数据)
        .s_axis_data_tdata           (w_fft_in_tdata),       // 拼接好的复数数据
        .s_axis_data_tvalid          (w_hamming_out_tvalid), 
        .s_axis_data_tready          (w_hamming_out_tready), // Wrapper 内部会处理反压
        .s_axis_data_tlast           (w_hamming_out_tlast),
        
        // 3. Data Output Interface (输出到顶层)
        // 注意：这里只会输出前 257 个点，tlast 会在第 257 个点拉高
        .m_axis_data_tdata           (m_axis_fft_tdata),
        .m_axis_data_tuser           (m_axis_fft_tuser),  // 内部 wire，16bit
        .m_axis_data_tvalid          (m_axis_fft_tvalid),
        .m_axis_data_tready          (m_axis_fft_tready),
        .m_axis_data_tlast           (m_axis_fft_tlast),
        
        // 4. Events (目前悬空，如需调试可引出)
        .event_frame_started         (),
        .event_tlast_unexpected      (),
        .event_tlast_missing         (),
        .event_status_channel_halt   (),
        .event_data_in_channel_halt  (),
        .event_data_out_channel_halt ()
    );


endmodule