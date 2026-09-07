# Packed KWS W8A8 program signoff

`verify_kws_w8a8_program.py` is the independent, read-only numerical signoff
gate for a final ABI-2 KWS program image.  It deliberately does **not** accept
the canonical checkpoint, lowering IR, legacy 69-op schedule, or any compiler
object.

## Inputs and trust boundary

The model under test is reconstructed exclusively by
`PackedProgram.from_files(model_image.bin, manifest.json)`.  This validates the
hash-bound image, decodes physical weight/parameter/LUT banks, and executes the
69 hybrid descriptors (19 dense Macro-CIM and 50 NFU).  The golden bundle is loaded by the strict bundle reader
and is used only for:

- the eight NCHW A8 input tensors;
- the 81 expected A8 node-boundary tensors.

The image's own canonical metadata supplies the descriptor-to-graph mapping.
The verifier requires exactly 69 post-descriptor boundaries and 12 fused
pre-LUT boundaries, covering graph nodes `0..80` once and in order.  Therefore
each invocation performs `8 * (69 + 12) = 648` exact dtype/shape/value
comparisons.  It continues after the first numerical difference so the report
still records the full comparison count, while retaining only the earliest
failure in execution order.

## Command

From the repository root:

```powershell
$env:KWS_W8A8_BUNDLE_DIR = "C:\models\bcresnet_w8a8_v1"
python -B tools/verify_kws_w8a8_program.py `
  --image build/w8a8_program/model_image.bin `
  --manifest build/w8a8_program/manifest.json `
  --golden-bundle "$env:KWS_W8A8_BUNDLE_DIR\golden" `
  --report build/w8a8_program/verification_report.json
```

The report destination may sit beside the packed image, but it may not alias
either packed input or reside inside the golden bundle.

## Report contract

The report format is `kws_w8a8_packed_image_signoff`, version 1.  It is sorted,
compact, UTF-8 canonical JSON with exactly one trailing LF.  It contains:

- exact SHA-256 and byte counts for `model_image.bin` and its manifest;
- the golden aggregate bundle SHA-256 and exact golden manifest SHA-256;
- model/program IDs and descriptor count decoded from the image;
- sample/check counts and the actual post/pre-LUT comparison totals;
- `first_mismatch`, which is `null` on success and otherwise identifies the
  sample, descriptor, checkpoint, graph node, oracle tensor, coordinate, and
  actual/expected value;
- actual and golden final-logits SHA-256 for every sample.

The report is first written to an exclusive temporary file, flushed and
`fsync`'d, then installed with `os.replace`.  A failed replacement leaves an
older report intact and removes the temporary file.  Numerical mismatch and
input/execution errors also produce an atomic report.

Exit status:

- `0`: all 648 comparisons passed;
- `1`: one or more tensor comparisons failed;
- `2`: input, image, golden, mapping, or execution validation failed;
- `3`: the report itself could not be atomically written.

## Tests

```powershell
python -B -m unittest -v tools.test_verify_kws_w8a8_program
```

Synthetic tests cover PASS, a deterministic numerical first mismatch, malformed
image handling, protected input destinations, and interrupted atomic replace.
When the local production artifacts are present, the suite also runs the real
eight-sample/81-boundary signoff and a one-bit image-tamper rejection test.
