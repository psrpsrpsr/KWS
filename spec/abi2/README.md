# KWS-NPU W8A8 ABI 2 schema

Current wrapper/software decisions (D01-D12, approved through 2026-09-20):
[Interface contract spec MD](abi2_interface_contract_spec.md) and
[same-version PDF](../../output/pdf/abi2_interface_contract_spec_v1_6.pdf).
This supplements the binary schema; it does not freeze the provisional model
portal or change generated bindings. Read it alongside the architecture guide.

`kws_npu_abi2.json` is the single hand-maintained source for the W8A8
software/RTL binary contract.  The current schema revision is an evolution
counter for the generator and is not a substitute for a binary ABI version.
Changing a frozen binary field requires the appropriate ABI major/minor
review; it must not be hidden behind a schema-revision increment.

The schema is independent from the existing A24 v1.2 implementation.  Nothing
in this directory changes the active RTL package, v1 image generator, or test
bench.  Integration must be a separate reviewed step.

## Generate and verify

From the repository root:

```powershell
python tools/abi2/gen_abi2.py
python tools/abi2/gen_abi2.py --check
python tools/abi2/test_abi2.py
```

The generator validates byte/bit coverage, enum widths, numeric-profile
selection, CRC parameters, descriptor compatibility, and parameter-record
layouts before writing:

- `generated/abi2/kws_npu_abi2.py`: constants plus image-header, section,
  descriptor, typed-record and address-mapping pack/unpack helpers, complete
  image validation, and typed parameter-program validation;
- `generated/abi2/kws_npu_abi2_pkg.sv`: standalone SystemVerilog package;
- `generated/abi2/kws_npu_abi2.h`: standalone firmware/driver C header.

Every generated binding embeds the SHA-256 of the exact source JSON.  CI should
run `--check`; a mismatch means someone changed the schema without regenerating
all language views.

## First production storage policy

ABI 2 uses fixed-size, zero-padded constant-memory sections:

| Section | Per-bank payload |
|---|---:|
| Weight bank 0--3 | 2,048 bytes each |
| Parameter bank 0--3 | 8,192 bytes each |
| LUT backing | 3,072 bytes total |

The descriptor section alone is a used prefix of `descriptor_count * 16`
bytes.  Fixed-capacity constant sections make loader bounds deterministic and
guarantee that unused SRAM tails are zero rather than stale model data.  A
future compact-image representation would require an explicit, separately
versioned profile.

Global parameter record `i` maps to `bank=i mod 4, row=i div 4`.  Every
`OP_HEADER` is placed at `i mod 4 = 3`; consequently the first contiguous body
record begins in bank 0.  Header validation includes `body_count`, so the
complete header/body range must remain within 2,048 records.  `SSN_CG` bodies
use exactly five groups in group-major `[g][c]` ordering, with the folded value
`offset_prime = offset + bias * multiplier` rejected if it exceeds signed
INT64.

A logical weight byte address maps as `row=address>>4`,
`bank=(address>>2)&3`, `byte=address&3`.  CONV2D/PWCONV/FC bases are 16-byte
aligned and DWCONV bases are 4-byte aligned.  Six mapping KATs are emitted in
all three language bindings.  Logical dense weights are transposed from source
OIHW to target `[oc][tap_h][tap_w][ic]`; depthwise source
`[channel][1][kh][kw]` is transposed to `[tap_h][tap_w][channel]`.  The Python
binding provides both packers and 3x3 transpose KATs, while C and SV publish
the corresponding layout IDs.

`validate_image()` requires the exact canonical manifest bytes and treats its
`section_used_bytes` as authoritative; an optional explicit map must match it
exactly.  It verifies header/table/section hashes, fixed section lengths,
4/16/256-byte used-length alignment, zero tails, every descriptor, and rejects
W8 `-128`.
Canonical manifests are compact lexicographically sorted UTF-8 JSON with no
NaN, no CR, and exactly one final LF; the header stores
`SHA-256(exact_bytes)[0:16]`.  The image gate also mirrors production opcode
geometry/flag checks, proves per-bank A8 footprints and logical/physical weight
spans, reconstructs 2,048 global parameter records from four bank sections,
and applies `validate_parameter_program()` to every descriptor.  Typed program
checks cover OP_HEADER placement/body bounds, ptype order, zero flags,
`RESADD=2+has_shortcut` branches, SCALE and LUT rules.  SiLU and bias are
weighted-affine-only and are disabled when SSN is selected; a SiLU body ends
in one `LUT_META`, whose complete 256-byte range must fit the manifest's LUT
used-prefix.  Non-SiLU headers carry `lut_id=0`.  Only the final descriptor may
carry `last`.

## Normative output math (version 1)

Schema revision 7 freezes output math without changing the ABI 2.0 binary
layout. Signed RNE first operates on `abs(numerator)`: it forms quotient and
remainder, increments for greater-than-half or exact-half with an odd
quotient, then restores the original sign. Shifts are 0--63; shift zero is
the identity. ACC32 and INT64 overflow must be rejected by the image
compiler/loader before execution, and runtime arithmetic must never wrap.

Ordinary CONV2D/PWCONV/DWCONV/FC adds bias to the A8xW8 MAC sum, multiplies by
a nonnegative AFFINE multiplier, performs one signed RNE, applies optional
ReLU, then saturates to A8. SSN MAC does not add bias: the compiler folds it
into `offset_prime=offset+bias*multiplier`; SSN keeps a signed multiplier,
selects `min(floor(h*5/hout),4)`, performs one RNE, optional ReLU and A8
saturation.

RESADD branch IDs are physical contracts: branch 0 is `aux_sel+src_base` from
F1 with H=1 broadcast over H, branch 1 is the full-H
`src_sel+src_base` tensor, and optional branch 2 is the full-H prior shortcut
at `ACT_SRC+src_base`. Its common shift is `max(Si)` and the aligned numerator
is `sum(ai*Mi << (Scommon-Si))`; rounding happens once after the sum. RESADD
divisors are one.

AVGPOOL_H/GAP_W first sum the pool elements. The SCALE multiplier already
encodes the complete `Sin/(divisor*Sout)` factor; `divisor` is positive audit
metadata and causes no second runtime division. The audit value must equal
`hin` for AVGPOOL_H and `width` for GAP_W. SiLU uses an explicit A8
micro-boundary: ordinary requantization saturates to `pre_lut`, LUT address is
`pre_lut+128`, and the signed A8 LUT result is final with no second requantize.
COPY is bit-exact A8 and therefore carries no arithmetic fuse flags, including
ReLU.

The generated Python binding supplies executable scalar helpers and KATs for
all these paths. The C and SystemVerilog bindings publish output-math version,
width/range constants and signed-RNE KAT constants so firmware and RTL CI can
lock the same contract.

## Frozen versus still open

The schema's `frozen_items` array lists the reviewed layout and numeric
contract, including W8A8 profile `0x02`, ACC32/M32/INT64/RNE, header/section
layout, preserved descriptor bit positions, capacity-checked A8-entry
addressing, weight/parameter physical mappings, typed-record positions,
canonical manifest bytes and the full-capacity section policy.

The `open_items` array is normative too: nonzero section/record flag meanings,
metadata and trace-section payloads, `lut_hash32`, ID allocation, stride-W2 and
ACC24 proof linkage have not been invented by the generator.  ABI 2.0 requires
all currently reserved flags to remain zero.  Packer/RTL integration must
complete a spec review before assigning them.
