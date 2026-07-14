`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Modified for Zero Padding (32 cycles) after original TLAST
//////////////////////////////////////////////////////////////////////////////////

module hamming_window_top(
    input wire clk_in,
    input wire rstn_in,
    //axis slave hamming window interface
    input wire [15 : 0] slave_hamming_axis_tdata_in,
    input wire slave_hamming_axis_tlast_in,
    input wire slave_hamming_axis_tvalid_in,
    output wire slave_hamming_axis_tready_out,
    //axis master hamming window interface
    output wire [31 : 0] master_hamming_axis_tdata_out,
    output wire master_hamming_axis_tlast_out,
    output wire master_hamming_axis_tvalid_out,
    input wire master_hamming_axis_tready_in
    );

    reg [8:0] addr_rom;
    wire [15:0] data_rom;
    wire [31:0] mutiply_data_out;
    reg  mutiply_data_out_valid1;
    reg  mutiply_data_out_valid2;
    reg  mutiply_data_out_valid3;

    reg  multiply_last1;
    reg  multiply_last2;
    reg  multiply_last3;

    // reg  multiply_CE1;
    // reg  multiply_CE2;
    // reg  multiply_CE3;

    // =========================================================================
    // 新增逻辑：补零计数器和状态标志
    // =========================================================================
    reg [4:0] pad_cnt;      // 计数 0~31
    reg padding_active;     // 补零状态标志
    
    // ROM 实例化
    hamming_window_rom hamming_window_rom_inst (
      .a(addr_rom),      // input wire [8 : 0] a
      .spo(data_rom)     // output wire [15 : 0] spo
    );

    // 地址控制逻辑
    // 注意：当处于补零状态(padding_active)时，我们实际上已经处理完了一帧数据，
    // 此时应当阻止地址逻辑被误触发，虽然通过 ready 信号控制了输入，但逻辑上保持清晰更好。
    always @(posedge clk_in) begin
        if(!rstn_in) begin
            addr_rom <= 9'd0;
        end
        else if(slave_hamming_axis_tlast_in && slave_hamming_axis_tvalid_in && slave_hamming_axis_tready_out) begin
            addr_rom <= 9'd0;
        end
        else if(slave_hamming_axis_tvalid_in && slave_hamming_axis_tready_out) begin
            addr_rom <= addr_rom + 1'b1;
        end
    end

    // 乘法器流水线
    mutiply_hamming_window mutiply_hamming_window_inst (
      .CLK(clk_in),  
      .A(slave_hamming_axis_tdata_in),      
      .B(data_rom),      
      .CE(slave_hamming_axis_tvalid_in|mutiply_data_out_valid1|mutiply_data_out_valid2|mutiply_data_out_valid3),    
      .P(mutiply_data_out)      
    );

    // 流水线 Valid 信号打拍
    always @(posedge clk_in) begin
        if(!rstn_in) begin
            mutiply_data_out_valid1 <= 1'b0;
            mutiply_data_out_valid2 <= 1'b0;
            mutiply_data_out_valid3 <= 1'b0;
        end
        else begin
            // 建议：此处加上 Ready 信号的门控，防止下游阻塞时数据丢失，
            // 但为了保持与原代码逻辑一致性，这里保留原样，仅做功能添加。
            mutiply_data_out_valid1 <= slave_hamming_axis_tvalid_in;
            mutiply_data_out_valid2 <= mutiply_data_out_valid1;
            mutiply_data_out_valid3 <= mutiply_data_out_valid2;
        end
    end

    // 流水线 Last 信号打拍
    always @(posedge clk_in) begin
        if(!rstn_in) begin
            multiply_last1 <= 1'b0;
            multiply_last2 <= 1'b0;
            multiply_last3 <= 1'b0;
        end
        else begin
            multiply_last1 <= slave_hamming_axis_tlast_in;
            multiply_last2 <= multiply_last1;
            multiply_last3 <= multiply_last2;
        end
    end

    // CE 信号打拍
    // always @(posedge clk_in) begin
    //     if(!rstn_in) begin
    //         multiply_CE1 <= 1'b0;
    //         multiply_CE2 <= 1'b0;
    //         multiply_CE3 <= 1'b0;
    //     end
    //     else begin
    //         multiply_CE1 <= slave_hamming_axis_tvalid_in;
    //         multiply_CE2 <= multiply_CE1;
    //         multiply_CE3 <= multiply_CE2;
    //     end
    // end

    // =========================================================================
    // 核心修改：补零状态机逻辑
    // =========================================================================
    always @(posedge clk_in) begin
        if(!rstn_in) begin
            padding_active <= 1'b0;
            pad_cnt <= 5'd0;
        end
        else begin
            // 如果下游 master_ready 为高（可以接收数据），我们才更新状态
            if(master_hamming_axis_tready_in) begin
                if(padding_active) begin
                    // 正在补零状态
                    if(pad_cnt == 5'd31) begin
                        padding_active <= 1'b0; // 补满32个后，退出状态
                        pad_cnt <= 5'd0;
                    end
                    else begin
                        pad_cnt <= pad_cnt + 1'b1;
                    end
                end
                else begin
                    // 正常状态：检测到原本的 TLAST (multiply_last3) 且当前数据有效
                    // 进入补零状态
                    if(multiply_last3 && mutiply_data_out_valid3) begin
                        padding_active <= 1'b1;
                        pad_cnt <= 5'd0;
                    end
                end
            end
        end
    end

    // =========================================================================
    // 输出逻辑修改
    // =========================================================================
    
    // Ready 信号：当正在补零时，我们不能接收上游的新数据，所以拉低 Slave Ready
    assign slave_hamming_axis_tready_out = master_hamming_axis_tready_in && !padding_active;

    // Data 输出：如果处于补零状态，强制输出 0；否则输出乘法器结果
    assign master_hamming_axis_tdata_out = padding_active ? 32'd0 : mutiply_data_out;

    // Valid 输出：如果处于补零状态，强制 Valid 为 1；否则使用流水线 Valid
    assign master_hamming_axis_tvalid_out = padding_active ? 1'b1 : mutiply_data_out_valid3;

    // Last 输出：原本的 Last (multiply_last3) 被屏蔽，
    // 只有在补零计数值达到 31 (即第32个零) 时，才拉高真正的 Last
    assign master_hamming_axis_tlast_out = (padding_active && (pad_cnt == 5'd31));

endmodule