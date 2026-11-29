#!/usr/bin/env python3
"""Parse downloaded SpyGlass CDC reports for merged V3 SoC and 49-bit FIFO."""
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/cdc"))
from run_merged_soc_cdc_rdc import parse_moresimple

s = parse_moresimple(ROOT / "build/p2_cdc_reports/pulp_soc_merged_struct.rpt")
fv = parse_moresimple(ROOT / "build/p2_cdc_reports/fifo49_verify.rpt")

out = {
    "fifo49_cdc_verify": {
        "error_count": fv["error_count"],
        "warning_count": fv["warning_count"],
        "by_rule": fv["by_rule"],
        "errors": fv["errors"],
    },
    "merged_pulp_soc_cdc_verify_struct": {
        "error_count": s["error_count"],
        "warning_count": s["warning_count"],
        "by_rule": s["by_rule"],
        "by_module": s["by_module"],
        "errors": s["errors"],
    },
    "nov16_baseline_comparison": {
        "nov16_error_count": 148,
        "merged_v3_error_count": s["error_count"],
        "delta": s["error_count"] - 148,
    },
}
dest = ROOT / "docs/verification/kws_merged_soc_cdc_audit_20261129.json"
dest.parent.mkdir(parents=True, exist_ok=True)
dest.write_text(json.dumps(out, indent=2) + "\n", encoding="utf-8")
print("FIFO49 cdc_verify:", fv["error_count"], fv["by_rule"])
print("MERGED PULP_SOC struct errors:", s["error_count"], "warnings:", s["warning_count"])
print("By rule:", json.dumps(s["by_rule"]))
print("By module:", json.dumps(s["by_module"], indent=2))
