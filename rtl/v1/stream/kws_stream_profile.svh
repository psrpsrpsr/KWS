// Include inside each consumer module; deliberately no include guard.
// CAF1 is the production build default. Keep historical regression explicit.
// Runners reject simultaneous explicit and legacy selections.
`ifdef KWS_STREAM_PROFILE_SELECTED
  `include "generated/stream/kws_stream_selected_schedule.svh"
`elsif KWS_STREAM_PROFILE_LEGACY
  `include "generated/stream/kws_stream_schedule.svh"
  localparam integer STREAM_PAST_CONTEXT_FRAMES = 58;
  localparam integer STREAM_FIRST_DECISION_INPUT_FRAME = 158;
  localparam integer STREAM_FIRST_FULL_CONTEXT_INPUT_FRAME = 216;
`else
  `include "generated/stream/kws_stream_caf1_schedule.svh"
`endif
