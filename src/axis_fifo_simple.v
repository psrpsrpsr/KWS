`timescale 1ns / 1ps
// ============================================================================
// axis_fifo_simple.v
// Simple AXI-Stream FIFO using register array. Parameterized depth.
// Used to decouple avg_pool output from dw1d input in bcresblock_engine
// to prevent deadlock when residual_add_relu's f1 port is not ready.
// ============================================================================

module axis_fifo_simple #(
    parameter DEPTH    = 1024,
    parameter DATA_W   = 25       // 24-bit data + 1-bit tlast
)(
    input  wire                aclk,
    input  wire                aresetn,

    input  wire [DATA_W-2:0]  s_tdata,
    input  wire                s_tvalid,
    input  wire                s_tlast,
    output wire                s_tready,

    output wire [DATA_W-2:0]  m_tdata,
    output wire                m_tvalid,
    output wire                m_tlast,
    input  wire                m_tready
);

    localparam ADDR_W = $clog2(DEPTH);

    reg [DATA_W-1:0] mem [0:DEPTH-1];
    reg [ADDR_W:0] wr_ptr, rd_ptr;  // extra bit for full/empty

    wire [ADDR_W:0] count = wr_ptr - rd_ptr;
    wire full  = (count == DEPTH);
    wire empty = (count == 0);

    assign s_tready = !full;
    assign m_tvalid = !empty;
    assign {m_tlast, m_tdata} = mem[rd_ptr[ADDR_W-1:0]];

    always @(posedge aclk or negedge aresetn) begin
        if (!aresetn) begin
            wr_ptr <= 0;
            rd_ptr <= 0;
        end else begin
            if (s_tvalid && s_tready) begin
                mem[wr_ptr[ADDR_W-1:0]] <= {s_tlast, s_tdata};
                wr_ptr <= wr_ptr + 1;
            end
            if (m_tvalid && m_tready) begin
                rd_ptr <= rd_ptr + 1;
            end
        end
    end

endmodule
