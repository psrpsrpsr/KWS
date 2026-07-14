module reflect_paddding( 
    // system signals
    input              clk_in,
    input              rst_n_in,
    
    // AXI Stream slave (Input 16000 points)
    input              s_axis_tvalid,
    input  [15:0]      s_axis_tdata,
    input              s_axis_tlast,
    output reg         s_axis_tready,
    
    // AXI Stream master (Output Frames of 480 points)
    output reg         m_axis_tvalid,
    input              m_axis_tready,
    output wire        m_axis_tlast,
    output wire [15:0] m_axis_tdata
);

    // ============================================================
    // 参数定义
    // ============================================================
    // 存储相关
    localparam INPUT_LEN    = 16000;
    localparam PAD_LEN      = 256;
    localparam TOTAL_LEN    = 16512;
    localparam START_OFFSET = 256;

    // 输出分帧相关
    localparam FRAME_LEN    = 480; // 每次输出的点数
    localparam HOP_LEN      = 160; // 每次地址增加的步长

    // 状态机定义
    localparam S_IDLE       = 3'd0;
    localparam S_RX_STORE   = 3'd1; // Port A: 接收数据
    localparam S_PAD_FRONT  = 3'd2; // Port A: 头部填充
    localparam S_PAD_BACK   = 3'd3; // Port A: 尾部填充
    localparam S_TX_WINDOW  = 3'd4; // Port B: 滑窗输出

    reg [2:0]  state, next_state;

    // ============================================================
    // 内部信号
    // ============================================================
    
    // 通用计数器 (用于 RX 和 Padding)
    reg [14:0] cnt; 
    
    // RAM Port A 信号 (用于写入和修改)
    reg [14:0] addra;
    reg [15:0] dina;
    reg        wea;
    wire [15:0] douta; // 这里的douta用于Padding时的读取
    
    // RAM Port B 信号 (用于最终输出)
    reg [14:0] addrb;
    wire [15:0] doutb;
    // Port B 总是读，所以 web = 0, dinb = 0
    
    // Padding 过程中的临时状态 (读-改-写)
    reg        pad_state;    // 0: Read, 1: Write
    
    // 输出控制信号
    reg [14:0] base_addr;    // 当前窗口的起始地址
    reg [8:0]  window_cnt;   // 当前窗口内输出的计数 (0-479)
    reg        tx_active;    // 标识当前周期正在发起读操作

    reg  [1:0]pad_wait_cnt;
    reg [8:0] window_cnt_d1;
    reg [8:0] window_cnt_d2;
    reg tx_active_d1;
    // ============================================================
    // 主状态机逻辑
    // ============================================================
    always @(posedge clk_in or negedge rst_n_in) begin
        if (!rst_n_in) 
            state <= S_IDLE;
        else 
            state <= next_state;
    end

    always @(*) begin
        next_state = state;
        case (state)
            S_IDLE: begin
                if (s_axis_tvalid) next_state = S_RX_STORE;
            end
            
            S_RX_STORE: begin
                // 存满16000个点
                if ((s_axis_tvalid && s_axis_tready && cnt == INPUT_LEN - 1) || (s_axis_tvalid && s_axis_tready && s_axis_tlast))
                    next_state = S_PAD_FRONT;
            end
            
            S_PAD_FRONT: begin
                // 头部填充完成
                if (pad_state == 1'b1 && cnt == PAD_LEN - 1)
                    next_state = S_PAD_BACK;
            end
            
            S_PAD_BACK: begin
                // 尾部填充完成，进入发送状态
                if (pad_state == 1'b1 && cnt == PAD_LEN - 1)
                    next_state = S_TX_WINDOW;
            end
            
            S_TX_WINDOW: begin
                // 发送逻辑判定
                // 当一帧(480)发完，且 下一帧的结束位置超过了总长度，则结束
                if (m_axis_tvalid && m_axis_tready && window_cnt_d2 == FRAME_LEN - 1) begin
                    if (base_addr == 15'd16160)//the last frame ends at 16159
                        next_state = S_IDLE;
                    // 否则保持在 S_TX_WINDOW，逻辑中会更新 base_addr
                end
            end
            
            default: next_state = S_IDLE;
        endcase
    end

    // ============================================================
    // 1. 数据接收与 Padding (操作 Port A)
    // ============================================================
    always @(posedge clk_in or negedge rst_n_in) begin
        if (!rst_n_in) begin
            cnt           <= 15'd0;
            pad_state     <= 1'b0;
            s_axis_tready <= 1'b0;
            wea           <= 1'b0;
            addra         <= 15'd0;
            dina          <= 16'd0;
            pad_wait_cnt  <= 2'd0;
        end else begin
            // 默认拉低写使能
            wea <= 1'b0; 

            case (state)
                S_IDLE: begin
                    pad_state <= 1'b0;
                    s_axis_tready <= 1'b1; 
                    if (s_axis_tvalid) begin
                        cnt <= 15'd1;
                        wea   <= 1'b1;
                        dina  <= s_axis_tdata;
                        addra <= 15'd256;
                    end
                    else begin 
                         cnt <= 15'd0;
                    end
                end

                // --- 接收 16000点 ---
                S_RX_STORE: begin
                    s_axis_tready <= 1'b1;
                    if (s_axis_tvalid) begin
                        wea   <= 1'b1;
                        addra <= START_OFFSET + cnt; // 256 + cnt
                        dina  <= s_axis_tdata;
                        
                        if (cnt == INPUT_LEN - 1 || s_axis_tlast) begin
                            cnt           <= 15'd0;
                            s_axis_tready <= 1'b0;
                        end else begin
                            cnt <= cnt + 1'b1;
                        end
                    end
                end

                // --- 头部 Padding (Read Port A -> Write Port A) ---
                // 读取 a512-a257, 写入 a0-a255
                S_PAD_FRONT: begin
                    if (pad_state == 1'b0) begin
                        // 阶段 0: 发起读请求
                        addra <= 15'd512 - cnt;
                        wea   <= 1'b0;
                        if (pad_wait_cnt == 2'd2) begin // 等待 2 拍延迟
                            pad_state    <= 1'b1;
                            pad_wait_cnt <= 2'd0;
                        end else begin
                            pad_wait_cnt <= pad_wait_cnt + 1'b1;
                        end
                    end else begin
                        // 阶段 1: 写入数据
                        // 此时 douta 已经是 2 拍前 addra 的结果
                        wea   <= 1'b1;
                        addra <= cnt; 
                        dina  <= douta;
                        
                        pad_state <= 1'b0; // 回到读阶段
                        if (cnt == PAD_LEN - 1) 
                            cnt <= 15'd0; // 准备进入下一状态
                        else 
                            cnt <= cnt + 1'b1;
                    end
                end

                // --- 修正后的尾部填充 ---
                S_PAD_BACK: begin
                    if (pad_state == 1'b0) begin
                        // 阶段 0: 发起读请求
                        addra <= 15'd16254 - cnt;
                        wea   <= 1'b0;
                        if (pad_wait_cnt == 2'd2) begin
                            pad_state    <= 1'b1;
                            pad_wait_cnt <= 2'd0;
                        end else begin
                            pad_wait_cnt <= pad_wait_cnt + 1'b1;
                        end
                    end else begin
                        // 阶段 1: 写入数据
                        wea   <= 1'b1;
                        addra <= 15'd16256 + cnt;
                        dina  <= douta;
                        
                        pad_state <= 1'b0;
                        if (cnt == PAD_LEN - 1)
                            cnt <= 15'd0;
                        else
                            cnt <= cnt + 1'b1;
                    end
                end
                
                default: begin
                    wea <= 1'b0;
                end
            endcase
        end
    end

    // ============================================================
    // 2. 滑窗输出逻辑 (操作 Port B)
    // ============================================================
    
    // 控制读地址 (addrb) 和 窗口状态
    always @(posedge clk_in or negedge rst_n_in) begin
        if (!rst_n_in) begin
            base_addr     <= 15'd0;
            window_cnt    <= 9'd0;
            addrb         <= 15'd0;
            tx_active     <= 1'b0;
        end else begin
            if (state == S_IDLE) begin
                base_addr  <= 15'd0;
                window_cnt <= 9'd0;
                tx_active  <= 1'b0;
            end
            else if (state == S_TX_WINDOW) begin
                // 只有当下游 ready 时，我们才移动地址指针
                if (m_axis_tready) begin
                    // 只要还在当前窗口内
                    if (base_addr < 15'd16160) begin
                        addrb     <= base_addr + window_cnt;
                        tx_active <= 1'b1; // 标记该周期发起了有效读
                        
                        // 计数器逻辑
                        if (window_cnt == FRAME_LEN - 1) begin
                            // 本帧结束，准备下一帧
                            window_cnt <= 9'd0;
                            // 只有当还有足够的点数时，才更新base_addr进入下一轮循环
                            // 状态机通过 next_state 判断是否跳转 IDLE
                            base_addr  <= base_addr + HOP_LEN; 
                        end else begin
                            window_cnt <= window_cnt + 1'b1;
                        end
                    end else begin
                        // end frame
                        tx_active <= 1'b0;
                    end
                end else begin
                    // 如果 Slave 不 Ready，保持地址不变，暂停 active
                    // 注意：Block RAM 读出的数据会保持在 doutb 只要地址不变
                end
            end else begin
                tx_active <= 1'b0;
            end
        end
    end

    // ============================================================
    // 3. 输出信号对齐 (处理 RAM Latency)
    // ============================================================
    
    //tx_active_d1 信号用于生成 m_axis_tvalid
    always @(posedge clk_in or negedge rst_n_in) begin
      if (!rst_n_in) begin
          tx_active_d1 <= 1'b0;
      end else begin
          tx_active_d1 <= tx_active;
      end
    end

    always @(posedge clk_in or negedge rst_n_in) begin
        if (!rst_n_in) begin
            m_axis_tvalid <= 1'b0;
        end else begin
            if (m_axis_tready) begin
                // 如果下游准备好了，valid 信号跟随上一拍的读请求状态
                m_axis_tvalid <= tx_active_d1;
            end 
            // 如果 !m_axis_tready，我们需要保持 m_axis_tvalid 不变 (Hold)
            // 此时 RAM output (doutb) 也会因为 addrb 不变而保持不变，符合 AXI 协议
        end
    end

    // 数据直接连接
    assign m_axis_tdata = doutb;

    // 生成 tlast
    // tlast 需要和 tdata 同步。tdata 对应的是 tx_active 延后一拍的请求。
    // 所以我们需要判断：当前输出的数据是不是该帧的第480个点。
    // 我们需要一个延迟一拍的 window_cnt 或者是基于当前 window_cnt 的预判
    

    always @(posedge clk_in or negedge rst_n_in) begin
      if (!rst_n_in) begin
        window_cnt_d1 <= 9'd0;
        window_cnt_d2 <= 9'd0;
      end else begin
        if (m_axis_tready) begin
            window_cnt_d1 <= window_cnt;
            window_cnt_d2 <= window_cnt_d1;
        end
      end 
    end
    
    
    reg last_flag;
    always @(posedge clk_in or negedge rst_n_in) begin
        if (!rst_n_in) begin
          last_flag <= 1'b0;
        end
        else if (m_axis_tready && state == S_TX_WINDOW) begin
            // 如果正在读第 480 个点 (index 479)
            if (window_cnt_d2 == FRAME_LEN - 1) 
                last_flag <= 1'b1;
            else 
                last_flag <= 1'b0;
        end
    end
    
    // tlast 仅在 valid 有效时才有意义
    assign m_axis_tlast = m_axis_tvalid && last_flag;


    // ============================================================
    // RAM 实例化 (True Dual Port)
    // ============================================================
    audio_data_ram_16512_16bit audio_data_ram_16512_16bit_inst (
        // Port A: Write & Padding Read
        .clka(clk_in),     
        .ena(1'b1),        
        .wea(wea),         
        .addra(addra),     
        .dina(dina),       
        .douta(douta),     
        
        // Port B: Output Read Only
        .clkb(clk_in),     
        .enb(m_axis_tready),      
        .web(1'b0),      // Port B 始终不写
        .addrb(addrb),   
        .dinb(16'd0),    
        .doutb(doutb)    
    );

endmodule