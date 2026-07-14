`timescale 1ns / 1ps

module tb_system_processing_top();

    // =========================================================================
    // 1. 信号声明
    // =========================================================================
    reg clk;
    reg rst_n;

    // 输入数据接口
    reg [15:0] s_axis_input_tdata;
    reg        s_axis_input_tlast;
    reg        s_axis_input_tvalid;
    wire       s_axis_input_tready;

    // FFT 配置接口
    reg [7:0]  s_axis_fft_config_tdata;
    reg        s_axis_fft_config_tvalid;
    wire       s_axis_fft_config_tready;

    // 输出数据接口
    wire [63:0] m_axis_fft_tdata;
    wire [7:0]  m_axis_fft_tuser;
    wire        m_axis_fft_tlast;
    wire        m_axis_fft_tvalid;
    reg         m_axis_fft_tready;

    // 仿真控制变量
    integer i;
    reg input_data_finished_flag; // 标记输入是否完成
    
    // 文件句柄
    integer file_handle_re;
    integer file_handle_im;

    // =========================================================================
    // 2. 时钟与复位生成
    // =========================================================================
    initial begin
        clk = 0;
        forever #5 clk = ~clk; // 100MHz
    end

    initial begin
        rst_n = 0;
        #100;
        rst_n = 1;
    end

    // =========================================================================
    // 3. DUT (Device Under Test) 实例化
    // =========================================================================
    system_processing_top u_dut (
        .clk                     (clk),
        .rst_n                   (rst_n),

        .s_axis_input_tdata      (s_axis_input_tdata),
        .s_axis_input_tlast      (s_axis_input_tlast),
        .s_axis_input_tvalid     (s_axis_input_tvalid),
        .s_axis_input_tready     (s_axis_input_tready),

        .s_axis_fft_config_tdata (s_axis_fft_config_tdata),
        .s_axis_fft_config_tvalid(s_axis_fft_config_tvalid),
        .s_axis_fft_config_tready(s_axis_fft_config_tready),

        .m_axis_fft_tdata        (m_axis_fft_tdata),
        .m_axis_fft_tuser        (m_axis_fft_tuser),
        .m_axis_fft_tlast        (m_axis_fft_tlast),
        .m_axis_fft_tvalid       (m_axis_fft_tvalid),
        .m_axis_fft_tready       (m_axis_fft_tready)
    );

    // =========================================================================
    // 4. 主输入流程控制
    // =========================================================================
    initial begin
        // 初始化信号
        s_axis_input_tvalid = 0;
        s_axis_input_tdata = 0;
        s_axis_input_tlast = 0;
        
        s_axis_fft_config_tvalid = 0;
        s_axis_fft_config_tdata = 0;
        
        m_axis_fft_tready = 1; // 下游时刻准备好接收
        input_data_finished_flag = 0;

        // 等待复位释放
        wait(rst_n == 1);
        @(posedge clk);
        #20;

        // --------------------------------------------------------
        // Step A: 发送 FFT 配置 (必须步骤)
        // --------------------------------------------------------
        // 假设配置数据为 8'b1 (bit0=1 表示 FWD FFT, bit0=0 表示 IFFT)
        // 具体配置值需参考你的 FFT IP 设置
        // --------------------------------------------------------
        $display("Sending FFT Configuration...");
        s_axis_fft_config_tdata = 8'b0000_0001; 
        s_axis_fft_config_tvalid = 1;
        
        // 等待 Config Ready
        while (!s_axis_fft_config_tready) @(posedge clk);
        
        // 握手成功，保持一拍
        @(posedge clk); 
        s_axis_fft_config_tvalid = 0;
        #100; // 等待配置生效

        // --------------------------------------------------------
        // Step B: 发送 16000 个数据点 (你的代码片段)
        // --------------------------------------------------------
        $display("Starting Input Data Stream (0 to 15999)...");
        
        @(posedge clk);
        #1;
        for (i = 0; i < 16000; i = i + 1) begin
            // 每次发送前检查 Ready
            while (!s_axis_input_tready) @(posedge clk);
            
            #1; // 模拟建立时间
            s_axis_input_tvalid = 1;
            s_axis_input_tdata = i[15:0]; // 数据值为 0, 1, 2...
            
            if (i == 15999) 
                s_axis_input_tlast = 1;
            else
                s_axis_input_tlast = 0;
            
            @(posedge clk);
        end
        
        #1;
        s_axis_input_tvalid = 0;
        s_axis_input_tlast = 0;
        s_axis_input_tdata = 0;

        $display("Input data finished. Waiting for padding and output...");
        
        // 标记输入已完成，通知监控进程
        input_data_finished_flag = 1;
    end

    // =========================================================================
    // 5. 数据保存 (Real Part)
    // =========================================================================
    initial begin
        // 注意：请确保路径文件夹存在
        file_handle_re = $fopen("E:/vivado_pj/TEST_UNTIL_FFT/fft_output_re.dat", "w");
        if (!file_handle_re) begin
            $display("Error: Could not open RE file.");
            $finish;
        end
        
        forever begin
            @(posedge clk); 
            // 捕获有效握手时刻的数据
            if(m_axis_fft_tvalid && m_axis_fft_tready) begin
                // 低 32 位是实部 (根据顶层连接: {Imag, Real})
                $fdisplay(file_handle_re, "%d", $signed(m_axis_fft_tdata[31:0]));
            end
        end
    end

    // =========================================================================
    // 6. 数据保存 (Imaginary Part)
    // =========================================================================
    initial begin
        // 注意：请确保路径文件夹存在
        file_handle_im = $fopen("E:/vivado_pj/TEST_UNTIL_FFT/fft_output_im.dat", "w");
        if (!file_handle_im) begin
            $display("Error: Could not open IM file.");
            $finish;
        end
        
        forever begin
            @(posedge clk); 
            // 捕获有效握手时刻的数据
            if(m_axis_fft_tvalid && m_axis_fft_tready) begin
                // 高 32 位是虚部
                $fdisplay(file_handle_im, "%d", $signed(m_axis_fft_tdata[63:32]));
            end
        end
    end

    // =========================================================================
    // 7. 仿真结束控制
    // =========================================================================
    always @(posedge clk) begin
        // 条件：输入已结束 AND 收到输出有效数据 AND 收到 Last 信号
        if(input_data_finished_flag && m_axis_fft_tvalid && m_axis_fft_tready && m_axis_fft_tlast) begin
            $display("Received TLAST from FFT. Simulation Finishing...");
            #100; // 多跑一点时间以确保波形完整
            
            $fclose(file_handle_re);
            $fclose(file_handle_im);
            $display("Files closed. Testbench finished.");
            $stop;
        end
    end

endmodule