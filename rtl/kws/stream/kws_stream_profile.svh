// Include inside each consumer module; deliberately no include guard.
// VB31 is the V3 model. CAF1 remains an explicit numerical reference build.
// Runners reject simultaneous explicit and legacy selections.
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
