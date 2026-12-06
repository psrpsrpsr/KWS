#!/usr/bin/env python3
"""Audit uncovered Toggle, Condition, Branch, and Statement tail items across all active V3 DUs (Python >= 3.6)."""

import argparse
from collections import Counter, defaultdict
from pathlib import Path
import re
import subprocess


def run_vcover(args, cwd):
    return subprocess.check_output(["vcover"] + args, cwd=str(cwd)).decode("utf-8", "replace")


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--ucdb", required=True, type=Path)
    p.add_argument("--out-dir", required=True, type=Path)
    a = p.parse_args()
    out = a.out_dir.resolve()
    out.mkdir(parents=True, exist_ok=True)
    ucdb = str(a.ucdb.resolve())

    # 1. Per-DU summary
    du_txt = run_vcover(["report", "-code", "sbceft", "-du=*", ucdb], out)
    (out / "du_sbceft.txt").write_text(du_txt, encoding="utf-8")

    # 2. Extract lowest-coverage DUs by Toggle, Condition, Statement
    blocks = du_txt.split("=== Design Unit: ")
    rows = []
    for b in blocks[1:]:
        name = b.splitlines()[0].strip()
        if not name.startswith("work."):
            continue
        rec = {"du": name}
        for k in ("Statements", "Branches", "Conditions", "Expressions", "FSM States", "FSM Transitions", "Toggles"):
            m = re.search(r"^\s*" + re.escape(k) + r"\s+(\d+)\s+(\d+)\s+(\d+)\s+([0-9.]+)%", b, re.M)
            if m:
                rec[k] = (int(m.group(1)), int(m.group(2)), int(m.group(3)), float(m.group(4)))
        rows.append(rec)

    print("=== TOP 12 TOGGLE MISS DUs ===")
    for r in sorted(rows, key=lambda x: -x.get("Toggles", (0, 0, 0, 100))[2])[:12]:
        b, h, mi, pct = r["Toggles"]
        print("  %-35s miss=%5d  (%5d/%5d = %5.2f%%)" % (r["du"], mi, h, b, pct))

    print("=== TOP 12 CONDITION MISS DUs ===")
    for r in sorted(rows, key=lambda x: -x.get("Conditions", (0, 0, 0, 100))[2])[:12]:
        if "Conditions" not in r:
            continue
        b, h, mi, pct = r["Conditions"]
        print("  %-35s miss=%5d  (%5d/%5d = %5.2f%%)" % (r["du"], mi, h, b, pct))

    print("=== TOP 10 STATEMENT MISS DUs ===")
    for r in sorted(rows, key=lambda x: -x.get("Statements", (0, 0, 0, 100))[2])[:10]:
        b, h, mi, pct = r["Statements"]
        print("  %-35s miss=%5d  (%5d/%5d = %5.2f%%)" % (r["du"], mi, h, b, pct))

    # 3. Export detailed zero-toggle lists for top 8 toggle-miss DUs to classify exact structural causes
    t_details = run_vcover(["report", "-details", "-zeros", "-code", "t", "-du=*", ucdb], out)
    (out / "all_zero_toggles.txt").write_text(t_details, encoding="utf-8")

    # Classify toggle misses across all active DUs into structural categories
    cat_counts = Counter()
    du_cat = defaultdict(Counter)
    cur_du = ""
    for line in t_details.splitlines():
        m_du = re.match(r"^=== Design Unit:\s+(\S+)", line)
        if m_du:
            cur_du = m_du.group(1)
            continue
        m_sig = re.match(r"^\s+([A-Za-z_][A-Za-z0-9_.\[\]-]*)\s+(\d+)\s+(\d+)\s+([0-9.]+)\s*$", line)
        if not m_sig:
            continue
        sig, c10, c01 = m_sig.group(1), int(m_sig.group(2)), int(m_sig.group(3))
        # Count bit range width if range [a-b]
        m_rng = re.search(r"\[(\d+)-(\d+)\]$", sig)
        width = (int(m_rng.group(2)) - int(m_rng.group(1)) + 1) if m_rng else 1
        misses = ((1 if c10 == 0 else 0) + (1 if c01 == 0 else 0)) * width
        base = sig.split("[")[0]
        if any(tok in base for tok in (
            "core_", "dma_", "desc_", "finite", "cfg_desc", "cfg_job", "cfg_input", "cfg_output",
            "cfg_model_id", "cfg_numeric", "cfg_param", "cfg_lut", "atomic_start", "csr_start",
            "copy_", "lut_", "m_axi_arlock", "m_axi_awlock", "m_axi_arcache", "m_axi_awcache",
            "m_axi_arprot", "m_axi_awprot", "m_axi_arqos", "m_axi_awqos", "m_axi_arsize",
            "m_axi_awsize", "m_axi_arburst", "m_axi_awburst", "m_axi_arid", "m_axi_awid",
            "m_axi_rid", "m_axi_bid", "s_axil_awprot", "s_axil_arprot", "s_axil_wstrb",
            "cu_task_input", "cu_task_output", "cu_result_bytes", "cu_result_fault_addr",
            "cu_backend_cap", "cu_backend_audio_cap", "cu_wstrb", "trace_"
        )):
            cat = "TIED_OFF_FINITE_OR_CONST_PROTOCOL_PORT"
        elif any(tok in base for tok in ("araddr", "awaddr", "addr", "ring_addr", "control_addr", "desc_addr", "base", "end")):
            cat = "UPPER_ADDR_OR_ALIGNED_LSB"
        elif any(tok in base for tok in ("sha256", "model_id", "program_id", "sample_rate", "seq", "gen", "frame", "cycles", "count", "samples", "slots", "decisions")):
            cat = "HIGH_BITS_COUNTER_OR_STATIC_ID_SHA"
        else:
            cat = "DYNAMIC_DATAPATH_OR_CTRL"
        cat_counts[cat] += misses
        du_cat[cur_du][cat] += misses

    print("\n=== TOGGLE MISS BREAKDOWN BY STRUCTURAL CATEGORY ===")
    tot_m = sum(cat_counts.values())
    for k, v in cat_counts.most_common():
        print("  %-40s %6d (%5.2f%%)" % (k, v, 100.0 * v / max(1, tot_m)))


if __name__ == "__main__":
    main()
