// Copyright 2018 ETH Zurich and University of Bologna.
// Copyright and related rights are licensed under the Solderpad Hardware
// License, Version 0.51 (the "License"); you may not use this file except in
// compliance with the License.  You may obtain a copy of the License at
// http://solderpad.org/licenses/SHL-0.51. Unless required by applicable law
// or agreed to in writing, software, hardware and materials distributed under
// this License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR
// CONDITIONS OF ANY KIND, either express or implied. See the License for the
// specific language governing permissions and limitations under the License.

///////////////////////////////////////////////////////////////////////////////
//
// Description: APB plug for uDMA configuration interface
//
///////////////////////////////////////////////////////////////////////////////
//
// Authors    : Antonio Pullini (pullinia@iis.ee.ethz.ch)
//
///////////////////////////////////////////////////////////////////////////////



module udma_apb_if
#(
    parameter APB_ADDR_WIDTH = 12,
    parameter N_PERIPHS = 8
)
(
    input  logic    [APB_ADDR_WIDTH-1:0] PADDR,
    input  logic                  [31:0] PWDATA,
    input  logic                         PWRITE,
    input  logic                         PSEL,
    input  logic                         PENABLE,
// SOC_CHANGE BEGIN F035_B001 | source lines 34-34 | annotated lines 36-36 | base insertion anchor after line 33
// SOC_CHANGE NOTE F035_B001 | Reject misaligned or out-of-page APB requests and propagate peripheral errors.
    input  logic [N_PERIPHS-1:0]         periph_error_i,
// SOC_CHANGE END F035_B001 | annotated lines 36-36
    output logic                  [31:0] PRDATA,
    output logic                         PREADY,
    output logic                         PSLVERR,

    output logic                  [31:0] periph_data_o,
    output logic                   [4:0] periph_addr_o,
    input  logic  [N_PERIPHS-1:0] [31:0] periph_data_i,
    input  logic  [N_PERIPHS-1:0]        periph_ready_i,
    output logic  [N_PERIPHS-1:0]        periph_valid_o,
    output logic                         periph_rwn_o

);

    logic [4:0] s_periph_sel;
    logic       s_periph_valid;
// SOC_CHANGE BEGIN F035_B002 | source lines 50-73 | annotated lines 55-78 | base lines 49-67
// SOC_CHANGE NOTE F035_B002 | Reject misaligned or out-of-page APB requests and propagate peripheral errors.
    logic       s_address_valid;

    assign periph_addr_o  = PADDR[6:2];
    assign periph_rwn_o   = ~PWRITE;
    assign periph_data_o  = PWDATA;

    assign s_periph_sel   = PADDR[11:7];
    // Reject the second 4 KiB half and misalignment before low-bit slot decode.
    assign s_address_valid = ((APB_ADDR_WIDTH < 32) ? ((PADDR >> 12) == 0) :
                             ((PADDR >> 12) == (32'h1a102000 >> 12))) &&
                             (PADDR[1:0] == 2'b00) && (s_periph_sel < N_PERIPHS);
    assign s_periph_valid = PSEL & PENABLE & s_address_valid;

    always_comb begin : proc_PRDATA
        PRDATA = 'h0;
        PREADY = 1'b1;
        PSLVERR = PSEL & PENABLE & ~s_address_valid;
        for (int i=0;i<N_PERIPHS;i++)
        begin
            if (s_address_valid && (s_periph_sel == i))
            begin
                PRDATA = periph_data_i[i];
                PREADY = periph_ready_i[i];
                PSLVERR = PSEL & PENABLE & periph_error_i[i];
// SOC_CHANGE END F035_B002 | annotated lines 55-78
            end
        end
    end
    
    always_comb begin : proc_periph_valid
        periph_valid_o = 'h0;
        for(int i=0;i<N_PERIPHS;i++)
        begin
            if(s_periph_valid && (s_periph_sel == i))
// SOC_CHANGE BEGIN F035_B003 | source lines 83-88 | annotated lines 91-96 | base lines 77-83
// SOC_CHANGE NOTE F035_B003 | Reject misaligned or out-of-page APB requests and propagate peripheral errors.
                periph_valid_o[i] = periph_ready_i[i] & ~periph_error_i[i];
        end
    end


endmodule
// SOC_CHANGE END F035_B003 | annotated lines 91-96
