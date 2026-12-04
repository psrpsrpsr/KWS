// =============================================================================
// UVM Objects Only: Transactions, Sequence Items, and Configuration Objects.
// Strictly separated from uvm_component hierarchy per uvm-architecture-discipline.
// =============================================================================

typedef enum int {
  CU_OBS_TASK_ACCEPT = 0,
  CU_OBS_RESULT      = 1,
  CU_OBS_CTRL_WRITE  = 2,
  CU_OBS_CTRL_READ   = 3,
  CU_OBS_PER_WAKE    = 4,
  CU_OBS_ABORT_REQ   = 5,
  CU_OBS_QUIESCE_REQ = 6,
  CU_OBS_RECLAIM_REQ = 7,
  CU_OBS_SOC_FAULT   = 8,
  CU_OBS_RESET       = 9
} kws_v3_cu_obs_kind_e;

typedef enum int {
  RC_FAULT_NONE               = 0,
  RC_CLAIM_NOOP_RECLAIM_RACE  = 1, // SCN-SUB-01a: step_q=1/2 CLAIM retired as no-op under reclaim
  RC_RELEASE_RECLAIM_RACE     = 2, // SCN-SUB-01b: step_q=25..27 RELEASE raced by CPU reclaim
  RC_UNSUB_EVENT_FLUSH        = 3, // SCN-SUB-01c: step_q=22 unsubscribed pending event -> FLUSH(4)/SUB(1)
  RC_BUS_RESP_ERR_ISOLATE     = 4, // SCN-SUB-01d: cu_* non-zero BRESP/RRESP -> step_q=29 isolation
  RC_GRANT_MISMATCH_ERR       = 5, // step_q=3/4 ownership check failure -> ERR_RESOURCE
  RC_EVENT_ERR_BIT8           = 6  // step_q=22 collector bit8 error -> ERR_RESOURCE
} kws_v3_rc_fault_mode_e;

typedef enum int {
  L2_FAULT_NONE          = 0,
  L2_FAULT_DESC_RERR     = 1,
  L2_FAULT_INIT_RERR     = 2,
  L2_FAULT_INIT_BERR     = 3,
  L2_FAULT_POLL_RERR     = 4,
  L2_FAULT_DATA_BERR     = 5,
  L2_FAULT_PUB_BERR      = 6,
  L2_FAULT_FINAL_BERR    = 7,
  L2_FAULT_WRONG_RID     = 8,
  L2_FAULT_WRONG_BID     = 9,
  L2_FAULT_EARLY_RLAST   = 10,
  L2_FAULT_MISSING_RLAST = 11
} kws_v3_l2_fault_mode_e;

typedef enum int {
  PER_PH_OPEN    = 0,
  PER_PH_CLOSED  = 1,
  PER_PH_OPENING = 2,
  PER_PH_CLOSING = 3
} kws_v3_per_phase_e;

// -----------------------------------------------------------------------------
// Configuration Objects (all extend uvm_object)
// -----------------------------------------------------------------------------
class kws_v3_cu_cfg extends uvm_object;
  virtual kws_v3_cu_if vif;
  uvm_active_passive_enum is_active = UVM_ACTIVE;
  kws_v3_rc_fault_mode_e rc_fault_mode = RC_FAULT_NONE;
  int unsigned ctrl_rsp_delay_max = 2;
  logic [31:0] initial_mgr_seq = 32'd10;
  logic [31:0] initial_src_seq = 32'd100;
  `uvm_object_utils(kws_v3_cu_cfg)
  function new(string name = "kws_v3_cu_cfg"); super.new(name); endfunction
endclass

class kws_v3_per_gate_cfg extends uvm_object;
  virtual kws_v3_cu_if vif;
  uvm_active_passive_enum is_active = UVM_ACTIVE;
  bit gating_enabled = 1'b1;
  int unsigned wake_latency_cycles = 3;
  int unsigned close_hold_cycles   = 4;
  `uvm_object_utils(kws_v3_per_gate_cfg)
  function new(string name = "kws_v3_per_gate_cfg"); super.new(name); endfunction
endclass

class kws_v3_i2s_cfg extends uvm_object;
  virtual kws_v3_i2s_if vif;
  virtual kws_v3_cu_if  cu_vif;
  uvm_active_passive_enum is_active = UVM_ACTIVE;
  bit selected_channel = 1'b0;
  bit high_half        = 1'b0;
  `uvm_object_utils(kws_v3_i2s_cfg)
  function new(string name = "kws_v3_i2s_cfg"); super.new(name); endfunction
endclass

class kws_v3_macro_cfg extends uvm_object;
  virtual kws_v3_macro_if vif;
  uvm_active_passive_enum is_active = UVM_ACTIVE;
  `uvm_object_utils(kws_v3_macro_cfg)
  function new(string name = "kws_v3_macro_cfg"); super.new(name); endfunction
endclass

class kws_v3_l2_cfg extends uvm_object;
  virtual abi2_uvm_axi_if vif;
  abi2_uvm_byte_memory mem;
  uvm_active_passive_enum is_active = UVM_ACTIVE;
  bit enable_random_backpressure = 1'b0;
  int unsigned read_gap_max  = 2;
  int unsigned write_gap_max = 2;
  int unsigned b_delay_max   = 3;
  kws_v3_l2_fault_mode_e fault_mode = L2_FAULT_NONE;
  // Automatic STR1 L2 Ring Consumer configuration
  bit auto_consume_ring      = 1'b1;
  int unsigned consume_delay_cycles = 4;
  logic [63:0] active_ctrl_addr = 64'h1c01_0080;
  logic [63:0] active_ring_addr = 64'h1c01_1000;
  int unsigned active_ring_slots = 16;
  `uvm_object_utils(kws_v3_l2_cfg)
  function new(string name = "kws_v3_l2_cfg"); super.new(name); endfunction
endclass

class kws_v3_env_cfg extends uvm_object;
  abi2_uvm_axil_cfg   axil_cfg;
  kws_v3_l2_cfg       l2_cfg;
  kws_v3_cu_cfg       cu_cfg;
  kws_v3_per_gate_cfg per_cfg;
  kws_v3_i2s_cfg      i2s_cfg;
  kws_v3_macro_cfg    macro_cfg;
  bit enable_ral      = 1'b1;
  bit sb_neg_test     = 1'b0;
  `uvm_object_utils(kws_v3_env_cfg)
  function new(string name = "kws_v3_env_cfg");
    super.new(name);
    axil_cfg  = abi2_uvm_axil_cfg::type_id::create("axil_cfg");
    l2_cfg    = kws_v3_l2_cfg::type_id::create("l2_cfg");
    cu_cfg    = kws_v3_cu_cfg::type_id::create("cu_cfg");
    per_cfg   = kws_v3_per_gate_cfg::type_id::create("per_cfg");
    i2s_cfg   = kws_v3_i2s_cfg::type_id::create("i2s_cfg");
    macro_cfg = kws_v3_macro_cfg::type_id::create("macro_cfg");
  endfunction
endclass

// -----------------------------------------------------------------------------
// Sequence Items & Observation Transactions (all extend uvm_sequence_item)
// -----------------------------------------------------------------------------
class kws_v3_cu_task_item extends uvm_sequence_item;
  rand logic [31:0] task_seq;
  rand logic [31:0] task_id;
  rand logic [31:0] generation;
  rand logic [31:0] flags;
  rand logic        audio_valid;
  rand logic [63:0] desc_addr;
  rand logic [31:0] desc_bytes;
  rand logic [31:0] resource_mask;
  // Optional mid-session cancellation/fault trigger
  rand bit          inject_abort;
  rand bit          inject_quiesce;
  rand bit          inject_reclaim;
  rand bit          inject_soc_fault;
  rand int unsigned cancel_delay_cycles;
  // Returned terminal mailbox fields
  logic [31:0]      result_error;
  logic [31:0]      result_seq;
  logic [31:0]      result_id;
  logic [31:0]      result_bytes;

  constraint c_defaults {
    flags         == kws_soc_pkg::TASK_FLAG_STREAM;
    audio_valid   == 1'b1;
    desc_bytes    == kws_soc_pkg::DESC_BYTES;
    resource_mask == kws_soc_pkg::I2S_RESOURCE_MASK;
    cancel_delay_cycles inside {[10:2500]};
  }

  `uvm_object_utils(kws_v3_cu_task_item)
  function new(string name = "kws_v3_cu_task_item"); super.new(name); endfunction
  function void do_copy(uvm_object rhs);
    kws_v3_cu_task_item r;
    super.do_copy(rhs);
    if (!$cast(r, rhs)) `uvm_fatal("CU_COPY", "Type mismatch")
    task_seq = r.task_seq; task_id = r.task_id; generation = r.generation;
    flags = r.flags; audio_valid = r.audio_valid; desc_addr = r.desc_addr;
    desc_bytes = r.desc_bytes; resource_mask = r.resource_mask;
    inject_abort = r.inject_abort; inject_quiesce = r.inject_quiesce;
    inject_reclaim = r.inject_reclaim; inject_soc_fault = r.inject_soc_fault;
    cancel_delay_cycles = r.cancel_delay_cycles;
    result_error = r.result_error; result_seq = r.result_seq;
    result_id = r.result_id; result_bytes = r.result_bytes;
  endfunction
endclass

class kws_v3_cu_obs_item extends uvm_sequence_item;
  kws_v3_cu_obs_kind_e kind;
  logic [31:0] task_seq;
  logic [31:0] task_id;
  logic [31:0] generation;
  logic [31:0] flags;
  logic        audio_valid;
  logic [63:0] desc_addr;
  logic [31:0] desc_bytes;
  logic [31:0] resource_mask;
  logic [31:0] addr;
  logic [31:0] data;
  logic [1:0]  resp;
  logic [31:0] result_error;
  kws_v3_per_phase_e per_phase;
  longint unsigned cycle;

  `uvm_object_utils(kws_v3_cu_obs_item)
  function new(string name = "kws_v3_cu_obs_item"); super.new(name); endfunction
  function void do_copy(uvm_object rhs);
    kws_v3_cu_obs_item r;
    super.do_copy(rhs);
    if (!$cast(r, rhs)) `uvm_fatal("CU_OBS_COPY", "Type mismatch")
    kind = r.kind; task_seq = r.task_seq; task_id = r.task_id;
    generation = r.generation; flags = r.flags; audio_valid = r.audio_valid;
    desc_addr = r.desc_addr; desc_bytes = r.desc_bytes; resource_mask = r.resource_mask;
    addr = r.addr; data = r.data; resp = r.resp; result_error = r.result_error;
    per_phase = r.per_phase; cycle = r.cycle;
  endfunction
endclass

class kws_v3_i2s_item extends uvm_sequence_item;
  int unsigned num_samples = 320;
  int unsigned start_pcm_idx = 0;
  bit          selected_channel = 1'b0;
  bit          high_half        = 1'b0;
  bit          corrupt_seq_tag  = 1'b0;
  int          corrupt_at_slot  = -1;
  bit          inject_i2s_fault = 1'b0;
  int          fault_at_slot    = -1;
  bit          inject_clk_loss  = 1'b0;
  int          clk_loss_at_slot = -1;
  rand int unsigned inter_slot_idle_max;
  logic [15:0] pcm_payload[$];

  constraint c_idle { inter_slot_idle_max inside {[0:2]}; }

  `uvm_object_utils(kws_v3_i2s_item)
  function new(string name = "kws_v3_i2s_item"); super.new(name); endfunction
endclass

class kws_v3_i2s_obs_item extends uvm_sequence_item;
  logic [15:0] seq16;
  logic        channel;
  logic [31:0] raw_slot;
  bit          is_fault_event;
  `uvm_object_utils(kws_v3_i2s_obs_item)
  function new(string name = "kws_v3_i2s_obs_item"); super.new(name); endfunction
endclass

class kws_v3_macro_item extends uvm_sequence_item;
  rand bit          enable_random_stalls;
  rand int unsigned stall_prob_pct;
  rand bit          arm_same_cycle_comp_err;
  rand bit          arm_same_cycle_prog_err;
  rand bit          arm_delayed_err;
  rand int unsigned err_after_computes;
  rand logic [3:0]  err_code;

  constraint c_macro {
    stall_prob_pct inside {[0:40]};
    err_after_computes inside {[1:60]};
    err_code inside {[4'h1:4'hf]};
  }
  `uvm_object_utils(kws_v3_macro_item)
  function new(string name = "kws_v3_macro_item"); super.new(name); endfunction
endclass

class kws_v3_macro_obs_item extends uvm_sequence_item;
  bit is_program;
  bit is_compute;
  bit is_error;
  logic [3:0] err_code;
  `uvm_object_utils(kws_v3_macro_obs_item)
  function new(string name = "kws_v3_macro_obs_item"); super.new(name); endfunction
endclass

// Architectural Request Transaction (emitted by session_collector -> stream_ref_model)
class kws_v3_str1_req_txn extends uvm_sequence_item;
  logic [31:0] task_seq;
  logic [31:0] task_id;
  logic [31:0] task_generation;
  logic [31:0] active_model_generation;
  logic        model_published;
  logic        audio_valid;
  logic [31:0] task_flags;
  logic [63:0] desc_addr;
  logic [31:0] desc_bytes;
  logic [1023:0] raw_descriptor;
  bit          desc_read_ok;
  logic [63:0] ring_addr;
  logic [63:0] control_addr;
  logic [31:0] ring_slots;
  logic [31:0] sample_limit;
  bit          expect_clean_numerical_stream;
  int unsigned expected_record_count;
  int unsigned fixture_record_offset;

  `uvm_object_utils(kws_v3_str1_req_txn)
  function new(string name = "kws_v3_str1_req_txn"); super.new(name); endfunction
  function void do_copy(uvm_object rhs);
    kws_v3_str1_req_txn r;
    super.do_copy(rhs);
    if (!$cast(r, rhs)) `uvm_fatal("REQ_COPY", "Type mismatch")
    task_seq = r.task_seq; task_id = r.task_id;
    task_generation = r.task_generation; active_model_generation = r.active_model_generation;
    model_published = r.model_published; audio_valid = r.audio_valid;
    task_flags = r.task_flags; desc_addr = r.desc_addr; desc_bytes = r.desc_bytes;
    raw_descriptor = r.raw_descriptor; desc_read_ok = r.desc_read_ok;
    ring_addr = r.ring_addr; control_addr = r.control_addr;
    ring_slots = r.ring_slots; sample_limit = r.sample_limit;
    expect_clean_numerical_stream = r.expect_clean_numerical_stream;
    expected_record_count = r.expected_record_count;
    fixture_record_offset = r.fixture_record_offset;
  endfunction
endclass

// 16-Byte Compact STR1 Ring Record Transaction (Expected & Actual -> Scoreboard)
class kws_v3_ring_record_txn extends uvm_sequence_item;
  logic [31:0] task_seq;
  logic [31:0] producer_idx; // 0-based ordinal published in this session
  logic        startup;
  logic [30:0] window_end;
  logic signed [7:0] logits [12];

  `uvm_object_utils(kws_v3_ring_record_txn)
  function new(string name = "kws_v3_ring_record_txn"); super.new(name); endfunction
  function void do_copy(uvm_object rhs);
    kws_v3_ring_record_txn r;
    super.do_copy(rhs);
    if (!$cast(r, rhs)) `uvm_fatal("REC_COPY", "Type mismatch")
    task_seq = r.task_seq; producer_idx = r.producer_idx;
    startup = r.startup; window_end = r.window_end;
    foreach (logits[i]) logits[i] = r.logits[i];
  endfunction
endclass

// Session Completion Summary Transaction (Expected & Actual -> Scoreboard)
class kws_v3_session_summary_txn extends uvm_sequence_item;
  logic [31:0] task_seq;
  logic [31:0] task_id;
  logic [31:0] result_error;
  bit          check_exact_error;
  logic [31:0] published_count;
  bit          check_published_count;

  `uvm_object_utils(kws_v3_session_summary_txn)
  function new(string name = "kws_v3_session_summary_txn"); super.new(name); endfunction
  function void do_copy(uvm_object rhs);
    kws_v3_session_summary_txn r;
    super.do_copy(rhs);
    if (!$cast(r, rhs)) `uvm_fatal("SUM_COPY", "Type mismatch")
    task_seq = r.task_seq; task_id = r.task_id;
    result_error = r.result_error; check_exact_error = r.check_exact_error;
    published_count = r.published_count; check_published_count = r.check_published_count;
  endfunction
endclass
