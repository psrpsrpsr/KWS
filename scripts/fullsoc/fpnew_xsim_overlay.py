"""Opt-in XSim analysis overlay for fpnew's format helper lookup syntax.

Only a compile runner's isolated ``source`` snapshot may be changed. Production
fpnew and all FP encodings/features stay untouched. Equivalence is restricted
to the six legal fp_format_e values, whose declarations and encoding rows must
match the audited upstream table. This is not native-tool or FPU signoff.
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import re

EXPECTED = {
    "FP32": (0, 8, 23), "FP64": (1, 11, 52), "FP16": (2, 5, 10),
    "FP8": (3, 5, 2), "FP16ALT": (4, 8, 7), "FP8ALT": (5, 4, 3),
}
ORIGINAL_BODIES = {
    "fp_width": "return FP_ENCODINGS[fmt].exp_bits + FP_ENCODINGS[fmt].man_bits + 1;",
    "exp_bits": "return FP_ENCODINGS[fmt].exp_bits;",
    "man_bits": "return FP_ENCODINGS[fmt].man_bits;",
    "bias": "return unsigned'(2**(FP_ENCODINGS[fmt].exp_bits-1)-1);",
}


def sha(data):
    return hashlib.sha256(data).hexdigest()


def uncomment(text):
    return re.sub(r"//[^\r\n]*", "", text)


def parse_encodings(source):
    """Fail closed if enums, struct layout, table size or any row changes."""
    text = uncomment(source)
    if not re.search(r"NUM_FP_FORMATS\s*=\s*6\s*;", text):
        raise ValueError("Unsupported NUM_FP_FORMATS; expected exactly six")
    struct = re.search(r"typedef\s+struct\s+packed\s*\{(.*?)\}\s*fp_encoding_t\s*;", text, re.S)
    if not struct or " ".join(struct[1].split()) != "int unsigned exp_bits; int unsigned man_bits;":
        raise ValueError("Unexpected fp_encoding_t layout")
    enum = re.search(r"typedef\s+enum\s+logic\s*\[FP_FORMAT_BITS-1:0\]\s*\{(.*?)\}\s*fp_format_e\s*;", text, re.S)
    if not enum:
        raise ValueError("fp_format_e enum not found")
    declarations = re.findall(r"(FP\w+)\s*=\s*'d(\d+)", enum[1])
    enum_rest = re.sub(r"FP\w+\s*=\s*'d\d+", "", enum[1])
    if re.sub(r"[\s,]", "", enum_rest) or declarations != [(name, str(row[0])) for name, row in EXPECTED.items()]:
        raise ValueError("fp_format_e enum encodings changed")
    table = re.search(r"localparam\s+fp_encoding_t\s*\[0:NUM_FP_FORMATS-1\]\s+FP_ENCODINGS\s*=\s*'\{(.*?)\};", text, re.S)
    if not table:
        raise ValueError("FP_ENCODINGS table not found")
    rows = re.findall(r"'\{\s*(\d+)\s*,\s*(\d+)\s*\}", table[1])
    table_rest = re.sub(r"'\{\s*\d+\s*,\s*\d+\s*\}", "", table[1])
    if re.sub(r"[\s,]", "", table_rest) or len(rows) != 6:
        raise ValueError("Unsupported FP_ENCODINGS row syntax/count")
    parsed = {}
    for (name, (index, expected_exp, expected_man)), (exp, man) in zip(EXPECTED.items(), rows):
        exp, man = int(exp), int(man)
        if (exp, man) != (expected_exp, expected_man):
            raise ValueError(f"FP_ENCODINGS changed for {name}: {(exp, man)}")
        parsed[name] = {"enum": index, "exp_bits": exp, "man_bits": man,
                        "fp_width": exp + man + 1, "bias": 2 ** (exp - 1) - 1}
    return parsed


def render_overlay(original):
    source = original.decode("utf-8")
    formats = parse_encodings(source)
    newline = "\r\n" if original.count(b"\r\n") == original.count(b"\n") else "\n"
    replacements = []
    pattern = r"(function automatic int unsigned (fp_width|exp_bits|man_bits|bias)\(fp_format_e fmt\);)(.*?)(  endfunction)"

    def replace(match):
        name = match[2]
        if " ".join(uncomment(match[3]).split()) != ORIGINAL_BODIES[name]:
            raise ValueError(f"Unexpected original helper body: {name}")
        lines = ["", "    // Analysis-only lookup: values derived from the unchanged FP_ENCODINGS table.", "    case (fmt)"]
        for fmt, row in formats.items():
            lines.append(f"      {fmt}: return 32'd{row[name]};")
        lines += ["      default: return 'x; // Invalid/unknown fmt is outside the equivalence premise.", "    endcase", ""]
        body = newline.join(lines)
        replacement = match[1] + body + match[4]
        replacements.append({"function": name, "before_sha256": sha(match[0].encode("utf-8")),
                             "after_sha256": sha(replacement.encode("utf-8"))})
        return replacement

    changed, count = re.subn(pattern, replace, source, flags=re.S)
    if count != 4 or sorted(row["function"] for row in replacements) != sorted(ORIGINAL_BODIES):
        raise ValueError("Expected each of four format helpers exactly once")
    if parse_encodings(changed) != formats:
        raise ValueError("Overlay changed FP encodings")
    # Independently read back each emitted case table and compare all 24 results.
    checks = 0
    for match in re.finditer(pattern, changed, re.S):
        name = match[2]
        cases = re.findall(r"(FP\w+): return 32'd(\d+);", match[3])
        if dict(cases) != {fmt: str(row[name]) for fmt, row in formats.items()}:
            raise ValueError(f"Generated case result mismatch: {name}")
        checks += len(cases)
    if checks != 24:
        raise ValueError("Incomplete legal-format result audit")
    return changed.encode("utf-8"), {
        "mode": "fpnew-xsim-analysis-overlay", "production_rtl_modified": False,
        "scope": "Four helper function lookup bodies only; all CPU/FPU modules, precision and encoding tables retained",
        "equivalence_premise": "fmt is one of FP32, FP64, FP16, FP8, FP16ALT, FP8ALT; invalid/unknown fmt excluded",
        "invalid_format_behavior": "case default returns X; not an added legal format",
        "original_sha256": sha(original), "overlay_sha256": sha(changed.encode("utf-8")),
        "legal_formats": formats, "legal_result_checks": checks, "replacements": replacements,
        "native_tool_limitation_fixed": False, "functional_fpu_signoff": False,
    }


def apply_overlay(snapshot_root, relative_source, evidence_directory):
    snapshot_root = Path(snapshot_root).resolve()
    if snapshot_root.name != "source" or (snapshot_root / ".git").exists():
        raise ValueError("Only an isolated compile source snapshot may receive this overlay")
    target = (snapshot_root / relative_source).resolve()
    target.relative_to(snapshot_root)
    original = target.read_bytes()
    transformed, receipt = render_overlay(original)
    evidence_directory = Path(evidence_directory).resolve()
    evidence_directory.mkdir(parents=True, exist_ok=False)
    backup = evidence_directory / "fpnew_pkg.original.sv"
    overlay_copy = evidence_directory / "fpnew_pkg.overlay.sv"
    backup.write_bytes(original)
    overlay_copy.write_bytes(transformed)
    target.write_bytes(transformed)
    receipt.update(snapshot_source=target.relative_to(snapshot_root).as_posix(),
                   retained_original=str(backup), retained_overlay=str(overlay_copy))
    (evidence_directory / "receipt.json").write_text(json.dumps(receipt, indent=2) + "\n", encoding="utf-8")
    return receipt


def self_test(source):
    original = Path(source).read_bytes()
    changed, receipt = render_overlay(original)
    if changed == original:
        raise AssertionError("Overlay did not transform helpers")
    mutations = [
        original.replace(b"NUM_FP_FORMATS = 6", b"NUM_FP_FORMATS = 7", 1),
        original.replace(b"FP32    = 'd0", b"FP32    = 'd1", 1),
        original.replace(b"'{8,  23}", b"'{8,  22}", 1),
        original.replace(b"return FP_ENCODINGS[fmt].exp_bits;", b"return 8;", 1),
    ]
    rejected = 0
    for mutation in mutations:
        if mutation == original:
            raise AssertionError("Negative test did not mutate input")
        try:
            render_overlay(mutation)
        except ValueError:
            rejected += 1
        else:
            raise AssertionError("Unexpected source variation was accepted")
    if Path(source).read_bytes() != original:
        raise AssertionError("Self-test changed production source")
    return {"passed": True, "legal_result_checks": receipt["legal_result_checks"],
            "negative_source_guards": rejected, "production_source_unchanged": True,
            "original_sha256": receipt["original_sha256"], "overlay_sha256": receipt["overlay_sha256"]}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--self-test", action="store_true", required=True)
    arguments = parser.parse_args()
    print(json.dumps(self_test(arguments.source), indent=2))
