`timescale 1ns / 1ps

module tb_axis_log2();

    // ==========================================================
    // 1. 信号声明
    // ==========================================================
    reg aclk;
    reg aresetn;

    // Slave Interface (Input)
    reg  [31:0] s_axis_tdata;
    reg         s_axis_tvalid;
    reg         s_axis_tlast;
    wire        s_axis_tready;

    // Master Interface (Output)
    wire [31:0] m_axis_tdata;
    wire        m_axis_tvalid;
    wire        m_axis_tlast;
    reg         m_axis_tready;

    // 仿真辅助变量
    integer i;
    real real_output; // 用于将 Q16.16 转换为浮点数显示

    // ==========================================================
    // 2. 时钟与复位生成
    // ==========================================================
    initial begin
        aclk = 0;
        forever #5 aclk = ~aclk; // 100MHz Clock
    end

    initial begin
        aresetn = 0;
        #100;
        aresetn = 1;
    end

    // ==========================================================
    // 3. DUT (Device Under Test) 实例化
    // ==========================================================
    axis_log2 u_dut (
        .aclk          (aclk),
        .aresetn       (aresetn),
        
        .s_axis_tdata  (s_axis_tdata),
        .s_axis_tvalid (s_axis_tvalid),
        .s_axis_tlast  (s_axis_tlast),
        .s_axis_tready (s_axis_tready),
        
        .m_axis_tdata  (m_axis_tdata),
        .m_axis_tvalid (m_axis_tvalid),
        .m_axis_tlast  (m_axis_tlast),
        .m_axis_tready (m_axis_tready)
    );

    // ==========================================================
    // 4. 下游反压模拟 (Backpressure Generator)
    // ==========================================================
    // 模拟下游时不时忙碌的情况，测试流水线暂停功能
    initial begin
        m_axis_tready = 1;
        forever begin
            @(posedge aclk);
            // 80% 的概率 Ready，20% 的概率 Not Ready (模拟阻塞)
            // 你可以改为 m_axis_tready = 1 来测试全速模式
            m_axis_tready <= ($random % 100) < 80; 
        end
    end

    // ==========================================================
    // 5. 输出监测 (Monitor)
    // ==========================================================
    always @(posedge aclk) begin
        if (m_axis_tvalid && m_axis_tready) begin
            // 将 Q16.16 转换为实数：整数部分 + (小数部分 / 65536.0)
            real_output = m_axis_tdata[31:16] + (m_axis_tdata[15:0] / 65536.0);
            
            $display("Time %t | Output: Fixed=0x%h | Float=%f | TLAST=%b", 
                     $time, m_axis_tdata, real_output, m_axis_tlast);
            
            if (m_axis_tlast) begin
                $display("--- Packet End Detected ---");
            end
        end
    end

    // ==========================================================
    // 6. 激励生成任务 (Stimulus Task)
    // ==========================================================
    task send_data(input [31:0] data, input is_last);
        begin
            s_axis_tvalid = 1;
            s_axis_tdata  = data;
            s_axis_tlast  = is_last;
            
            // 握手逻辑：只有当 s_axis_tready 为高时，数据才算发出去
            do begin
                @(posedge aclk); // 等待时钟沿
            end while (s_axis_tready == 0); // 如果模块忙，就一直等
            
            // 握手成功，撤销数据 (或者由下一次调用覆盖)
            #1; // 用于波形显示的延迟
            s_axis_tvalid = 0;
            s_axis_tlast  = 0;
        end
    endtask

    // ==========================================================
    // 7. 主测试流程
    // ==========================================================
    initial begin
        // 初始化
        s_axis_tvalid = 0;
        s_axis_tdata  = 0;
        s_axis_tlast  = 0;

        // 等待复位释放
        wait(aresetn == 1);
        @(posedge aclk);
        #20;

        $display("==================================================");
        $display("TEST 1: Powers of 2 (Should have .0 fractional part)");
        $display("==================================================");
        // 测试 2^0 到 2^31
        // 预期输出：0.0, 1.0, 2.0 ... 31.0
        for (i = 0; i < 16; i = i + 1) begin
            send_data(32'd1 << i, 0); // 发送 1, 2, 4, 8...
        end
        // 稍作停顿
        #100;

        $display("\n==================================================");
        $display("TEST 2: Arbitrary Values (Check Approximation)");
        $display("==================================================");
        // 测试一些非 2 的幂次
        // Log2(3) approx 1.58496 -> Q16.16: 1.0 + 0.5849*65536 = 1 + 38332 = 0x000195BC (左右)
        send_data(32'd3, 0);
        
        // Log2(10) approx 3.3219
        send_data(32'd10, 0);
        
        // Log2(100) approx 6.6438
        send_data(32'd100, 0);
        
        // Log2(1000) approx 9.9657
        send_data(32'd1000, 1); // 标记为 LAST

        #200;

        $display("\n==================================================");
        $display("TEST 3: Continuous Stream with Backpressure");
        $display("==================================================");
        // 连续发送 20 个数据，模拟一帧数据
        // 由于我们在上方开启了随机 m_axis_tready 反压
        // 请观察 s_axis_tready 是否会变低，以及数据是否不丢失
        for (i = 1000; i < 1020; i = i + 1) begin
            // 构造数据发送，最后一包发 TLAST
            send_data(i, (i == 1019));
        end

        // 等待所有数据流出
        #500;
        $display("\nSimulation Finished.");
        $stop;
    end

endmodule