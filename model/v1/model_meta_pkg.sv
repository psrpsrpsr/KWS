`timescale 1ns/1ps

// Build-safe production placeholder.  MODEL_IMAGE_VALID remains zero so an
// unprogrammed development bitstream cannot accept START.  The checked-in
// Normal-block fixture binds generated metadata and .mem files through top
// parameters; a future QAT production exporter will replace this package and
// those memories as one versioned release image.
package kws_model_meta_pkg;
  localparam logic        MODEL_IMAGE_VALID = 1'b0;
  localparam logic [31:0] MODEL_ID          = 32'h0000_0000;
  localparam logic [7:0]  MODEL_PROFILE     = 8'h00;
  localparam logic [7:0]  DESC_COUNT       = 8'd0;
  localparam int unsigned INPUT_ELEMENTS   = 4040;
  localparam int unsigned OUTPUT_ELEMENTS  = 12;
  localparam int unsigned WEIGHT_BYTES     = 0;
  // Records consumed by this image, not the hardware SRAM capacity.
  localparam int unsigned PARAM_RECORDS    = 0;
  // Empty strings intentionally leave development memories uninitialized while
  // MODEL_IMAGE_VALID=0 prevents a software START from being accepted.
  localparam DESC_INIT_FILE    = "";
  localparam WEIGHT_INIT_FILE0 = "";
  localparam WEIGHT_INIT_FILE1 = "";
  localparam WEIGHT_INIT_FILE2 = "";
  localparam WEIGHT_INIT_FILE3 = "";
  localparam PARAM_INIT_FILE0  = "";
  localparam PARAM_INIT_FILE1  = "";
  localparam PARAM_INIT_FILE2  = "";
  localparam PARAM_INIT_FILE3  = "";
  localparam LUT_INIT_FILE     = "";
endpackage
