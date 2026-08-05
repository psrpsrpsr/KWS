`ifndef NPU_SMOKE_PARAMS_SVH
`define NPU_SMOKE_PARAMS_SVH
localparam logic [63:0] SMOKE_INPUT_ADDR = 64'h0000000000001040;
localparam logic [63:0] SMOKE_WEIGHT_ADDR = 64'h0000000000002004;
localparam logic [63:0] SMOKE_OUTPUT_ADDR = 64'h0000000000003000;
localparam logic [15:0] SMOKE_ELEMENT_COUNT = 16'd7;
localparam logic signed [15:0] SMOKE_QUANT_MULTIPLIER = 16'sd1;
localparam logic [4:0] SMOKE_QUANT_SHIFT = 5'd4;
localparam logic signed [7:0] SMOKE_ZERO_POINT = -8'sd7;
localparam logic [1:0] SMOKE_OPCODE = 2'd1;
localparam logic [7:0] SMOKE_TAG = 8'h01;
localparam logic signed [23:0] SMOKE_EXPECTED_ACCUM = 24'sd1792;
localparam logic signed [7:0] SMOKE_EXPECTED_OUTPUT = 8'sd105;
localparam logic [31:0] SMOKE_PARAMS_WORD = 32'h0101f904;
`endif
