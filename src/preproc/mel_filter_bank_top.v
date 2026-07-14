`timescale 1ns / 1ps

module mel_filter_bank_top(
    input wire clk,
    input wire rst_n,

    // ============================================
    // 输入接口
    // ============================================
    input wire [31:0] s_axis_power_tdata,
    input wire        s_axis_power_tvalid,
    input wire        s_axis_power_tlast,
    output wire       s_axis_power_tready,

    // ============================================
    // 输出接口
    // ============================================
    output reg [31:0] m_axis_mel_tdata,
    output reg [5:0]  m_axis_mel_tid,      // 0~39
    output reg        m_axis_mel_tvalid,
    output reg        m_axis_mel_tlast,
    input wire        m_axis_mel_tready
);

    // ==========================================================
    // 1. 信号定义与流水线寄存器
    // ==========================================================
    
    // --- Stage 0: Input & Address Generation ---
    reg [8:0]  input_cnt;
    wire [8:0] rom_addr;
    
    // --- Stage 1: ROM Output / Mult Input Alignment ---
    // ROM Latency = 1, 所以我们需要将输入数据打 1 拍
    reg [31:0] power_data_d1;
    wire [33:0] rom_data; 
    
    // --- Control Signal Pipeline (Total Depth = 1 + 4 = 5) ---
    // Valid/Last 信号需要从 Stage 0 传递到 Stage 5 (Accumulate Stage)
    reg [4:0]  valid_pipe; // shift reg
    reg [4:0]  last_pipe;  // shift reg
    
    // --- Flag Pipeline (Depth = 4) ---
    // Done 标志位从 ROM (Stage 1) 出来，需要经过 4 拍到达 Stage 5
    reg [3:0]  even_done_pipe;
    reg [3:0]  odd_done_pipe;

    // --- Multiplier Outputs ---
    wire [47:0] mult_res_even;
    wire [47:0] mult_res_odd;
    
    // --- Accumulators ---
    reg [47:0] acc_even;
    reg [47:0] acc_odd;
    reg [5:0]  filter_id_even;
    reg [5:0]  filter_id_odd;

    // ==========================================================
    // 2. ROM 实例化 (Latency = 1)
    // ==========================================================
    // 假设 input_cnt 在 T0 变化，rom_data 在 T1 有效
    assign rom_addr = input_cnt;
    
    mel_rom u_coeff_rom (
        .a(rom_addr),      // input wire [8 : 0] a
        .clk(clk),         // input wire clk
        .qspo(rom_data)    // output wire [33 : 0] qspo
    );

    // ==========================================================
    // 3. 流水线打拍逻辑 (The Pipeline)
    // ==========================================================
    always @(posedge clk) begin
        if (!rst_n) begin
            input_cnt <= 0;
            power_data_d1 <= 0;
            valid_pipe <= 0;
            last_pipe <= 0;
            even_done_pipe <= 0;
            odd_done_pipe <= 0;
        end else begin
            // --- Stage 0: Input Count ---
            if (s_axis_power_tvalid) begin
                if (s_axis_power_tlast)
                    input_cnt <= 0;
                else
                    input_cnt <= input_cnt + 1;
            end

            // --- Stage 1: Data Alignment for ROM Latency=1 ---
            power_data_d1 <= s_axis_power_tdata;

            // --- Control Pipeline (Valid & Last) ---
            // valid_pipe[0] 对应 power_data_d1 时刻 (Stage 1)
            // valid_pipe[4] 对应 mult_result 时刻 (Stage 5)
            valid_pipe <= {valid_pipe[3:0], s_axis_power_tvalid};
            last_pipe  <= {last_pipe[3:0], s_axis_power_tlast};

            // --- Flag Pipeline (Match Mult Latency=4) ---
            // rom_data 在 Stage 1 有效，此时送入乘法器
            // 结果在 Stage 5 有效，中间隔了 4 拍
            // rom_data[32] is Even_Done, [33] is Odd_Done
            if (valid_pipe[0]) begin
                even_done_pipe <= {even_done_pipe[2:0], rom_data[32]};
                odd_done_pipe  <= {odd_done_pipe[2:0],  rom_data[33]};
            end else begin
                // 如果当前数据无效，Bubble 传递 0，防止误触发 Done
                even_done_pipe <= {even_done_pipe[2:0], 1'b0};
                odd_done_pipe  <= {odd_done_pipe[2:0],  1'b0};
            end
        end
    end

    assign s_axis_power_tready = 1'b1;

    // ==========================================================
    // 4. 乘法器实例化 (Latency = 4)
    // ==========================================================
    // 输入: Stage 1 (power_data_d1, rom_data)
    // 输出: Stage 5 (mult_res_even/odd)
    
    wire [15:0] coeff_even = rom_data[15:0];
    wire [15:0] coeff_odd  = rom_data[31:16];

    mult_gen_0 u_mult_gen_pipeline4_even (
        .CLK(clk),            
        .A(power_data_d1),    // Modified: Use d1 for Latency 1 alignment
        .B(coeff_even),       
        .P(mult_res_even)     
    );

    mult_gen_0 u_mult_gen_pipeline4_odd (
        .CLK(clk),            
        .A(power_data_d1),    // Modified: Use d1 for Latency 1 alignment
        .B(coeff_odd),        
        .P(mult_res_odd)      
    );

    // ==========================================================
    // 5. 累加与输出 (Stage 5: Accumulation)
    // ==========================================================
    
    // 提取流水线末端的控制信号
    wire curr_valid     = valid_pipe[4];
    wire curr_last      = last_pipe[4];
    wire curr_even_done = even_done_pipe[3];
    wire curr_odd_done  = odd_done_pipe[3];

    always @(posedge clk) begin
        if (!rst_n) begin
            acc_even <= 0;
            acc_odd  <= 0;
            filter_id_even <= 0;
            filter_id_odd  <= 1;
            m_axis_mel_tvalid <= 0;
            m_axis_mel_tdata  <= 0;
            m_axis_mel_tid    <= 0;
            m_axis_mel_tlast  <= 0;
        end else begin
            // 默认输出拉低
            m_axis_mel_tvalid <= 0;
            m_axis_mel_tlast  <= 0;

            // 只有当流水线出来的 Valid 为高时才处理
            if (curr_valid) begin
                
                // ------------------------------------------------
                // 偶数通道处理
                // ------------------------------------------------
                if (curr_even_done) begin
                    // 1. 触发输出 (当前累加值 + 乘法器输出)
                    m_axis_mel_tvalid <= 1;
                    m_axis_mel_tdata  <= (acc_even + mult_res_even) >> 15;
                    m_axis_mel_tid    <= filter_id_even;
                    
                    // 2. 清零累加器，ID + 2
                    acc_even <= 0;
                    filter_id_even <= filter_id_even + 2;
                end else begin
                    // 普通累加
                    acc_even <= acc_even + mult_res_even;
                end

                // ------------------------------------------------
                // 奇数通道处理
                // ------------------------------------------------
                // 理论上 Mel 滤波器不会同时 Done (因为中心频率错开)
                // 如果真同时 Done，这里 Odd 会覆盖 Even 的输出（硬件冲突）
                // 实际上根据三角窗特性，f_end_even != f_end_odd，故无需复杂仲裁
                if (curr_odd_done) begin
                    m_axis_mel_tvalid <= 1;
                    m_axis_mel_tdata  <= (acc_odd + mult_res_odd) >> 15;
                    m_axis_mel_tid    <= filter_id_odd;
                    
                    // 检查是否是最后一帧 (ID 39)
                    if (filter_id_odd == 39)
                        m_axis_mel_tlast <= 1;

                    // 清零累加器，ID + 2
                    acc_odd <= 0;
                    filter_id_odd <= filter_id_odd + 2;
                end else begin
                    acc_odd <= acc_odd + mult_res_odd;
                end
            end
            
            // ------------------------------------------------
            // 帧结束复位逻辑
            // ------------------------------------------------
            // 当一帧的最后一个点流出流水线时，复位内部状态，准备下一帧
            if (curr_last) begin
                filter_id_even <= 0;
                filter_id_odd  <= 1;
                acc_even <= 0;
                acc_odd  <= 0;
            end
        end
    end

endmodule