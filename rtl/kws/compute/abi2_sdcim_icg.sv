`timescale 1ns/1ps

// Standard-cell Integrated Clock Gating (ICG) leaf wrapper for SA-SDCIM.
// For ASIC synthesis (Synopsys DC / Cadence Genus), replace or map this cell
// directly to the target foundry ICG standard cell (e.g., CKLNQD / ICG).
// For FPGA synthesis, USE_LATCH_SCM defaults to 0 (DFF-SCM) so this module
// is not instantiated on FPGA targets.
module abi2_sdcim_icg (
  input  logic clk_i,
  input  logic en_i,
  input  logic test_en_i,
  output logic clk_o
);
  logic en_latched_q;

  // Latch enable during clock-low phase to guarantee glitch-free gated clock.
  always_latch begin
    if (!clk_i) begin
      en_latched_q = en_i | test_en_i;
    end
  end

  assign clk_o = clk_i & en_latched_q;
endmodule
