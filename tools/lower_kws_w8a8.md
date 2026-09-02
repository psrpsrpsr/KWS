# W8A8 81→69 lowering

`lower_kws_w8a8.py` reads the canonical `hw_qat_integer_bundle` through
`w8a8_bundle_reader.py` and emits deterministic JSON IR. It does not allocate
SPAD/weight/parameter addresses, select NFU versus CIM, or encode the 128-bit
descriptor. Those decisions belong to the subsequent descriptor/parameter
compiler; the physical image packer only lays out already encoded payloads.

The lowering contract is intentionally narrow:

- accept the frozen 81-node BC-ResNet-1 graph and W8A8/RNE numeric contract;
- infer every activation shape from the manifest input and integer
  Conv/Pool/NCHW-broadcast formulas;
- fuse only the 12 reviewed temporal-convolution → SiLU-LUT pairs;
- retain each temporal result as a `TEMPORAL_PRE_LUT` micro-checkpoint;
- produce 69 descriptors, 44 barriers, 20 swaps, and set `last` only on d68;
- preserve complete graph-node → descriptor provenance and exact tensor names.
- emit ordered `parameter_bindings` for every component. Each binding freezes
  its semantic role, source tensor dtype/shape/axis, target record field, target
  order, and any required transformation;
- validate all Conv/SSN/Pool/RESADD/LUT parameter schemas, quantizer axes,
  symmetric ranges, positive finite scales, tensor dtypes/shapes, RESADD branch
  order, shift ranges, and SSN folded-offset INT64 bounds;
- convert dense OIHW weights to `[oc][tap_h][tap_w][ic]` and depthwise OIHW
  weights to `[tap_h][tap_w][channel]`. Raw OIHW concatenation is forbidden.
- audit the legacy file only as migration evidence for the frozen NFU
  dependency route.  `src/dst/aux`, zero bases, barriers and swaps must match
  the reviewed role schedule; legacy numeric flags and weight/parameter bases
  are never imported.

Compatibility descriptor names such as `*_bn_*` are retained solely to align
with the existing v1 full69 schedule. They are not evidence that ABI2 enables
the legacy `fuse_bn` bit; `operator_components` records the exact W8A8 graph
operations and `audit_v1_baseline()` explicitly does not import A24 numeric or
fusion flags.

Run the full local audit:

```powershell
python -B tools/lower_kws_w8a8.py `
  "E:\24212020150\kws soc\qualcomm-kws\bcresnet-main\artifacts\bcresnet_w8a8_v1" `
  --baseline-spec model/v1/specs/kws_nfu69.json `
  --golden-bundle "E:\24212020150\kws soc\qualcomm-kws\bcresnet-main\artifacts\bcresnet_w8a8_v1\golden" `
  --output build/w8a8_lowering_ir.json `
  --audit-report build/w8a8_lowering_attestation.json
```

The optional golden audit checks all 81 inferred CHW shapes against the golden
manifest's capture shapes without copying golden values into the IR. Tests run
with:

```powershell
python -B -m unittest -v tools.test_lower_kws_w8a8
```

When both migration audits are requested, `--audit-report` is mandatory. The
separate PASS attestation records the exact legacy baseline file SHA256, exact
canonical and golden manifest SHA256 values, canonical bundle hash, and compact
IR hash. It is intentionally not embedded in the IR: IR bytes depend only on
the canonical bundle, while local audit paths and evidence remain separate.
