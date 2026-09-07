# ABI2/W8A8 RTL fixture exporter

`export_kws_w8a8_rtl_fixture.py` converts one signed packed program and one
sample from its bound integer-golden bundle into files that an RTL testbench
can load with `$readmemh`.  This is an export boundary, not another model
compiler: it imports neither the QAT checkpoint nor the lowering/compiler
objects.

Before producing bytes, the tool:

1. calls the generic `gen_npu_image_v2.validate_image()` path, which checks the
   image header, exact sidecar binding, section hashes and sizes, all 69
   descriptors, weight/parameter addressing and typed parameter programs;
2. calls `w8a8_bundle_reader.load_bundle()`, which checks the golden manifest,
   every tensor shape/dtype/size/SHA-256 and the aggregate bundle SHA-256;
3. requires the golden bundle and exact golden-manifest hashes to equal those
   embedded in the final image metadata;
4. requires the descriptor-to-node map to cover nodes 0 through 80 exactly
   once, yielding 69 post-descriptor tensors and 12 fused pre-LUT tensors.

## Usage

```powershell
$env:KWS_W8A8_BUNDLE_DIR = "C:\models\bcresnet_w8a8_v1"
python -B tools/export_kws_w8a8_rtl_fixture.py `
  --image build/w8a8_program/model_image.bin `
  --manifest build/w8a8_program/manifest.json `
  --golden-bundle "$env:KWS_W8A8_BUNDLE_DIR\golden" `
  --sample-index 0 `
  --out-dir build/w8a8_rtl_fixture_s0
```

An existing named output is not overwritten by default.  Use `--force` to
atomically replace each named file, or `--check` to regenerate everything in
memory and compare an existing fixture byte-for-byte without writing it:

```powershell
python -B tools/export_kws_w8a8_rtl_fixture.py `
  --image build/w8a8_program/model_image.bin `
  --manifest build/w8a8_program/manifest.json `
  --golden-bundle "$env:KWS_W8A8_BUNDLE_DIR\golden" `
  --sample-index 0 `
  --out-dir build/w8a8_rtl_fixture_s0 `
  --check
```

Each file replacement is temporary-file + flush + `fsync` + `os.replace`
atomic.  A collection of replacements is not a cross-file filesystem
transaction; consumers must verify `fixture_manifest.sha256` before loading a
fixture.

## Output contract

| File | `$readmemh` element | Contents |
|---|---:|---|
| `descriptors.mem` | 128 bit | 69 ABI2 descriptors |
| `weight_bank0.mem` ... `weight_bank3.mem` | 32 bit | four complete physical 2-KiB weight banks, including checked zero tails |
| `param_bank0.mem` ... `param_bank3.mem` | 128 bit | four complete physical 8-KiB parameter banks |
| `lut.mem` | 8 bit | 3,072-byte SiLU LUT backing |
| `input_whc.mem` | 8 bit | selected signed-A8 input sample |
| `golden_post_descriptor_whc.mem` | 8 bit | concatenated output after every descriptor |
| `post_descriptor_index.json` | JSON | 69 offsets, sizes, shapes, source names and hashes |
| `golden_pre_lut_whc.mem` | 8 bit | concatenated A8 values immediately before each fused LUT |
| `pre_lut_index.json` | JSON | 12 pre-LUT offsets and provenance records |
| `fixture_manifest.json` | JSON | source hashes, section hashes, layout contract and exact output-file hashes |
| `fixture_manifest.sha256` | text | SHA-256 of the exact fixture manifest bytes |

Multi-byte memory words are printed as the numeric value of the physical
little-endian bytes, so a byte sequence `01 02 03 04` becomes the 32-bit line
`04030201`.  Signed A8 data is emitted as its two's-complement byte (`-1` is
`ff`).

### NCHW to WHC rule

Golden tensors are stored as contiguous `[N,C,H,W]`.  After selecting one
sample, every tensor is transposed to `[W,H,C]` and flattened in C order:

```text
for w:
  for h:
    for c:       # fastest-changing index
      emit input[n,c,h,w]
```

Thus the byte stream uses W-major spatial positions and C-fastest values.  An
index entry records both `[1,C,H,W]` and `[W,H,C]`, byte/element offset,
element count, SHA-256 of the exported WHC segment and SHA-256 of the source
sample in NCHW order.  Because each value is one byte, byte and element offsets
are identical.

For the current sample-0 hybrid image, the streams contain 4,040 input values,
418,588 post-descriptor values and 18,584 pre-LUT values.  The deterministic
fixture-manifest SHA-256 is
`098e20beedf1438b064c19b208370592e2ec4a6ff72fc5c31c3334d702785d22`.

## Tests

```powershell
python -B -m unittest -v tools.test_export_kws_w8a8_rtl_fixture
```

The dependency-free unit tests always run.  When the local signed hybrid image
and real golden bundle are present, integration tests additionally freeze the
source and fixture hashes, prove the 69 + 12 mapping covers all 81 graph nodes,
check all memory depths and exercise export followed by read-only `--check`.
