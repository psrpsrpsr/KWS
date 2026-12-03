// B-05: Wrap generated schedule ROM functions in coverage-off pragmas so
// Questa -cover sbcef measures actual control/datapath RTL rather than
// duplicating ~3,300 static lookup-table function statements in every
// consumer module (kws_soc_identity_csr, kws_npu_stream_top, kws_stream_ctrl).
// Pure constants & functions remain 100% bit-identical for synthesis & simulation.
// pragma coverage off
`ifdef KWS_STREAM_PROFILE_SELECTED
  `include "generated/stream/kws_stream_selected_schedule.svh"
`elsif KWS_STREAM_PROFILE_LEGACY
  `include "generated/stream/kws_stream_schedule.svh"
  localparam integer STREAM_PAST_CONTEXT_FRAMES = 58;
  localparam integer STREAM_FIRST_DECISION_INPUT_FRAME = 158;
  localparam integer STREAM_FIRST_FULL_CONTEXT_INPUT_FRAME = 216;
`elsif KWS_STREAM_PROFILE_CAF1
  `include "generated/stream/kws_stream_caf1_schedule.svh"
`else
  `include "generated/stream/kws_stream_vb31_schedule.svh"
`endif
// pragma coverage on
