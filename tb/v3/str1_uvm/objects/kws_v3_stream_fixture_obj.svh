// =============================================================================
// UVM Object: Immutable Frozen Model & Stream Golden Fixture Container.
// Never placed in component tree; never reads DUT state or DMA writes.
// Supports both ungated dense streams (VB31) and sparse quiet-gated streams (VQ04).
// =============================================================================

class kws_v3_stream_fixture_obj extends uvm_object;
  string       fixture_dir;
  logic [31:0] weight_bank [4][512];
  logic [127:0] param_bank [4][512];
  logic [7:0]  lut_bytes   [3072];
  logic [15:0] pcm_samples [65536];
  logic [7:0]  gold_logits [8192];
  logic [31:0] gold_frames [512];
  logic        gold_startup[512];
  bit          has_explicit_frames = 1'b0;
  int unsigned total_pcm_samples   = 0;
  int unsigned total_gold_records  = 0;

  `uvm_object_utils(kws_v3_stream_fixture_obj)

  function new(string name = "kws_v3_stream_fixture_obj");
    super.new(name);
  endfunction

  function void load_from_dir(string dir_path, int unsigned pcm_count = 20000, int unsigned rec_count = 25);
    string p;
    int fd;
    fixture_dir = dir_path;
    total_pcm_samples  = pcm_count;
    total_gold_records = rec_count;

    for (int b = 0; b < 4; b++) begin
      for (int r = 0; r < 512; r++) begin
        weight_bank[b][r] = '0;
        param_bank[b][r]  = '0;
      end
    end
    for (int i = 0; i < 3072; i++)  lut_bytes[i]   = '0;
    for (int i = 0; i < 65536; i++) pcm_samples[i] = '0;
    for (int i = 0; i < 8192; i++)  gold_logits[i] = '0;

    begin
      logic [31:0]  tmp_w [512];
      logic [127:0] tmp_p [512];
      for (int b = 0; b < 4; b++) begin
        p = $sformatf("%s/model/weight_bank%0d.mem", dir_path, b);
        $readmemh(p, tmp_w);
        for (int r = 0; r < 512; r++) weight_bank[b][r] = tmp_w[r];
        p = $sformatf("%s/model/param_bank%0d.mem", dir_path, b);
        $readmemh(p, tmp_p);
        for (int r = 0; r < 512; r++) param_bank[b][r] = tmp_p[r];
      end
    end

    p = $sformatf("%s/model/lut.mem", dir_path);
    fd = $fopen(p, "r");
    if (fd != 0) begin
      $fclose(fd);
      $readmemh(p, lut_bytes);
    end

    p = $sformatf("%s/pcm_fixture/pcm.mem", dir_path);
    fd = $fopen(p, "r");
    if (fd != 0) begin
      $fclose(fd);
      $readmemh(p, pcm_samples);
    end else begin
      p = $sformatf("%s/quiet_pcm_samples.mem", dir_path);
      fd = $fopen(p, "r");
      if (fd != 0) begin
        $fclose(fd);
        $readmemh(p, pcm_samples);
      end else begin
        p = $sformatf("%s/pcm.mem", dir_path);
        $readmemh(p, pcm_samples);
      end
    end

    p = $sformatf("%s/pcm_fixture/logits.mem", dir_path);
    fd = $fopen(p, "r");
    if (fd != 0) begin
      $fclose(fd);
      $readmemh(p, gold_logits);
    end else begin
      p = $sformatf("%s/quiet_pcm_logits.mem", dir_path);
      fd = $fopen(p, "r");
      if (fd != 0) begin
        $fclose(fd);
        $readmemh(p, gold_logits);
      end else begin
        p = $sformatf("%s/logits.mem", dir_path);
        $readmemh(p, gold_logits);
      end
    end

    // Optional sparse quiet-stream frame/startup tables (e.g. VQ04 229 records)
    p = $sformatf("%s/quiet_pcm_windows.mem", dir_path);
    fd = $fopen(p, "r");
    if (fd != 0) begin
      logic [7:0] st_tmp [512];
      $fclose(fd);
      has_explicit_frames = 1'b1;
      $readmemh(p, gold_frames);
      p = $sformatf("%s/quiet_pcm_startup.mem", dir_path);
      fd = $fopen(p, "r");
      if (fd != 0) begin
        $fclose(fd);
        $readmemh(p, st_tmp);
        for (int r = 0; r < 512; r++) gold_startup[r] = st_tmp[r][0];
      end
    end else begin
      p = $sformatf("%s/pcm_fixture/window_end.mem", dir_path);
      fd = $fopen(p, "r");
      if (fd != 0) begin
        $fclose(fd);
        has_explicit_frames = 1'b1;
        $readmemh(p, gold_frames);
        p = $sformatf("%s/pcm_fixture/startup.mem", dir_path);
        fd = $fopen(p, "r");
        if (fd != 0) begin
          $fclose(fd);
          $readmemh(p, gold_startup);
        end
      end else begin
        has_explicit_frames = 1'b0;
        for (int r = 0; r < 512; r++) begin
          gold_frames[r]  = 32'd100 + r;
          gold_startup[r] = (32'd100 + r) < 32'd216;
        end
      end
    end
  endfunction

  // Compute number of STR1 records emitted for a clean dense ungated stream of N PCM samples
  // Continuous FE frame n requires (160*n + 240) samples (e.g. 48000 -> 299 frames -> 199 records).
  static function int unsigned dense_records_for_samples(int unsigned n_samples);
    int total_fe_frames;
    if (n_samples < 240) return 0;
    total_fe_frames = 1 + ((n_samples - 240) / 160);
    if (total_fe_frames <= 100) return 0;
    return total_fe_frames - 100;
  endfunction
endclass
