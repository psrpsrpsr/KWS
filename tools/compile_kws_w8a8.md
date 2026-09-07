# BC-ResNet W8A8 ABI-2 69-op hybrid program compiler

`compile_kws_w8a8.py` is the model-specific compiler between the reviewed
81-node lowering IR and the generic ABI-2 banked-image packer.  Its production
output is the frozen **69-descriptor dense-CIM hybrid program**.  Dense
`CONV2D`/`PWCONV`/`FC` descriptors are assigned to Macro-CIM; depthwise,
pooling and residual descriptors remain on the NFU.  There is no silent dense
fallback to NFU.

## Trusted inputs and production gate

All four conditions below must pass in one invocation:

1. `w8a8_bundle_reader.load_bundle()` validates the canonical bundle manifest,
   every tensor's dtype/shape/size/SHA-256, and the aggregate bundle hash.
2. The compiler calls `lower_kws_w8a8.lower_bundle()` itself.  Any separately
   supplied IR object must have exactly the same sorted compact canonical JSON
   bytes.  A changed schedule or re-ordered parameter binding is rejected.
3. The legacy `model/v1/specs/kws_nfu69.json` is audited and may contribute only
   `src/dst/aux` and zero `src_base/dst_base`.  Barrier/swap/last are copied
   from the exact lowering IR and merely cross-checked by the audit.  Legacy
   role routing is independently frozen and rechecked in the compiler.  A24 fusion flags, weights,
   parameters, `weight_base`, `param_base`, and `expected_raw` are never used.
4. The 81-capture golden bundle must pass the lowering shape/provenance audit.
   The resulting production attestation SHA-256 is embedded in the image
   metadata and in the external report.

At compiler entry, canonical and golden bundles are independently reloaded
from their roots.  The complete manifest tree, tensor-record list, and every
in-memory payload byte are compared with that authenticated reload; the exact
manifest is also checked against `manifest.sha256`.  Compilation then uses
only this new private bundle snapshot.  This rejects post-load nested-graph or
payload mutation and disk replacement after `load_bundle()`; later provenance
fields reuse the snapshot SHA rather than relabeling an already compiled graph
with a late read.
The lowering audit's absolute `baseline_path` is removed from the compiler
attestation and replaced by a stable role name.  Exact baseline bytes remain
bound by SHA-256, so relocating identical inputs cannot change the image.
The embedded attestation object is hashed as sorted compact UTF-8 JSON plus one
LF, and that encoding string is recorded beside the digest; a consumer can
therefore recompute it directly from `program_report.json` without a hidden
pretty-printed side file.

The compiler also binds the canonical bundle SHA, exact source-manifest SHA,
compact lowering-IR SHA, baseline-file SHA, golden-bundle/manifest SHA,
generated ABI schema SHA, and compiler-source SHA.
The metadata also freezes the generated `OUTPUT_MATH_VERSION`, so RTL and the
packed reference cannot silently use a different RNE/operator-output contract.

## Compilation and allocation

### Descriptors

- Exactly 69 descriptors are emitted: 19 dense descriptors use `engine=CIM`
  (`1 CONV2D + 17 PWCONV + 1 FC`) and the remaining 50 use `engine=NFU`
  (`25 DWCONV + 12 AVGPOOL_H + 12 RESADD + 1 GAP_W`).
- Geometry, operator attributes, ReLU/SSN/SiLU fusion, residual branch count,
  and all numeric parameters come from the strict W8A8 graph/IR.
- The control schedule contains 44 barriers, 20 swaps, and only descriptor 68
  has `last=1`.
- The role routing is fixed as follows:

| Role | Source | Destination | Auxiliary |
|---|---|---|---|
| head / transition / spatial / classifier DW/PW | ACT_SRC | ACT_DST | ACT_SRC |
| frequency pool | ACT_DST | F1_P0 | ACT_SRC |
| temporal + SiLU | F1_P0 | F1_P1 | ACT_SRC |
| pointwise | F1_P1 | F1_P0 | ACT_SRC |
| residual | ACT_DST | ACT_DST | F1_P0 |
| classifier GAP | ACT_SRC | F1_P0 | ACT_SRC |
| classifier FC | F1_P0 | ACT_DST | ACT_SRC |

All source/destination bases are zero.  Fresh weight and parameter bases are
allocated by this compiler.

### Weights

Raw OIHW concatenation is forbidden.  For every weighted descriptor the
compiler applies the generated ABI helper and independently compares its bytes
with `materialize_logical_weight_bytes()`:

- dense: source `[oc][ic][kh][kw]` to logical `[oc][kh][kw][ic]`;
- depthwise: source `[channel][1][kh][kw]` to logical `[kh][kw][channel]`.

CONV2D/PWCONV/FC bases are aligned to 16 bytes and DWCONV bases to 4 bytes.
The canonical model contains 6,804 source W8 bytes; 60 alignment bytes produce
the 6,864-byte logical image.  W8 value `-128` and any span beyond 8,192 bytes
are rejected.

### Typed parameter programs

Global record `i` maps to `bank=i mod 4, row=i div 4`.  Zero padding is added
before each program so every `OP_HEADER` satisfies `index mod 4 = 3`.

| Operator | Contiguous body after OP_HEADER |
|---|---|
| normal CONV/PW/DW/FC | one `AFFINE_OC` per output channel |
| temporal + SiLU | `AFFINE_OC[Cout]`, then one `LUT_META` |
| spatial DW + SSN | exactly `SSN_CG[5][Cout]`, group-major |
| AVGPOOL_H / GAP_W | one `SCALE` |
| RESADD | two or three `SCALE` records in graph-input/branch-ID order |

For SSN, the compiler transposes source `[channel][group]` into ABI
`[group][channel]` and computes

```text
offset_prime = offset + bias * multiplier
```

with signed-INT64 overflow rejection.  The complete program contains 1,481
body records, 69 headers, and 150 alignment records: **1,700/2,048 records**.
This is intentionally larger than the old 1,621-record A24 layout because ABI-2
has typed per-op headers and mandatory bank alignment.

### LUT backing

The twelve fused temporal descriptors allocate LUT IDs 0 through 11 in
descriptor order.  Each exact source table contributes 256 bytes, filling the
3,072-byte LUT backing.  ABI-2 still lists the `lut_hash32` algorithm as an open
item, so the only non-invented encoding is zero; full SHA-256 values are stored
in canonical metadata and the program report.

## Numeric safety proof

Compilation is rejected before image construction if a conservative interval
exceeds ACC32 or signed INT64.  The report contains a bound for every
descriptor and, for weighted operators, every output channel (and every SSN
group):

- actual W8 weights are used with independent A8 input interval `[-128,127]`;
- normal convolution adds bias before multiplying by signed M32;
- SSN MAC does not add bias; its numerator is
  `accumulator * multiplier + offset_prime`;
- pool MAC sums `divisor` A8 values.  The exported multiplier already includes
  the averaging ratio, so `divisor` is window metadata and hardware must not
  divide a second time;
- RESADD chooses `common_shift=max(S_i)`, left-aligns each branch numerator,
  sums in INT64, and applies RNE exactly once;
- a temporal convolution is requantized and saturated to A8 before its LUT.

For the current canonical bundle, the all-program maxima are 23 required signed
bits for ACC32 and 54 required signed bits for the post numerator.  These are
compiler-generated facts, not hand-entered acceptance values.

## Command line and outputs

Model and program IDs are deliberately required rather than guessed:

```powershell
$env:KWS_W8A8_BUNDLE_DIR = "C:\models\bcresnet_w8a8_v1"
python tools/compile_kws_w8a8.py `
  --bundle "$env:KWS_W8A8_BUNDLE_DIR" `
  --golden-bundle "$env:KWS_W8A8_BUNDLE_DIR\golden" `
  --baseline-spec model/v1/specs/kws_nfu69.json `
  --model-id 0x4b575369 `
  --program-id 0x4b571069 `
  --out-dir build/w8a8_program
```

The output directory receives:

- `model_image.bin`: complete fixed-capacity ABI-2 banked image;
- `manifest.json`: exact canonical sidecar bound by the image header;
- `program_report.json`: source/audit/schema hashes, final image/manifest
  hashes, every allocation, and all numeric bounds.

Existing output is rejected unless `--force` is explicit.  All three payloads
are first written to unique temporary files, flushed and `fsync`'ed, then each
named file is atomically replaced.  This guarantees no partial individual
file, but the three replacements are not a filesystem transaction: a crash
between replacements can expose mixed generations.  Consumers must therefore
verify the report's image/manifest hashes (and the manifest hash stored in the
image header); a transactional directory-generation protocol remains future
loader work.  Finally, the generic packer and generated
ABI validator reconstruct every descriptor, parameter program, weight span,
LUT range, section hash, used-prefix, and zero tail.

## Verification

```powershell
python tools/test_compile_kws_w8a8.py
```

The test suite contains synthetic weight-layout and interval known-answer
tests.  When the local canonical/golden bundles are available it additionally
compiles the real network, validates all 69 typed programs, checks the exact
69/44/20/12 and 6804/6864/1700/3072 invariants, recompiles for determinism,
round-trips the final image, pins canonical/golden bundle and generated
weight/parameter/LUT SHA-256 values, checks relocation determinism and
three-file output behavior, and proves that nested manifest mutation, forged
schedule routing, or re-ordered bindings fail closed.
