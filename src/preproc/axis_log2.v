`timescale 1ns / 1ps

module axis_log2 (
    input  wire        aclk,
    input  wire        aresetn,

    // ============================================
    // Slave Interface (输入: 梅尔能量值 32-bit Integer)
    // ============================================
    input  wire [31:0] s_axis_tdata,
    input  wire        s_axis_tvalid,
    input  wire        s_axis_tlast,
    output wire        s_axis_tready,

    // ============================================
    // Master Interface (输出: Log2结果 Q16.16 Fixed Point)
    // ============================================
    output reg  [31:0] m_axis_tdata,
    output reg         m_axis_tvalid,
    output reg         m_axis_tlast,
    input  wire        m_axis_tready
);

    // ==========================================================
    // 1. 流水线控制逻辑 (Pipeline Control)
    // ==========================================================
    // 只有当 (下游准备好接收) 或者 (输出寄存器为空/无效) 时，流水线才能向前移动
    // 否则流水线必须冻结 (Stall)
    wire pipe_ready;
    assign pipe_ready = m_axis_tready || !m_axis_tvalid;
    
    // 如果流水线冻结，我们也必须告诉上游暂停发送
    assign s_axis_tready = pipe_ready;

    // ==========================================================
    // 2. Stage 1: 寻找最高有效位 (CLZ / Find MSB)
    // ==========================================================
    reg [4:0]  s1_msb_idx;
    reg [31:0] s1_data;
    reg        s1_valid;
    reg        s1_last;
    
    // 计算 MSB 索引
    reg [4:0] msb_temp;

    always @(posedge aclk) begin
        if (!aresetn) begin
            s1_valid <= 0;
            s1_last  <= 0;
            s1_data  <= 0;
            s1_msb_idx <= 0;
        end else if (pipe_ready) begin
            // 只有 pipe_ready 时才更新数据
            s1_valid <= s_axis_tvalid;
            s1_last  <= s_axis_tlast;
            s1_data  <= s_axis_tdata;
            s1_msb_idx <= msb_temp;
        end
    end

    always @(*) begin
    // 组合逻辑找 MSB (Priority Encoder)
        if (s_axis_tdata[31]) msb_temp = 31;
        else if (s_axis_tdata[30]) msb_temp = 30;
        else if (s_axis_tdata[29]) msb_temp = 29;
        else if (s_axis_tdata[28]) msb_temp = 28;
        else if (s_axis_tdata[27]) msb_temp = 27;
        else if (s_axis_tdata[26]) msb_temp = 26;
        else if (s_axis_tdata[25]) msb_temp = 25;
        else if (s_axis_tdata[24]) msb_temp = 24;
        else if (s_axis_tdata[23]) msb_temp = 23;
        else if (s_axis_tdata[22]) msb_temp = 22;
        else if (s_axis_tdata[21]) msb_temp = 21;
        else if (s_axis_tdata[20]) msb_temp = 20;
        else if (s_axis_tdata[19]) msb_temp = 19;
        else if (s_axis_tdata[18]) msb_temp = 18;
        else if (s_axis_tdata[17]) msb_temp = 17;
        else if (s_axis_tdata[16]) msb_temp = 16;
        else if (s_axis_tdata[15]) msb_temp = 15;
        else if (s_axis_tdata[14]) msb_temp = 14;
        else if (s_axis_tdata[13]) msb_temp = 13;
        else if (s_axis_tdata[12]) msb_temp = 12;
        else if (s_axis_tdata[11]) msb_temp = 11;
        else if (s_axis_tdata[10]) msb_temp = 10;
        else if (s_axis_tdata[9])  msb_temp = 9;
        else if (s_axis_tdata[8])  msb_temp = 8;
        else if (s_axis_tdata[7])  msb_temp = 7;
        else if (s_axis_tdata[6])  msb_temp = 6;
        else if (s_axis_tdata[5])  msb_temp = 5;
        else if (s_axis_tdata[4])  msb_temp = 4;
        else if (s_axis_tdata[3])  msb_temp = 3;
        else if (s_axis_tdata[2])  msb_temp = 2;
        else if (s_axis_tdata[1])  msb_temp = 1;
        else msb_temp = 0;
    end
    // ==========================================================
    // 2. Stage 2: 归一化 & 准备查表地址
    // ==========================================================
    reg [4:0]  s2_lut_addr;
    reg [4:0]  s2_msb_idx;
    reg        s2_valid;
    reg        s2_last;
    
    // 归一化移位：把 s1_data 左移，使得 MSB 对齐到最高位 (Bit 31)
    wire [31:0] norm_data = s1_data << (31 - s1_msb_idx); 

    always @(posedge aclk) begin
        if (!aresetn) begin
            s2_valid <= 0;
            s2_last  <= 0;
            s2_lut_addr <= 0;
            s2_msb_idx <= 0;
        end else if (pipe_ready) begin
            s2_valid <= s1_valid;
            s2_last  <= s1_last;
            
            // 传递整数部分
            s2_msb_idx <= s1_msb_idx;
            
            // 提取小数部分索引: 取 MSB 后面的 5 位 (即 Bit [30:26])
            s2_lut_addr <= norm_data[30:26];
        end
    end

    // ==========================================================
    // 3. Stage 3: 查表 & 结果输出
    // ==========================================================
    // 32点 LUT: log2(1 + x/32) * 65536
    reg [15:0] fractional_part;

    always @(*) begin
        case (s2_lut_addr)
            5'd00: fractional_part = 16'd0;
            5'd01: fractional_part = 16'd2935;
            5'd02: fractional_part = 16'd5766;
            5'd03: fractional_part = 16'd8498;
            5'd04: fractional_part = 16'd11136;
            5'd05: fractional_part = 16'd13686;
            5'd06: fractional_part = 16'd16153;
            5'd07: fractional_part = 16'd18542;
            5'd08: fractional_part = 16'd20856;
            5'd09: fractional_part = 16'd23100;
            5'd10: fractional_part = 16'd25276;
            5'd11: fractional_part = 16'd27389;
            5'd12: fractional_part = 16'd29441;
            5'd13: fractional_part = 16'd31436;
            5'd14: fractional_part = 16'd33376;
            5'd15: fractional_part = 16'd35264;
            5'd16: fractional_part = 16'd37103;
            5'd17: fractional_part = 16'd38894;
            5'd18: fractional_part = 16'd40640;
            5'd19: fractional_part = 16'd42342;
            5'd20: fractional_part = 16'd44003;
            5'd21: fractional_part = 16'd45624;
            5'd22: fractional_part = 16'd47207;
            5'd23: fractional_part = 16'd48753;
            5'd24: fractional_part = 16'd50264;
            5'd25: fractional_part = 16'd51740;
            5'd26: fractional_part = 16'd53184;
            5'd27: fractional_part = 16'd54596;
            5'd28: fractional_part = 16'd55977;
            5'd29: fractional_part = 16'd57329;
            5'd30: fractional_part = 16'd58652;
            5'd31: fractional_part = 16'd59948;
            default: fractional_part = 16'd0;
        endcase
    end

    always @(posedge aclk) begin
        if (!aresetn) begin
            m_axis_tvalid <= 0;
            m_axis_tlast  <= 0;
            m_axis_tdata  <= 0;
        end else if (pipe_ready) begin
            m_axis_tvalid <= s2_valid;
            m_axis_tlast  <= s2_last;
            
            // 拼接结果: {整数部分(16bit), 小数部分(16bit)}
            // 整数部分 = s2_msb_idx
            // 小数部分 = fractional_part
            if (s2_valid) begin
                m_axis_tdata <= {11'd0, s2_msb_idx, fractional_part};
            end else begin
                m_axis_tdata <= 0; // 优化：无效时置零
            end
        end
    end

endmodule