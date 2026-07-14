`timescale 1ns / 1ps

module tb_mel_filter_bank_top();

    // ==========================================================
    // 1. 信号声明
    // ==========================================================
    reg clk;
    reg rst_n;

    // 输入接口
    reg  [31:0] s_axis_power_tdata;
    reg         s_axis_power_tvalid;
    reg         s_axis_power_tlast;
    wire        s_axis_power_tready;

    // 输出接口
    wire [31:0] m_axis_mel_tdata;
    wire [5:0]  m_axis_mel_tid;
    wire        m_axis_mel_tvalid;
    wire        m_axis_mel_tlast;
    reg         m_axis_mel_tready;

    // 仿真变量
    integer i, k;
    integer file_handle;

    // ==========================================================
    // 2. 时钟与复位
    // ==========================================================
    initial begin
        clk = 0;
        forever #5 clk = ~clk; // 100MHz
    end

    initial begin
        rst_n = 0;
        #100;
        rst_n = 1;
    end

    // ==========================================================
    // 3. DUT 实例化
    // ==========================================================
    mel_filter_bank_top u_dut (
        .clk                 (clk),
        .rst_n               (rst_n),
        
        .s_axis_power_tdata  (s_axis_power_tdata),
        .s_axis_power_tvalid (s_axis_power_tvalid),
        .s_axis_power_tlast  (s_axis_power_tlast),
        .s_axis_power_tready (s_axis_power_tready),
        
        .m_axis_mel_tdata    (m_axis_mel_tdata),
        .m_axis_mel_tid      (m_axis_mel_tid),
        .m_axis_mel_tvalid   (m_axis_mel_tvalid),
        .m_axis_mel_tlast    (m_axis_mel_tlast),
        .m_axis_mel_tready   (m_axis_mel_tready)
    );

    // ==========================================================
    // 4. 输出监测与文件保存
    // ==========================================================
    initial begin
        m_axis_mel_tready = 1; // 始终准备好接收
        file_handle = $fopen("mel_output_sim.txt", "w");
        
        forever begin
            @(posedge clk);
            if (m_axis_mel_tvalid && m_axis_mel_tready) begin
                $display("Time %t | Mel Filter ID: %2d | Energy: %d", 
                         $time, m_axis_mel_tid, m_axis_mel_tdata);
                
                $fdisplay(file_handle, "%d %d", m_axis_mel_tid, m_axis_mel_tdata);
                
                if (m_axis_mel_tlast) begin
                    $display("--- Frame Output Finished ---");
                    $fdisplay(file_handle, "--- Frame End ---");
                end
            end
        end
    end

    // ==========================================================
    // 5. 激励生成任务
    // ==========================================================
    
    // 任务：发送一帧 257 个点
    // type: 0 = Constant(1000), 1 = Ramp
    task send_frame(input integer frame_idx, input integer data_pattern);
        integer j;
        reg [31:0] data_val;
        begin
            $display("-------------------------------------------");
            $display("Sending Frame %0d Start...", frame_idx);
            
            @(posedge clk);
            #1; // 模拟建立时间

            for (j = 0; j < 257; j = j + 1) begin
                
                // 生成测试数据
                if (data_pattern == 0)
                    data_val = 32'd1000;         // 常数
                else
                    data_val = j * 100;          // 斜坡 (0, 100, 200...)

                // 驱动接口
                s_axis_power_tvalid = 1;
                s_axis_power_tdata  = data_val;
                
                // 处理 Last 信号 (第 257 个点，索引 256)
                if (j == 256)
                    s_axis_power_tlast = 1;
                else
                    s_axis_power_tlast = 0;

                // 等待 Ready (虽然本设计一直 Ready，但为了规范)
                @(posedge clk);
                while (!s_axis_power_tready) @(posedge clk);
                #1; // 保持数据后的延迟
            end

            // 结束发送
            s_axis_power_tvalid = 0;
            s_axis_power_tlast  = 0;
            s_axis_power_tdata  = 0;
            
            $display("Sending Frame %0d Done.", frame_idx);
        end
    endtask

    // ==========================================================
    // 6. 主测试流程
    // ==========================================================
    initial begin
        // 初始化
        s_axis_power_tvalid = 0;
        s_axis_power_tdata  = 0;
        s_axis_power_tlast  = 0;

        // 等待复位
        wait(rst_n == 1);
        @(posedge clk);
        #100;

        // --- 发送第 0 帧 (常数数据) ---
        // 预期：输出的能量值应该反映滤波器系数的累加和
        send_frame(0, 0); 

        // --- 模拟帧间隔 (Idle Gap) ---
        // 验证电路能否在停顿后正确处理下一帧，且内部累加器是否已归零
        #500; 

        // --- 发送第 1 帧 (斜坡数据) ---
        // 预期：高频段滤波器的能量值应显著大于低频段
        send_frame(1, 1);

        // --- 等待处理完成 ---
        // 流水线延迟 + 40个滤波器的输出时间
        #2000;
        
        $fclose(file_handle);
        $display("Simulation Finished. Results saved to mel_output_sim.txt");
        $stop;
    end

endmodule