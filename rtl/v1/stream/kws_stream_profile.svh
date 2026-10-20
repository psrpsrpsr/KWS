// Include inside each consumer module; deliberately no include guard.
// An explicit build selection must point to a freshly generated, hash-bound ROM.
// Leaving it unset selects the immutable noncausal baseline.
`ifdef KWS_STREAM_PROFILE_SELECTED
  `include "generated/stream/kws_stream_selected_schedule.svh"
`else
  `include "generated/stream/kws_stream_schedule.svh"
  localparam integer STREAM_PAST_CONTEXT_FRAMES = 58;
  localparam integer STREAM_FIRST_DECISION_INPUT_FRAME = 158;
  localparam integer STREAM_FIRST_FULL_CONTEXT_INPUT_FRAME = 216;
`endif
