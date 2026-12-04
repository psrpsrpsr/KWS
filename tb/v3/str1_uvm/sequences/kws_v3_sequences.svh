// =============================================================================
// UVM Sequences (all extend uvm_sequence - strictly objects, never components)
// =============================================================================

class kws_v3_axil_rw_helper_seq extends uvm_sequence #(abi2_uvm_axil_item);
  `uvm_object_utils(kws_v3_axil_rw_helper_seq)
  function new(string name = "kws_v3_axil_rw_helper_seq"); super.new(name); endfunction

  task axil_write(uvm_sequencer_base seqr, logic [11:0] addr, logic [31:0] data,
                  logic [3:0] strb = 4'hf, logic [1:0] exp_rsp = 2'b00, bit check_rsp = 1'b1);
    abi2_uvm_axil_item it = abi2_uvm_axil_item::type_id::create("wr_it");
    it.write = 1'b1; it.addr = addr; it.data = data; it.strb = strb;
    start_item(it, -1, seqr);
    finish_item(it);
    if (check_rsp && it.rsp !== exp_rsp)
      `uvm_error("AXIL_WR_RSP", $sformatf("addr=0x%03h got rsp=%b exp=%b", addr, it.rsp, exp_rsp))
  endtask

  task axil_read(uvm_sequencer_base seqr, logic [11:0] addr, output logic [31:0] rdata,
                 input logic [1:0] exp_rsp = 2'b00, input bit check_rsp = 1'b1);
    abi2_uvm_axil_item it = abi2_uvm_axil_item::type_id::create("rd_it");
    it.write = 1'b0; it.addr = addr;
    start_item(it, -1, seqr);
    finish_item(it);
    rdata = it.data_read;
    if (check_rsp && it.rsp !== exp_rsp)
      `uvm_error("AXIL_RD_RSP", $sformatf("addr=0x%03h got rsp=%b exp=%b", addr, it.rsp, exp_rsp))
  endtask
endclass

// 1. RAL Hardware Reset, RW Bit-Bash, & V3 Finite-Aperture SLVERR Sweep Sequence
class kws_v3_ral_verify_seq extends kws_v3_axil_rw_helper_seq;
  kws_v3_csr_reg_block reg_model;
  int unsigned ral_checks = 0;

  `uvm_object_utils(kws_v3_ral_verify_seq)
  function new(string name = "kws_v3_ral_verify_seq"); super.new(name); endfunction

  function void rchk(bit ok, string msg);
    ral_checks++;
    if (!ok) `uvm_error("V3_RAL_SEQ", msg)
  endfunction

  task body();
    uvm_status_e status;
    uvm_reg_data_t val;
    logic [31:0] rd;

    if (reg_model == null) `uvm_fatal("RAL_NULL", "reg_model handle is null")

    // A. Verify Hardware Reset Values via RAL Frontdoor
    reg_model.reg_abi2_version.read(status, val);
    rchk(status == UVM_IS_OK && val == 32'h0200_0000, "REG_VERSION reset == 0x02000000");

    reg_model.reg_irq_batch.read(status, val);
    rchk(status == UVM_IS_OK && val == 32'd10, "REG_IRQ_BATCH reset == 10");

    reg_model.reg_irq_timeout.read(status, val);
    rchk(status == UVM_IS_OK && val == 32'd0, "REG_IRQ_TIMEOUT reset == 0");

    reg_model.reg_ext_version.read(status, val);
    rchk(status == UVM_IS_OK && val == kws_soc_pkg::STR1_SESSION_ABI_VERSION, "CSR_VERSION == STR1 1.2");

    reg_model.reg_ext_hw_profile.read(status, val);
    rchk(status == UVM_IS_OK && val == kws_macro_profile_pkg::PROFILE_ID, "CSR_HW_PROFILE == N32/M4 (2)");

    reg_model.reg_ext_product_ver.read(status, val);
    rchk(status == UVM_IS_OK && val == kws_soc_pkg::PRODUCT_VERSION, "CSR_PRODUCT_VERSION == 0x00030000");

    // B. Bit-Bash RW Registers via RAL Frontdoor & Restore Defaults
    reg_model.reg_irq_batch.write(status, 32'h0000_0015);
    reg_model.reg_irq_batch.read(status, val);
    rchk(status == UVM_IS_OK && val == 32'h0000_0015, "REG_IRQ_BATCH RW 0x15");
    reg_model.reg_irq_batch.write(status, 32'd10);

    reg_model.reg_irq_timeout.write(status, 32'h0012_c000);
    reg_model.reg_irq_timeout.read(status, val);
    rchk(status == UVM_IS_OK && val == 32'h0012_c000, "REG_IRQ_TIMEOUT RW");
    reg_model.reg_irq_timeout.write(status, 32'd0);

    reg_model.reg_irq_enable.write(status, 32'h3);
    reg_model.reg_irq_enable.read(status, val);
    rchk(status == UVM_IS_OK && (val & 32'h3) == 32'h3, "REG_IRQ_ENABLE RW bits[1:0]");
    reg_model.reg_irq_enable.write(status, 32'h2);

    reg_model.reg_debug_ctrl.write(status, 32'h1);
    reg_model.reg_debug_ctrl.read(status, val);
    rchk(status == UVM_IS_OK && (val & 32'h1) == 32'h1, "REG_DEBUG_CTRL RW bit0");
    reg_model.reg_debug_ctrl.write(status, 32'h0);

    // C. Sweep Legacy Finite Aperture & Illegal/Unaligned Holes -> Expect SLVERR (2'b10)
    axil_write(m_sequencer, 12'h004, 32'd1, 4'hf, 2'b10); // Finite START rejected
    for (int a = 12'h018; a <= 12'h028; a += 4) begin
      axil_write(m_sequencer, a[11:0], 32'hdead_beef, 4'hf, 2'b10);
    end
    // Sample descriptor staging & program commit holes across [0x100..0x724]
    begin
      logic [11:0] blocked_addrs [$] = '{12'h100, 12'h240, 12'h6fc, 12'h700, 12'h704, 12'h714, 12'h724};
      foreach (blocked_addrs[i]) begin
        axil_write(m_sequencer, blocked_addrs[i], 32'h1234_5678, 4'hf, 2'b10);
        axil_read(m_sequencer, blocked_addrs[i], rd, 2'b10);
        ral_checks += 2;
      end
    end
    // Extended CSR unaligned & out-of-range write rejection
    axil_write(m_sequencer, 12'h902, 32'd0, 4'hf, 2'b10);
    axil_write(m_sequencer, 12'h978, 32'd0, 4'hf, 2'b10);
    axil_write(m_sequencer, 12'h904, 32'hffff_ffff, 4'hf, 2'b10); // Illegal CSR_MODEL_CONTROL cmd
    axil_write(m_sequencer, 12'h904, kws_soc_pkg::CSR_MODEL_BEGIN, 4'h3, 2'b10); // Partial WSTRB rejected
    ral_checks += 5;
  endtask
endclass

// 2. Model Portal Load & Publish Sequence (Full, Incomplete, Bad-SHA)
class kws_v3_model_portal_seq extends kws_v3_axil_rw_helper_seq;
  kws_v3_stream_fixture_obj fixture;
  bit incomplete_load = 1'b0;
  bit corrupt_sha     = 1'b0;

  `uvm_object_utils(kws_v3_model_portal_seq)
  function new(string name = "kws_v3_model_portal_seq"); super.new(name); endfunction

  task body();
    logic [31:0] rd;
    if (fixture == null) `uvm_fatal("PORTAL_NO_FIX", "fixture is null")

    axil_write(m_sequencer, 12'h800, 32'd1); // MODEL_CLEAR
    axil_write(m_sequencer, kws_soc_pkg::CSR_MODEL_CONTROL[11:0], kws_soc_pkg::CSR_MODEL_BEGIN);
    axil_write(m_sequencer, 12'h808, kws_soc_pkg::MODEL_ID);
    axil_write(m_sequencer, 12'h80c, kws_npu_abi2_pkg::NUMERIC_PROFILE_W8A8_SYM_RNE);
    axil_write(m_sequencer, 12'h810, kws_soc_pkg::MODEL_PARAMETER_RECORDS);
    axil_write(m_sequencer, 12'h814, kws_soc_pkg::MODEL_LUT_BYTES);
    axil_write(m_sequencer, 12'h828, 32'hf);

    for (int row = 0; row < (incomplete_load ? 6 : 512); row++) begin
      for (int bank = 0; bank < 4; bank++) begin
        int unsigned loc = row * 4 + bank;
        axil_write(m_sequencer, 12'h820, loc);
        axil_write(m_sequencer, 12'h824, fixture.weight_bank[bank][row]);
        axil_write(m_sequencer, 12'h82c, 32'd1);
        if (loc < kws_soc_pkg::MODEL_PARAMETER_RECORDS) begin
          axil_write(m_sequencer, 12'h830, loc);
          for (int j = 0; j < 4; j++)
            axil_write(m_sequencer, 12'h834 + j * 4, fixture.param_bank[bank][row][j*32+:32]);
          axil_write(m_sequencer, 12'h844, 32'd1);
        end
      end
    end

    if (!incomplete_load) begin
      for (int i = 0; i < kws_soc_pkg::MODEL_LUT_BYTES; i++) begin
        axil_write(m_sequencer, 12'h848, i);
        axil_write(m_sequencer, 12'h84c, {24'b0, fixture.lut_bytes[i]});
        axil_write(m_sequencer, 12'h850, 32'd1);
      end
      axil_write(m_sequencer, 12'h800, 32'd2); // Legacy MODEL_PUBLISH
    end

    for (int i = 0; i < 8; i++) begin
      logic [31:0] sw = kws_soc_pkg::MODEL_IMAGE_SHA256[i*32+:32];
      if (corrupt_sha && i == 0) sw = ~sw;
      axil_write(m_sequencer, kws_soc_pkg::CSR_IMAGE_SHA_BASE[11:0] + i * 4, sw);
    end

    if (incomplete_load || corrupt_sha) begin
      axil_write(m_sequencer, kws_soc_pkg::CSR_MODEL_CONTROL[11:0], kws_soc_pkg::CSR_MODEL_PUBLISH, 4'hf, 2'b10);
    end else begin
      axil_write(m_sequencer, kws_soc_pkg::CSR_MODEL_CONTROL[11:0], kws_soc_pkg::CSR_MODEL_PUBLISH, 4'hf, 2'b00);
      axil_read(m_sequencer, kws_soc_pkg::CSR_MODEL_STATUS[11:0], rd, 2'b00);
      if (!(rd[0] && rd[2]))
        `uvm_error("PORTAL_PUB", $sformatf("Expected published=1 & complete=1, got status=0x%08h", rd))
    end
  endtask
endclass

// 3. Coordinated STR1 Session Virtual Sequence (runs on kws_v3_virtual_sequencer)
class kws_v3_run_str1_vseq extends uvm_sequence #(uvm_sequence_item);
  `uvm_object_utils(kws_v3_run_str1_vseq)
  `uvm_declare_p_sequencer(kws_v3_virtual_sequencer)

  kws_v3_stream_fixture_obj fixture;
  kws_v3_session_collector  collector;
  kws_v3_l2_reactive_agent  l2_agent;

  logic [31:0] task_seq          = 32'd1;
  logic [31:0] task_id           = 32'd101;
  logic [31:0] generation        = 32'd1;
  logic [31:0] desc_generation   = 32'd1;
  logic [63:0] desc_addr         = 64'h1c01_0000;
  logic [63:0] ctrl_addr         = 64'h1c01_0080;
  logic [63:0] ring_addr         = 64'h1c01_1000;
  logic [31:0] ring_slots        = 32'd16;
  int unsigned num_samples       = 16800;
  logic [31:0] desc_sample_limit = 32'd16800;
  bit          selected_channel  = 1'b0;
  bit          high_half         = 1'b0;
  logic [31:0] i2s_clkcfg        = 32'd0;
  bit          corrupt_desc_magic= 1'b0;
  bit          corrupt_ctrl_seq  = 1'b0;

  // Fault / cancellation controls
  bit          expect_clean_stream = 1'b1;
  int unsigned exp_records         = 3;
  logic [31:0] exp_error           = kws_soc_pkg::ERR_NONE;
  bit          inject_abort        = 1'b0;
  bit          inject_quiesce      = 1'b0;
  bit          inject_reclaim      = 1'b0;
  bit          inject_soc_fault    = 1'b0;
  int unsigned cancel_delay_cycles = 120;
  bit          inject_i2s_fault    = 1'b0;
  int          i2s_fault_slot      = 80;
  bit          corrupt_i2s_seq     = 1'b0;
  int          corrupt_i2s_slot    = 40;
  bit          macro_random_stalls = 1'b0;
  int unsigned macro_stall_pct     = 20;
  bit          macro_b01_comp_err  = 1'b0;
  bit          macro_b01_prog_err  = 1'b0;
  bit          macro_delayed_err   = 1'b0;
  int unsigned macro_err_delay     = 15;

  function new(string name = "kws_v3_run_str1_vseq"); super.new(name); endfunction

  function void write_descriptor_and_control(abi2_uvm_byte_memory mem);
    logic [1023:0] d = '0;
    logic [63:0] ctrl0;
    d[kws_soc_pkg::DESC_W_MAGIC*32+:32]        = corrupt_desc_magic ? 32'hbad0_dead : kws_soc_pkg::DESC_MAGIC;
    d[kws_soc_pkg::DESC_W_VERSION*32+:32]      = kws_soc_pkg::STR1_SESSION_ABI_VERSION;
    d[kws_soc_pkg::DESC_W_BYTES*32+:32]        = kws_soc_pkg::DESC_BYTES;
    d[kws_soc_pkg::DESC_W_MODEL*32+:32]        = kws_soc_pkg::MODEL_ID;
    d[kws_soc_pkg::DESC_W_PROGRAM*32+:32]      = kws_soc_pkg::PROGRAM_ID;
    d[kws_soc_pkg::DESC_W_GENERATION*32+:32]   = desc_generation;
    d[kws_soc_pkg::DESC_W_SAMPLE_RATE*32+:32]  = kws_soc_pkg::SAMPLE_RATE;
    d[kws_soc_pkg::DESC_W_CHANNEL*32+:32]      = {31'b0, selected_channel};
    d[kws_soc_pkg::DESC_W_PCM_FORMAT*32+:32]   = high_half ? kws_soc_pkg::PCM_S16_HIGH : kws_soc_pkg::PCM_S16_LOW;
    d[kws_soc_pkg::DESC_W_RING_LO*32+:32]      = ring_addr[31:0];
    d[kws_soc_pkg::DESC_W_RING_SLOTS*32+:32]   = ring_slots;
    d[kws_soc_pkg::DESC_W_CONTROL_LO*32+:32]   = ctrl_addr[31:0];
    d[kws_soc_pkg::DESC_W_SAMPLE_LIMIT*32+:32] = desc_sample_limit;
    d[kws_soc_pkg::DESC_W_I2S_CLKCFG*32+:32]   = i2s_clkcfg;

    for (int b = 0; b < 128; b++)
      void'(mem.write_byte(desc_addr + b, d[b*8+:8]));

    for (int b = 0; b < 64; b++)
      void'(mem.write_byte(ctrl_addr + b, 8'h00));

    ctrl0 = {corrupt_ctrl_seq ? (task_seq + 32'd55) : task_seq, desc_generation};
    for (int b = 0; b < 8; b++)
      void'(mem.write_byte(ctrl_addr + b, ctrl0[b*8+:8]));
  endfunction

  task body();
    kws_v3_macro_item   mac_it;
    kws_v3_cu_task_item cu_it;
    kws_v3_i2s_item     i2s_it;

    p_sequencer.env_cfg.l2_cfg.active_ctrl_addr  = ctrl_addr;
    p_sequencer.env_cfg.l2_cfg.active_ring_addr  = ring_addr;
    p_sequencer.env_cfg.l2_cfg.active_ring_slots = ring_slots;

    write_descriptor_and_control(p_sequencer.env_cfg.l2_cfg.mem);
    if (l2_agent != null) begin
      if (l2_agent.drv != null) l2_agent.drv.arm_new_session(task_seq);
      l2_agent.mon.notify_new_session(task_seq);
    end
    if (collector != null) begin
      collector.register_session_plan(task_seq, expect_clean_stream, exp_records, exp_error, 1'b1, 0);
    end

    // 1. Arm Macro UVC
    mac_it = kws_v3_macro_item::type_id::create("mac_it");
    mac_it.enable_random_stalls    = macro_random_stalls;
    mac_it.stall_prob_pct          = macro_stall_pct;
    mac_it.arm_same_cycle_comp_err = macro_b01_comp_err;
    mac_it.arm_same_cycle_prog_err = macro_b01_prog_err;
    mac_it.arm_delayed_err         = macro_delayed_err;
    mac_it.err_after_computes      = macro_err_delay;
    mac_it.err_code                = 4'h7;
    start_item(mac_it, -1, p_sequencer.macro_seqr);
    finish_item(mac_it);

    // 2. Prepare CU Task & I2S Stream in parallel
    cu_it = kws_v3_cu_task_item::type_id::create("cu_it");
    cu_it.task_seq            = task_seq;
    cu_it.task_id             = task_id;
    cu_it.generation          = generation;
    cu_it.flags               = kws_soc_pkg::TASK_FLAG_STREAM;
    cu_it.audio_valid         = 1'b1;
    cu_it.desc_addr           = desc_addr;
    cu_it.desc_bytes          = kws_soc_pkg::DESC_BYTES;
    cu_it.resource_mask       = kws_soc_pkg::I2S_RESOURCE_MASK;
    cu_it.inject_abort        = inject_abort;
    cu_it.inject_quiesce      = inject_quiesce;
    cu_it.inject_reclaim      = inject_reclaim;
    cu_it.inject_soc_fault    = inject_soc_fault;
    cu_it.cancel_delay_cycles = cancel_delay_cycles;

    i2s_it = kws_v3_i2s_item::type_id::create("i2s_it");
    i2s_it.num_samples      = num_samples;
    i2s_it.selected_channel = selected_channel;
    i2s_it.high_half        = high_half;
    i2s_it.inject_i2s_fault = inject_i2s_fault;
    i2s_it.fault_at_slot    = i2s_fault_slot;
    i2s_it.corrupt_seq_tag  = corrupt_i2s_seq;
    i2s_it.corrupt_at_slot  = corrupt_i2s_slot;
    i2s_it.inter_slot_idle_max = 0;
    if (fixture != null) begin
      for (int k = 0; k < num_samples; k++)
        i2s_it.pcm_payload.push_back(fixture.pcm_samples[k]);
    end

    fork
      begin
        start_item(cu_it, -1, p_sequencer.cu_seqr);
        finish_item(cu_it);
      end
      begin
        start_item(i2s_it, -1, p_sequencer.i2s_seqr);
        finish_item(i2s_it);
      end
    join
  endtask
endclass
