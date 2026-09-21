// Byte-addressed state object. Cloning is deep; frozen snapshots reject writes.
class abi2_uvm_byte_memory extends uvm_object;
  `uvm_object_utils(abi2_uvm_byte_memory)
  protected logic [7:0] contents[longint unsigned];
  protected bit frozen;
  function new(string name="abi2_uvm_byte_memory"); super.new(name); endfunction
  function void freeze(); frozen=1; endfunction
  function bit is_frozen(); return frozen; endfunction
  function bit write_byte(longint unsigned addr, logic [7:0] value);
    if (frozen) return 0;
    contents[addr]=value;
    return 1;
  endfunction
  function logic [7:0] read_byte(longint unsigned addr);
    if (contents.exists(addr)) return contents[addr];
    return 8'h00;
  endfunction
  function logic [63:0] read_beat(longint unsigned addr);
    logic [63:0] value;
    for (int i=0;i<8;i++) value[i*8+:8]=read_byte(addr+i);
    return value;
  endfunction
  function bit write_beat(longint unsigned addr, logic [63:0] value, logic [7:0] strb);
    if (frozen || $isunknown(strb)) return 0;
    for (int i=0;i<8;i++) if (strb[i]) contents[addr+i]=value[i*8+:8];
    return 1;
  endfunction
  virtual function void do_copy(uvm_object rhs);
    abi2_uvm_byte_memory other;
    super.do_copy(rhs);
    if (!$cast(other,rhs)) `uvm_fatal("MEM_COPY","Wrong memory copy type")
    contents.delete();
    foreach (other.contents[addr]) contents[addr]=other.contents[addr];
    frozen=other.frozen;
  endfunction
endclass

typedef enum {ABI2_MEM_AR, ABI2_MEM_R, ABI2_MEM_AW, ABI2_MEM_W,
              ABI2_MEM_B, ABI2_MEM_RESET} abi2_uvm_axi_kind_e;

// Raw observed transaction. Bus payload remains four-state; no bit coercion.
class abi2_uvm_axi_observation extends uvm_sequence_item;
  `uvm_object_utils(abi2_uvm_axi_observation)
  abi2_uvm_axi_kind_e kind;
  int unsigned epoch, beat;
  longint unsigned cycle;
  logic [0:0] id;
  logic [63:0] addr, data;
  logic [7:0] len, strb;
  logic [2:0] size, prot;
  logic [1:0] burst, resp;
  logic last, lock;
  logic [3:0] cache, qos;
  function new(string name="abi2_uvm_axi_observation"); super.new(name); endfunction
  virtual function void do_copy(uvm_object rhs);
    abi2_uvm_axi_observation other;
    super.do_copy(rhs);
    if (!$cast(other,rhs)) `uvm_fatal("OBS_COPY","Wrong observation copy type")
    kind=other.kind; epoch=other.epoch; beat=other.beat; cycle=other.cycle;
    id=other.id; addr=other.addr; data=other.data; len=other.len; strb=other.strb;
    size=other.size; prot=other.prot; burst=other.burst; resp=other.resp;
    last=other.last; lock=other.lock; cache=other.cache; qos=other.qos;
  endfunction
endclass

class abi2_uvm_memory_cfg extends uvm_object;
  `uvm_object_utils(abi2_uvm_memory_cfg)
  virtual abi2_uvm_axi_if vif;
  abi2_uvm_byte_memory mem;
  uvm_active_passive_enum is_active=UVM_ACTIVE;
  // Deterministic, finite slave-side pauses, distinct from master backpressure.
  int unsigned read_gap_cycles=1, write_gap_cycles=1, b_delay_cycles=2;
  function new(string name="abi2_uvm_memory_cfg"); super.new(name); endfunction
endclass
