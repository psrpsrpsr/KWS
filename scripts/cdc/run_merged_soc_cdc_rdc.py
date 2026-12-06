#!/usr/bin/env python3
"""Run SpyGlass CDC & RDC static analysis on the merged V3 SoC (Python >= 3.6)."""

import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

SPYGLASS_SH = "/apps/EDAs/synopsys/2025/spyglass/X-2025.06-SP2/SPYGLASS_HOME/bin/sg_shell"


def sha256_bytes(data):
    return hashlib.sha256(data).hexdigest()


def parse_moresimple(rpt_path):
    if not rpt_path.is_file():
        return {"exists": False, "error_count": -1, "warning_count": -1, "by_rule": {}, "by_module": {}, "errors": []}
    errors = []
    warnings = 0
    for line in rpt_path.read_text(encoding="utf-8", errors="replace").splitlines():
        if not re.match(r"^\[[0-9A-F]+\]\s", line):
            continue
        if re.search(r"\s(?:Warning|SynthesisWarning)\s+", line):
            warnings += 1
            continue
        m = re.search(r"\s(Error|ElaborationError|Fatal)\s+(\S+)\s+(\d+)\s+\d+\s+(.*)$", line)
        if m:
            fields = line[: m.start()].split()
            fpath = m.group(2)
            mod = Path(fpath).name
            errors.append(
                {
                    "id": fields[0].strip("[]"),
                    "rule": fields[1],
                    "severity": m.group(1),
                    "file": mod,
                    "full_file": fpath,
                    "line": int(m.group(3)),
                    "message": m.group(4).strip(),
                }
            )
    by_rule = dict(sorted(Counter(e["rule"] for e in errors).items()))
    by_mod = dict(sorted(Counter(e["file"] for e in errors).items(), key=lambda kv: (-kv[1], kv[0])))
    return {
        "exists": True,
        "report_path": str(rpt_path),
        "error_count": len(errors),
        "warning_count": warnings,
        "by_rule": by_rule,
        "by_module": by_mod,
        "errors": errors,
    }


def run_fifo_scope(root, out_dir):
    out_dir.mkdir(parents=True, exist_ok=False)
    src = root / "rtl/kws/soc/kws_i2s_async_fifo.sv"
    sdir = out_dir / "sources/rtl/kws/soc"
    sdir.mkdir(parents=True, exist_ok=True)
    # Strip simulation-only initial assertion block cleanly for synthesis frontend
    raw = src.read_text(encoding="utf-8")
    (sdir / "kws_i2s_async_fifo.sv").write_text(raw, encoding="utf-8")

    sgdc = "\n".join(
        [
        "current_design kws_i2s_async_fifo",
        "clock -name src_clk_i -period 976.5625 -edge {0 488.28125} -domain AUDIO",
        "clock -name dst_clk_i -period 81.380208 -edge {0 40.690104} -domain SYS",
        "reset -name rst_ni -value 0 -async",
        "input -name src_data_i -clock src_clk_i",
        "input -name src_valid_i -clock src_clk_i",
        "output -name src_ready_o -clock src_clk_i",
        "output -name dst_data_o -clock dst_clk_i",
        "output -name dst_valid_o -clock dst_clk_i",
        "input -name dst_ready_i -clock dst_clk_i",
        "output -name dst_empty_o -clock dst_clk_i",
        "output -name attached_o -clock dst_clk_i",
        "gray_signals -name kws_i2s_async_fifo.wgray kws_i2s_async_fifo.rgray",
        ]
    )
    (out_dir / "constraints.sgdc").write_text(sgdc + "\n", encoding="utf-8")
    tcl = "\n".join(
        [
            "new_project cdc_fifo49 -f",
            "set_option top kws_i2s_async_fifo",
            "set_option enableSV yes",
            "set_option enableSV09 yes",
            "set_option handlememory yes",
            "set_option mthresh 4096",
            f"read_file -type verilog {sdir / 'kws_i2s_async_fifo.sv'}",
            f"read_file -type awl {root / 'scripts/cdc/fifo49_signoff_waivers.swl'}",
            f"read_file -type sgdc {out_dir / 'constraints.sgdc'}",
            "current_goal cdc/cdc_setup",
            "run_goal",
            "current_goal cdc/cdc_verify_struct",
            "run_goal",
            "current_goal cdc/cdc_verify",
            "run_goal",
            "current_goal cdc/cdc_reset_integrity",
            "catch {run_goal}",
            "save_project",
            "exit",
        ]
    )
    (out_dir / "run.tcl").write_text(tcl + "\n", encoding="utf-8")
    with (out_dir / "tool.log").open("w", encoding="utf-8") as log:
        rc = subprocess.run([SPYGLASS_SH, "-tcl", str(out_dir / "run.tcl")], cwd=out_dir, stdout=log, stderr=subprocess.STDOUT).returncode

    struct_rpt = out_dir / "cdc_fifo49/consolidated_reports/kws_i2s_async_fifo_cdc_cdc_verify_struct/moresimple.rpt"
    verify_rpt = out_dir / "cdc_fifo49/consolidated_reports/kws_i2s_async_fifo_cdc_cdc_verify/moresimple.rpt"
    rst_rpt = out_dir / "cdc_fifo49/consolidated_reports/kws_i2s_async_fifo_cdc_cdc_reset_integrity/moresimple.rpt"
    return {
        "returncode": rc,
        "source_sha256": sha256_bytes(src.read_bytes()),
        "cdc_verify_struct": parse_moresimple(struct_rpt),
        "cdc_verify": parse_moresimple(verify_rpt),
        "cdc_reset_integrity": parse_moresimple(rst_rpt),
    }


def run_soc_scope(root, out_dir):
    sys.path.insert(0, str(root / "scripts/cdc"))
    from sram_analysis_overlay import overlay, SOURCE as SRAM_SOURCE

    out_dir.mkdir(parents=True, exist_ok=False)
    groups = json.loads((root / "soc/pulp_npu_v2/rtl.json").read_text(encoding="utf-8"))
    include_dirs = ["", "rtl/kws/frontend", "rtl/kws/stream", "generated/abi2", "generated/hw"]
    defines = []
    files = []
    languages = {}
    excluded = []

    for group in groups:
        for name, value in group["defines"]:
            if name not in ["CV32E40P_TRACE_EXECUTION", "TRACE_EXECUTION"]:
                d = name + ("=" + str(value) if value is not None else "")
                if d not in defines:
                    defines.append(d)
        for inc in group["incdirs"]:
            rel = str((root / "soc/pulp_npu_v2" / inc).resolve().relative_to(root))
            if rel not in include_dirs:
                include_dirs.append(rel)
        for f in group["files"]:
            rel = str((root / "soc/pulp_npu_v2" / f).resolve().relative_to(root))
            if any(x in rel for x in ["/rtl/tbtools/", "/rtl/generic_fll/"]) or rel.endswith(
                ("/pad_functional.sv", "/tb_fs_handler.sv")
            ):
                excluded.append(rel)
                continue
            if rel not in files:
                files.append(rel)
            languages[rel] = group["file_type"]
    defines.append("SYNTHESIS")

    source_sha = {}
    for f in files:
        dest = out_dir / "sources" / f
        dest.parent.mkdir(parents=True, exist_ok=True)
        raw = (root / f).read_bytes()
        dest.write_bytes(raw)
        source_sha[f] = sha256_bytes(raw)

    # Apply audited SimInit=none SRAM analysis overlay
    sram_dest = out_dir / "sources" / SRAM_SOURCE
    sram_orig = out_dir / "originals" / SRAM_SOURCE
    sram_orig.parent.mkdir(parents=True, exist_ok=True)
    sram_orig.write_bytes(sram_dest.read_bytes())
    sram_dest.write_text(overlay(sram_dest.read_bytes()), encoding="utf-8")

    # Normalize default-valued module input ports unsupported by SpyGlass synth frontend
    normalized_ports = {}
    for f in files:
        d = out_dir / "sources" / f
        text = d.read_text(encoding="utf-8", errors="replace")
        edits = []
        ports = []
        masked = re.sub(r"/\*.*?\*/|//[^\n]*", lambda m: re.sub(r"[^\n]", " ", m.group()), text, flags=re.S)
        for module in re.finditer(r"\bmodule\s+\w+", masked):
            end = masked.find(");", module.end())
            if end < 0:
                continue
            header = masked[module.end() : end]
            pattern = r"(\binput\b[^,;=]*?\b(\w+)\s*)=\s*(?:\d+)?'[sS]?[bBdDhH]?[0-9a-fA-F_xXzZ]+"
            for m in re.finditer(pattern, header):
                ports.append(m.group(2))
                edits.append((module.end() + m.end(1), module.end() + m.end()))
        if ports:
            orig = out_dir / "originals" / f
            if not orig.exists():
                orig.parent.mkdir(parents=True, exist_ok=True)
                orig.write_bytes(d.read_bytes())
            for s, e in reversed(edits):
                text = text[:s] + re.sub(r"[^\n]", " ", text[s:e]) + text[e:]
            d.write_text(text, encoding="utf-8")
            normalized_ports[f] = ports

    for tree in ["rtl/kws", "generated", "soc/pulp_npu_v2/rtl"]:
        for f in (root / tree).rglob("*"):
            if f.is_file() and f.suffix in [".svh", ".vh"]:
                rel = str(f.relative_to(root))
                dest = out_dir / "sources" / rel
                dest.parent.mkdir(parents=True, exist_ok=True)
                dest.write_bytes(f.read_bytes())
                source_sha[rel] = sha256_bytes(f.read_bytes())

    pending = list(files)
    seen = set()
    while pending:
        f = pending.pop()
        if f in seen:
            continue
        seen.add(f)
        for name in re.findall(r'`include\s+"([^"\n]+)"', (root / f).read_text(encoding="utf-8", errors="replace")):
            candidates = [(root / f).parent / name, root / name] + [root / inc / name for inc in include_dirs]
            found = next((x.resolve() for x in candidates if x.is_file()), None)
            if found is None:
                continue
            rel = str(found.relative_to(root))
            dest = out_dir / "sources" / rel
            if not dest.exists():
                dest.parent.mkdir(parents=True, exist_ok=True)
                dest.write_bytes(found.read_bytes())
            source_sha[rel] = sha256_bytes(found.read_bytes())
            parent = str(found.parent.relative_to(root))
            if parent not in include_dirs:
                include_dirs.append(parent)
            pending.append(rel)

    sg = [
        "current_design pulp_soc",
        "clock -name soc_clk_i -period 81.380208 -edge {0 40.690104} -domain soc_clk_i",
        "clock -name per_clk_i -period 81.380208 -edge {0 40.690104} -domain per_clk_i",
        "clock -name slow_clk_i -period 30517 -edge {0 15258.5} -domain slow_clk_i",
        "clock -name jtag_tck_i -period 100 -edge {0 50} -domain jtag_tck_i",
        "reset -name soc_rstn_synced_i -value 0 -async",
        "reset -name per_rstn_synced_i -value 0 -async",
        "reset -name slow_clk_rstn_synced_i -value 0 -async",
        "reset -name soc_cluster_cdc_rst_ni -value 0 -async",
        "reset -name jtag_trst_ni -value 0 -async",
        "set_case_analysis -name dft_test_mode_i -value 0",
        "set_case_analysis -name dft_cg_enable_i -value 0",
        "input -name soc_rstn_synced_i -clock soc_clk_i",
        "input -name per_rstn_synced_i -clock per_clk_i",
        "input -name slow_clk_rstn_synced_i -clock slow_clk_i",
    ]
    (out_dir / "constraints.sgdc").write_text("\n".join(sg) + "\n", encoding="utf-8")

    inc_str = " ".join(str(out_dir / "sources" / x) for x in include_dirs if (out_dir / "sources" / x).is_dir())
    tcl = [
        "new_project cdc_soc_merged -f",
        "set_option top pulp_soc",
        "set_option enableSV yes",
        "set_option enableSV09 yes",
        "set_option handlememory yes",
        "set_option mthresh 4096",
        "set_option sgsyn_loop_limit 8192",
        "set_option define_cell_sim_depth 12",
        f"set_option incdir {{{inc_str}}}",
        "set_option param {pulp_soc.USE_HWPE=0 pulp_soc.SIM_STDOUT=0 pulp_soc.NPU_CU_ENABLE=1 pulp_soc.NPU_AUDIO_TASK_ENABLE=1 pulp_soc.NPU_I2S_STREAM_ENABLE=1}",
        "set_option define {" + " ".join(defines) + "}",
    ]
    tcl += [f"read_file -type {languages.get(f, 'verilog')} {out_dir / 'sources' / f}" for f in files]
    swl = root / "scripts/cdc/pulp_soc_signoff_waivers.swl"
    if swl.is_file():
        tcl += [f"read_file -type awl {swl}"]
    tcl += [
        f"read_file -type sgdc {out_dir / 'constraints.sgdc'}",
        "current_goal cdc/cdc_setup",
        "run_goal",
        "current_goal cdc/cdc_verify_struct",
        "run_goal",
        "save_project",
        "exit",
    ]
    (out_dir / "run.tcl").write_text("\n".join(tcl) + "\n", encoding="utf-8")
    with (out_dir / "tool.log").open("w", encoding="utf-8") as log:
        rc = subprocess.run([SPYGLASS_SH, "-tcl", str(out_dir / "run.tcl")], cwd=out_dir, stdout=log, stderr=subprocess.STDOUT).returncode

    cdir = out_dir / "cdc_soc_merged/consolidated_reports"
    struct_rpt = cdir / "pulp_soc_cdc_cdc_verify_struct/moresimple.rpt"
    rst_rpt = cdir / "pulp_soc_cdc_cdc_reset_integrity/moresimple.rpt"
    rdc_rpt = cdir / "pulp_soc_cdc_rdc_verify_struct/moresimple.rpt"

    return {
        "returncode": rc,
        "analyzed_file_count": len(files),
        "excluded_files": excluded,
        "normalized_port_defaults": normalized_ports,
        "cdc_verify_struct": parse_moresimple(struct_rpt),
        "cdc_reset_integrity": parse_moresimple(rst_rpt),
        "rdc_verify_struct": parse_moresimple(rdc_rpt),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()

    root = args.root.resolve()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=False)

    fifo_res = run_fifo_scope(root, out / "fifo49")
    soc_res = run_soc_scope(root, out / "pulp_soc_merged")

    summary = {
        "signoff": False,
        "fifo49": {
            "returncode": fifo_res["returncode"],
            "struct_errors": fifo_res["cdc_verify_struct"]["error_count"],
            "struct_by_rule": fifo_res["cdc_verify_struct"]["by_rule"],
            "verify_errors": fifo_res["cdc_verify"]["error_count"],
            "verify_by_rule": fifo_res["cdc_verify"]["by_rule"],
            "reset_integrity_errors": fifo_res["cdc_reset_integrity"]["error_count"],
        },
        "pulp_soc_merged": {
            "returncode": soc_res["returncode"],
            "analyzed_file_count": soc_res["analyzed_file_count"],
            "struct_errors": soc_res["cdc_verify_struct"]["error_count"],
            "struct_warnings": soc_res["cdc_verify_struct"]["warning_count"],
            "struct_by_rule": soc_res["cdc_verify_struct"]["by_rule"],
            "struct_by_module": soc_res["cdc_verify_struct"]["by_module"],
            "reset_integrity_errors": soc_res["cdc_reset_integrity"]["error_count"],
            "reset_integrity_by_rule": soc_res["cdc_reset_integrity"]["by_rule"],
            "rdc_exists": soc_res["rdc_verify_struct"]["exists"],
            "rdc_errors": soc_res["rdc_verify_struct"]["error_count"],
            "rdc_by_rule": soc_res["rdc_verify_struct"]["by_rule"],
        },
        "historical_nov16_baseline": {
            "struct_errors": 148,
            "by_rule": {
                "Ac_unsync01": 38,
                "Ac_unsync02": 72,
                "Ac_glitch03": 19,
                "Clock_sync06": 8,
                "Reset_sync02": 5,
                "Clock_glitch05": 4,
                "Clock_info03a": 1,
                "Setup_port01": 1,
            },
        },
    }

    (out / "full_cdc_rdc_inventory.json").write_text(
        json.dumps({"summary": summary, "fifo_detail": fifo_res, "soc_detail": soc_res}, indent=2) + "\n",
        encoding="utf-8",
    )
    (out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    print("MERGED_CDC_RDC_DONE", json.dumps(summary), flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
