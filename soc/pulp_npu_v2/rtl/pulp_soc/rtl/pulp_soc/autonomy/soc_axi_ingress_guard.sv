// SOC_CHANGE BEGIN F019_B001 | source lines 1-224 | annotated lines 3-226 | base insertion anchor after line 0
// SOC_CHANGE NOTE F019_B001 | Protect the original AXI plug boundary and retire rejected bursts with their original IDs.
`timescale 1ns / 1ps
// Original cluster/AXI plug boundary. The source cannot impersonate CU commands.
// One accepted burst per direction; reject locally with its original ID/length.
module soc_axi_ingress_guard #(
  parameter int ID_WIDTH = 6,
  parameter int USER_WIDTH = 6
) (
  input logic clk_i,
  input logic rst_ni,
  input logic autonomy_lock_i,
  AXI_BUS.Slave upstream,
  AXI_BUS.Master downstream,
  output logic peripheral_busy_o,
  output logic idle_o,
  output logic fault_o,
  output logic [31:0] fault_addr_o
);
  typedef enum logic [2:0] {IDLE, ISSUE, FORWARD, REJECT, ISOLATE} state_t;
  state_t read_q, write_q;
  logic [ID_WIDTH-1:0] aw_id_q;
  logic [32-1:0] aw_addr_q;
  logic [8-1:0] aw_len_q;
  logic [3-1:0] aw_size_q;
  logic [2-1:0] aw_burst_q;
  logic [1-1:0] aw_lock_q;
  logic [4-1:0] aw_cache_q;
  logic [3-1:0] aw_prot_q;
  logic [4-1:0] aw_qos_q;
  logic [4-1:0] aw_region_q;
  logic [USER_WIDTH-1:0] aw_user_q;
  logic [ID_WIDTH-1:0] ar_id_q;
  logic [32-1:0] ar_addr_q;
  logic [8-1:0] ar_len_q;
  logic [3-1:0] ar_size_q;
  logic [2-1:0] ar_burst_q;
  logic [1-1:0] ar_lock_q;
  logic [4-1:0] ar_cache_q;
  logic [3-1:0] ar_prot_q;
  logic [4-1:0] ar_qos_q;
  logic [4-1:0] ar_region_q;
  logic [USER_WIDTH-1:0] ar_user_q;

  logic [ID_WIDTH-1:0] read_id_q, write_id_q;
  logic [7:0] read_left_q, write_left_q;
  logic reject_b_q, read_peripheral_q, write_peripheral_q;
  logic write_malformed_q;
  logic fault_q;
  logic [31:0] fault_addr_q;
  logic read_allowed, write_allowed;

  // APB management writes are only legal on physically identified CPU/CU ports.
  // During autonomy, the optional original AXI plug is restricted to L2.
  function automatic logic permitted(input logic [31:0] address,
      input logic [7:0] length, input logic [2:0] size,
      input logic [1:0] burst, input logic lock);
    logic [32:0] last, bytes_count;
    logic ram, management;
    bytes_count = ({25'b0, length} + 33'd1) << size;
    last = {1'b0, address} + bytes_count;
    ram = address >= 32'h1c000000 && last <= 33'h1c090000;
    management = address < 32'h1a108000 && last > 33'h1a107000;
    permitted = size <= 3 && burst == 2'b01 && !lock &&
      ((address & ((32'd1 << size)-1)) == 0) && !last[32] &&
      ({1'b0,address[11:0]} + bytes_count <= 4096) && !management &&
      (!autonomy_lock_i || ram);
  endfunction
  assign read_allowed = permitted(upstream.ar_addr, upstream.ar_len, upstream.ar_size, upstream.ar_burst, upstream.ar_lock);
  assign write_allowed = permitted(upstream.aw_addr, upstream.aw_len, upstream.aw_size, upstream.aw_burst, upstream.aw_lock);
  // Requests accepted on the owner-commit edge must already count as busy.
  assign peripheral_busy_o = read_peripheral_q || write_peripheral_q ||
    (upstream.ar_valid && upstream.ar_ready && read_allowed && upstream.ar_addr < 32'h1c000000) ||
    (upstream.aw_valid && upstream.aw_ready && write_allowed && upstream.aw_atop == 0 && upstream.aw_addr < 32'h1c000000);
  assign idle_o = read_q == IDLE && write_q == IDLE;
  assign fault_o = fault_q;
  assign fault_addr_o = fault_addr_q;

  assign downstream.aw_id = aw_id_q;
  assign downstream.aw_addr = aw_addr_q;
  assign downstream.aw_len = aw_len_q;
  assign downstream.aw_size = aw_size_q;
  assign downstream.aw_burst = aw_burst_q;
  assign downstream.aw_lock = aw_lock_q;
  assign downstream.aw_cache = aw_cache_q;
  assign downstream.aw_prot = aw_prot_q;
  assign downstream.aw_qos = aw_qos_q;
  assign downstream.aw_region = aw_region_q;
  assign downstream.aw_atop = '0;
  assign downstream.aw_user = aw_user_q;
  assign downstream.aw_valid = write_q == ISSUE;
  // An ATOP carrying a read response reserves the read slot atomically with AW.
  assign upstream.aw_ready = write_q == IDLE && (!upstream.aw_atop[5] || read_q == IDLE);
  assign downstream.w_data = upstream.w_data;
  assign downstream.w_strb = upstream.w_strb;
  assign downstream.w_last = upstream.w_last;
  assign downstream.w_user = upstream.w_user;
  assign downstream.w_valid = upstream.w_valid && write_q == FORWARD;
  assign upstream.w_ready = write_q == FORWARD ? downstream.w_ready : (write_q == REJECT && !reject_b_q);
  assign upstream.b_valid = write_q == FORWARD ? downstream.b_valid : (write_q == REJECT && reject_b_q);
  assign upstream.b_resp = write_q == FORWARD ? downstream.b_resp : 2'b11;
  assign upstream.b_id = write_q == FORWARD ? downstream.b_id : write_id_q;
  assign upstream.b_user = write_q == FORWARD ? downstream.b_user : '0;
  assign downstream.b_ready = upstream.b_ready && write_q == FORWARD;

  assign downstream.ar_id = ar_id_q;
  assign downstream.ar_addr = ar_addr_q;
  assign downstream.ar_len = ar_len_q;
  assign downstream.ar_size = ar_size_q;
  assign downstream.ar_burst = ar_burst_q;
  assign downstream.ar_lock = ar_lock_q;
  assign downstream.ar_cache = ar_cache_q;
  assign downstream.ar_prot = ar_prot_q;
  assign downstream.ar_qos = ar_qos_q;
  assign downstream.ar_region = ar_region_q;
  assign downstream.ar_user = ar_user_q;
  assign downstream.ar_valid = read_q == ISSUE;
  assign upstream.ar_ready = read_q == IDLE && !(upstream.aw_valid && upstream.aw_atop[5] && write_q == IDLE);
  assign upstream.r_valid = read_q == FORWARD ? downstream.r_valid : read_q == REJECT;
  assign upstream.r_data = read_q == FORWARD ? downstream.r_data : '0;
  assign upstream.r_resp = read_q == FORWARD ? downstream.r_resp : 2'b11;
  assign upstream.r_id = read_q == FORWARD ? downstream.r_id : read_id_q;
  assign upstream.r_user = read_q == FORWARD ? downstream.r_user : '0;
  assign upstream.r_last = read_q == FORWARD ? downstream.r_last : read_left_q == 0;
  assign downstream.r_ready = upstream.r_ready && read_q == FORWARD;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      aw_id_q <= 0;
      aw_addr_q <= 0;
      aw_len_q <= 0;
      aw_size_q <= 0;
      aw_burst_q <= 0;
      aw_lock_q <= 0;
      aw_cache_q <= 0;
      aw_prot_q <= 0;
      aw_qos_q <= 0;
      aw_region_q <= 0;
      aw_user_q <= 0;
      ar_id_q <= 0;
      ar_addr_q <= 0;
      ar_len_q <= 0;
      ar_size_q <= 0;
      ar_burst_q <= 0;
      ar_lock_q <= 0;
      ar_cache_q <= 0;
      ar_prot_q <= 0;
      ar_qos_q <= 0;
      ar_region_q <= 0;
      ar_user_q <= 0;
      read_q <= IDLE; write_q <= IDLE;
      read_id_q <= '0; write_id_q <= '0;
      read_left_q <= 0; write_left_q <= 0; reject_b_q <= 0;
      write_malformed_q <= 0;
      read_peripheral_q <= 0; write_peripheral_q <= 0;
      fault_q <= 0; fault_addr_q <= 0;
    end else begin
      if (downstream.aw_valid && downstream.aw_ready) write_q <= FORWARD;
      if (downstream.ar_valid && downstream.ar_ready) read_q <= FORWARD;
      if (upstream.ar_valid && upstream.ar_ready) begin
        read_q <= read_allowed ? ISSUE : REJECT;
        ar_id_q <= upstream.ar_id;
        ar_addr_q <= upstream.ar_addr;
        ar_len_q <= upstream.ar_len;
        ar_size_q <= upstream.ar_size;
        ar_burst_q <= upstream.ar_burst;
        ar_lock_q <= upstream.ar_lock;
        ar_cache_q <= upstream.ar_cache;
        ar_prot_q <= upstream.ar_prot;
        ar_qos_q <= upstream.ar_qos;
        ar_region_q <= upstream.ar_region;
        ar_user_q <= upstream.ar_user;

        read_id_q <= upstream.ar_id; read_left_q <= upstream.ar_len;
        read_peripheral_q <= read_allowed && upstream.ar_addr < 32'h1c000000;
        if (!read_allowed) begin fault_q <= 1; if (!fault_q) fault_addr_q <= upstream.ar_addr; end
      end
      if (upstream.r_valid && upstream.r_ready) begin
        if (upstream.r_last) begin read_q <= IDLE; read_peripheral_q <= 0; end
        else if (read_q == REJECT) read_left_q <= read_left_q - 1'b1;
      end
      if (upstream.aw_valid && upstream.aw_ready) begin
        write_q <= write_allowed && upstream.aw_atop == 0 ? ISSUE : REJECT;
        aw_id_q <= upstream.aw_id;
        aw_addr_q <= upstream.aw_addr;
        aw_len_q <= upstream.aw_len;
        aw_size_q <= upstream.aw_size;
        aw_burst_q <= upstream.aw_burst;
        aw_lock_q <= upstream.aw_lock;
        aw_cache_q <= upstream.aw_cache;
        aw_prot_q <= upstream.aw_prot;
        aw_qos_q <= upstream.aw_qos;
        aw_region_q <= upstream.aw_region;
        aw_user_q <= upstream.aw_user;

        write_id_q <= upstream.aw_id; write_left_q <= upstream.aw_len; reject_b_q <= 0; write_malformed_q <= 0;
        write_peripheral_q <= write_allowed && upstream.aw_atop == 0 && upstream.aw_addr < 32'h1c000000;
        if (!write_allowed || upstream.aw_atop != 0) begin fault_q <= 1; if (!fault_q) fault_addr_q <= upstream.aw_addr; end
        if (upstream.aw_atop[5]) begin
          read_q <= REJECT; read_id_q <= upstream.aw_id; read_left_q <= 0; read_peripheral_q <= 0;
        end
      end
      if (write_q == REJECT && upstream.w_valid && upstream.w_ready) begin
        // A rejected legal burst drains all declared beats. A malformed stream
        // is consumed to its actual WLAST and then quarantined until reset.
        if (upstream.w_last) reject_b_q <= 1;
        if (write_left_q != 0) write_left_q <= write_left_q - 1'b1;
        if (upstream.w_last != (write_left_q == 0)) begin
          write_malformed_q <= 1; fault_q <= 1;
          if (!fault_q) fault_addr_q <= aw_addr_q;
        end
      end
      if (write_q == FORWARD && upstream.w_valid && upstream.w_ready) begin
        if (write_left_q != 0) write_left_q <= write_left_q - 1'b1;
        if (upstream.w_last != (write_left_q == 0)) begin
          write_malformed_q <= 1; fault_q <= 1;
          if (!fault_q) fault_addr_q <= aw_addr_q;
        end
      end
      if (upstream.b_valid && upstream.b_ready) begin
        write_q <= (write_malformed_q || (upstream.w_valid && upstream.w_ready && upstream.w_last != (write_left_q == 0))) ? ISOLATE : IDLE;
        reject_b_q <= 0; write_peripheral_q <= 0;
      end
    end
  end
endmodule
// SOC_CHANGE END F019_B001 | annotated lines 3-226
