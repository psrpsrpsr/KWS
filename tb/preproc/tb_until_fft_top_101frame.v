`timescale 1ns / 1ps

module tb_until_fft_top();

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
    wire [15:0]  m_axis_fft_tuser;
    wire        m_axis_fft_tlast;
    wire        m_axis_fft_tvalid;
    reg         m_axis_fft_tready;

    // 仿真控制变量
    integer i;
    
    // =========================================================================
    // 新增：文件处理相关变�?
    // =========================================================================
    integer frame_cnt;          // 帧计数器
    integer file_handle_re;     // 实部文件句柄
    integer file_handle_im;     // 虚部文件句柄
    reg [8*256:1] filename_re;  // 用于存储动�?�生成的实部文件�? (支持256个字符长�?)
    reg [8*256:1] filename_im;  // 用于存储动�?�生成的虚部文件�?

    // =========================================================================
    // 2. 时钟与复位生�?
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
    // 3. DUT 实例�?
    // =========================================================================
    until_fft_top u_until_fft_top (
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
    // 4. 主输入流程控�? (保持不变)
    // =========================================================================
    initial begin
        s_axis_input_tvalid = 0;
        s_axis_input_tdata = 0;
        s_axis_input_tlast = 0;
        s_axis_fft_config_tvalid = 0;
        s_axis_fft_config_tdata = 0;
        m_axis_fft_tready = 1; 

        wait(rst_n == 1);
        @(posedge clk);
        #20;

        // Step A: FFT Config
        $display("Sending FFT Configuration...");
        s_axis_fft_config_tdata = 8'b0000_0001; 
        s_axis_fft_config_tvalid = 1;
        while (!s_axis_fft_config_tready) @(posedge clk);
        @(posedge clk); 
        s_axis_fft_config_tvalid = 0;
        #100;

        // Step B: Send Data
        $display("Starting Input Data Stream (0 to 15999)...");
        @(posedge clk);
        #1;
        for (i = 0; i < 16000; i = i + 1) begin
            while (!s_axis_input_tready) @(posedge clk);
            #1; 
            s_axis_input_tvalid = 1;
            s_axis_input_tdata = i[15:0];
            if (i == 15999) s_axis_input_tlast = 1;
            else s_axis_input_tlast = 0;
            @(posedge clk);
        end
        
        #1;
        s_axis_input_tvalid = 0;
        s_axis_input_tlast = 0;
        s_axis_input_tdata = 0;

        $display("Input data finished. Waiting for FFT outputs...");
    end

    // =========================================================================
    // 5. [核心修改] 文件管理与数据写入�?�辑
    // =========================================================================
    
    // 初始化：打开�?0帧的文件
    initial begin
        frame_cnt = 0;
        // 动�?�生成文件名
        $sformat(filename_re, "E:/vivado_pj/TEST_UNTIL_FFT/frame_%0d_re.dat", frame_cnt);
        $sformat(filename_im, "E:/vivado_pj/TEST_UNTIL_FFT/frame_%0d_im.dat", frame_cnt);
        
        file_handle_re = $fopen(filename_re, "w");
        file_handle_im = $fopen(filename_im, "w");
        
        if (!file_handle_re || !file_handle_im) begin
            $display("Error: Could not open initial files.");
            $finish;
        end
        $display("Opened Frame %0d files.", frame_cnt);
    end

    // 写入与切换�?�辑
    always @(posedge clk) begin
        // 当握手成功时 (Valid & Ready)
        if (m_axis_fft_tvalid && m_axis_fft_tready) begin
            
            // 1. 写入当前数据到当前打�?的文�?
            $fdisplay(file_handle_re, "%d", $signed(m_axis_fft_tdata[31:0]));
            $fdisplay(file_handle_im, "%d", $signed(m_axis_fft_tdata[63:32]));

            // 2. �?查是否是�?帧的结束 (TLAST)
            if (m_axis_fft_tlast) begin
                $display("Frame %0d finished at time %t", frame_cnt, $time);
                
                // 关闭当前文件
                $fclose(file_handle_re);
                $fclose(file_handle_im);
                
                // 帧计数加1
                frame_cnt = frame_cnt + 1;

                // 3. 判断是否达到101�?
                if (frame_cnt >= 101) begin
                    $display("All 101 frames captured. Simulation Finishing...");
                    #100;
                    $stop; // 结束仿真
                end
                else begin
                    // 4. 打开下一帧的新文�?
                    $sformat(filename_re, "E:/vivado_pj/TEST_UNTIL_FFT/frame_%0d_re.dat", frame_cnt);
                    $sformat(filename_im, "E:/vivado_pj/TEST_UNTIL_FFT/frame_%0d_im.dat", frame_cnt);
                    
                    file_handle_re = $fopen(filename_re, "w");
                    file_handle_im = $fopen(filename_im, "w");
                    
                    if (!file_handle_re || !file_handle_im) begin
                        $display("Error: Could not open files for frame %0d.", frame_cnt);
                        $stop;
                    end
                end
            end
        end
    end

endmodule