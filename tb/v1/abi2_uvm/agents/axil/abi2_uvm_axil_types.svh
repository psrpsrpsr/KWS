typedef enum int {
  AXIL_REQUEST, AXIL_RESPONSE_VISIBLE, AXIL_RESPONSE_HANDSHAKE, AXIL_RESET
} abi2_uvm_axil_event_kind;

// Object: request intent and returned driver result. Observation objects below
// retain four-state fields, never converting X/Z payloads into a two-state model.
class abi2_uvm_axil_item extends uvm_sequence_item;
  rand bit write;
  rand logic [11:0] addr;
  rand logic [31:0] data;
  rand logic [3:0] strb;
  rand logic [2:0] prot;
  int unsigned aw_delay = 0;
  int unsigned w_delay = 0;
  int unsigned ar_delay = 0;
  int unsigned response_delay = 0;
  logic [1:0] rsp;
  logic [31:0] data_read;
  bit aborted;
  `uvm_object_utils(abi2_uvm_axil_item)
  function new(string name = "abi2_uvm_axil_item");
    super.new(name);
    strb = 4'hf;
    prot = 0;
  endfunction
  function void do_copy(uvm_object rhs);
    abi2_uvm_axil_item r;
    super.do_copy(rhs);
    if (!$cast(r, rhs)) `uvm_fatal("AXIL_COPY", "Wrong item type")
    write=r.write; addr=r.addr; data=r.data; strb=r.strb; prot=r.prot;
    aw_delay=r.aw_delay; w_delay=r.w_delay; ar_delay=r.ar_delay;
    response_delay=r.response_delay; rsp=r.rsp; data_read=r.data_read;
    aborted=r.aborted;
  endfunction
endclass

class abi2_uvm_axil_observation extends uvm_sequence_item;
  abi2_uvm_axil_event_kind event_kind;
  int unsigned epoch;
  longint unsigned uid;
  bit write;
  logic [11:0] addr;
  logic [31:0] data;
  logic [3:0] strb;
  logic [2:0] prot;
  logic [1:0] rsp;
  logic [31:0] data_read;
  longint unsigned aw_cycle, w_cycle, ar_cycle, visible_cycle, handshake_cycle;
  int unsigned cancelled_channels;
  `uvm_object_utils(abi2_uvm_axil_observation)
  function new(string name = "abi2_uvm_axil_observation"); super.new(name); endfunction
  function void do_copy(uvm_object rhs);
    abi2_uvm_axil_observation r;
    super.do_copy(rhs);
    if (!$cast(r, rhs)) `uvm_fatal("AXIL_COPY", "Wrong observation type")
    event_kind=r.event_kind; epoch=r.epoch; uid=r.uid; write=r.write;
    addr=r.addr; data=r.data; strb=r.strb; prot=r.prot; rsp=r.rsp;
    data_read=r.data_read; aw_cycle=r.aw_cycle; w_cycle=r.w_cycle;
    ar_cycle=r.ar_cycle; visible_cycle=r.visible_cycle;
    handshake_cycle=r.handshake_cycle; cancelled_channels=r.cancelled_channels;
  endfunction
endclass

class abi2_uvm_axil_cfg extends uvm_object;
  virtual abi2_uvm_axil_if vif;
  uvm_active_passive_enum is_active = UVM_ACTIVE;
  `uvm_object_utils(abi2_uvm_axil_cfg)
  function new(string name = "abi2_uvm_axil_cfg"); super.new(name); endfunction
endclass

class abi2_uvm_axil_sequencer extends uvm_sequencer #(abi2_uvm_axil_item);
  `uvm_component_utils(abi2_uvm_axil_sequencer)
  function new(string name, uvm_component parent); super.new(name,parent); endfunction
endclass

// Reusable one-operation sequence. Supply op before start(); returned fields
// are written into op before finish_item returns, including reset cancellation.
class abi2_uvm_axil_single_seq extends uvm_sequence #(abi2_uvm_axil_item);
  abi2_uvm_axil_item op;
  `uvm_object_utils(abi2_uvm_axil_single_seq)
  function new(string name = "abi2_uvm_axil_single_seq"); super.new(name); endfunction
  task body();
    if (op == null) `uvm_fatal("AXIL_SEQ", "single_seq.op must be supplied")
    start_item(op);
    finish_item(op);
  endtask
endclass
