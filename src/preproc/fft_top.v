`timescale 1ns / 1ps

module fft_real_wrapper(
    input wire clk,
    input wire rst_n,

    // ==========================================================
    // 1. Config Interface (直接透传给 FFT)
    // ==========================================================
    input  wire [7 : 0]  s_axis_config_tdata,
    input  wire          s_axis_config_tvalid,
    output wire          s_axis_config_tready,

    // ==========================================================
    // 2. Data Input Interface (直接透传给 FFT)
    // ==========================================================
    input  wire [31 : 0] s_axis_data_tdata,
    input  wire          s_axis_data_tvalid,
    output wire          s_axis_data_tready,
    input  wire          s_axis_data_tlast,

    // ==========================================================
    // 3. Data Output Interface (核心修改部分)
    // 功能：只输出前 257 点 (0~256)，并在第 257 点拉高 tlast
    // ==========================================================
    output wire [63 : 0] m_axis_data_tdata,
    output wire [15 : 0] m_axis_data_tuser,
    output wire          m_axis_data_tvalid,
    input  wire          m_axis_data_tready,
    output wire          m_axis_data_tlast,

    // ==========================================================
    // 4. Events (可选透传)
    // ==========================================================
    output wire event_frame_started,
    output wire event_tlast_unexpected,
    output wire event_tlast_missing,
    output wire event_status_channel_halt,
    output wire event_data_in_channel_halt,
    output wire event_data_out_channel_halt
);

    // ==========================================================
    // 内部信号声明：用于连接 FFT IP 的原始输出
    // ==========================================================
    wire [63:0] fft_m_tdata;
    wire [15:0] fft_m_tuser;
    wire        fft_m_tvalid;
    wire        fft_m_tlast;  // FFT 原生的 last (在第 512 点出现)
    wire        fft_m_tready; // 我们控制的 ready 信号

    // 输出点数计数器 (0 ~ 511)
    reg [8:0]   out_cnt;

    // ==========================================================
    // FFT IP 实例化
    // ==========================================================
    fft512 u_fft(
        .aclk                        (clk),
        .aresetn                     (rst_n),
        
        // Config Slave
        .s_axis_config_tdata         (s_axis_config_tdata),
        .s_axis_config_tvalid        (s_axis_config_tvalid),
        .s_axis_config_tready        (s_axis_config_tready),
        
        // Data Slave
        .s_axis_data_tdata           (s_axis_data_tdata),
        .s_axis_data_tvalid          (s_axis_data_tvalid),
        .s_axis_data_tready          (s_axis_data_tready),
        .s_axis_data_tlast           (s_axis_data_tlast),
        
        // Data Master (连接到内部信号)
        .m_axis_data_tdata           (fft_m_tdata),
        .m_axis_data_tuser           (fft_m_tuser),
        .m_axis_data_tvalid          (fft_m_tvalid),
        .m_axis_data_tready          (fft_m_tready), // 由下方逻辑控制
        .m_axis_data_tlast           (fft_m_tlast),
        
        // Events
        .event_frame_started         (event_frame_started),
        .event_tlast_unexpected      (event_tlast_unexpected),
        .event_tlast_missing         (event_tlast_missing),
        .event_status_channel_halt   (event_status_channel_halt),
        .event_data_in_channel_halt  (event_data_in_channel_halt),
        .event_data_out_channel_halt (event_data_out_channel_halt)
    );

    // ==========================================================
    // 核心截断逻辑
    // ==========================================================

    // 1. 计数器逻辑
    // 只要 FFT 输出有效握手 (valid && ready)，计数器就加 1
    // 遇到 FFT 原生的 last (第 512 点) 时归零
    always @(posedge clk) begin
        if (!rst_n) begin
            out_cnt <= 9'd0;
        end
        else if (fft_m_tvalid && fft_m_tready) begin
            if (fft_m_tlast)
                out_cnt <= 9'd0;
            else
                out_cnt <= out_cnt + 1'b1;
        end
    end

    // 定义有效范围：前 257 个点 (索引 0 到 256)
    // 0: DC
    // 1~255: 正频率
    // 256: Nyquist
    wire is_valid_range = (out_cnt <= 9'd256);

    // 2. Data & User 透传
    // 数据线始终连通，靠 Valid 信号来屏蔽无效数据
    assign m_axis_data_tdata = fft_m_tdata;
    assign m_axis_data_tuser = fft_m_tuser;

    // 3. Valid 信号控制
    // 只有在有效范围内 (0~256) 且 FFT 输出有效时，才向外拉高 Valid
    assign m_axis_data_tvalid = is_valid_range ? fft_m_tvalid : 1'b0;

    // 4. Last 信号重构 [关键]
    // 我们需要在第 257 个点 (Index 256) 伪造一个 Last 信号
    // 让下游模块以为这就传输结束了
    assign m_axis_data_tlast  = (out_cnt == 9'd256) && fft_m_tvalid;

    // 5. Ready 信号控制 (Drain Logic) [关键优化]
    // - 如果在有效范围内 (0~256)：Ready 信号由下游 (外部) 决定，允许反压。
    // - 如果在丢弃范围内 (257~511)：强制 Ready = 1。
    //   为什么？因为我们屏蔽了 Valid，下游收不到数据，自然不会给 Ready。
    //   如果不强制拉高 Ready，FFT 核就会堵塞，无法吐出后半段数据，导致下一帧无法开始。
    assign fft_m_tready = is_valid_range ? m_axis_data_tready : 1'b1;

endmodule