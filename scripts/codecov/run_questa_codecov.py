#!/usr/bin/env python3
"""Native Questa Code Coverage (-cover sbcef), Cross Functional Coverage & SVA runner (Python >= 3.6)."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import time


def sha256_file(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


PRODUCTION_PKGS = [
    "generated/abi2/kws_npu_abi2_pkg.sv",
    "generated/soc/kws_soc_pkg.sv",
    "generated/hw/kws_macro_profile_pkg.sv",
    "rtl/kws/compute/abi2_runtime_pkg.sv",
]

PRODUCTION_RTL = [
    "rtl/kws/compute/abi2_desc_decode.sv",
    "rtl/kws/compute/abi2_desc_to_runtime.sv",
    "rtl/kws/compute/abi2_param_record_decode.sv",
    "rtl/kws/compute/abi2_param_program_reader.sv",
    "rtl/kws/compute/abi2_program_preflight.sv",
    "rtl/kws/compute/abi2_model_mem.sv",
    "rtl/kws/compute/abi2_mac4_acc32.sv",
    "rtl/kws/compute/abi2_nfu_engine.sv",
    "rtl/kws/compute/abi2_cim_dense_engine.sv",
    "rtl/kws/compute/abi2_output_math.sv",
    "rtl/kws/compute/abi2_postop_lane.sv",
    "rtl/kws/compute/abi2_shared_postop.sv",
    "rtl/kws/compute/abi2_spad_commit.sv",
    "rtl/kws/compute/abi2_copy_engine.sv",
    "rtl/kws/compute/abi2_execute_fabric.sv",
    "rtl/kws/stream/kws_stream_state_store.sv",
    "rtl/kws/stream/kws_stream_ctrl.sv",
    "rtl/kws/stream/kws_quiet_frame_gate.sv",
    "rtl/kws/stream/kws_npu_stream_top.sv",
    "rtl/kws/stream/kws_pcm_stream_top.sv",
    "rtl/kws/frontend/kws_fe_mul32.sv",
    "rtl/kws/frontend/kws_fe_shared_mul.sv",
    "rtl/kws/frontend/kws_fe_rne_sat.sv",
    "rtl/kws/frontend/kws_fe_sram_sp.sv",
    "rtl/kws/frontend/kws_fe_fft_butterfly.sv",
    "rtl/kws/frontend/kws_fe_fft512.sv",
    "rtl/kws/frontend/kws_fe_energy_mac.sv",
    "rtl/kws/frontend/kws_fe_power_mel.sv",
    "rtl/kws/frontend/kws_fe_log_quant.sv",
    "rtl/kws/frontend/kws_fe_log_frame.sv",
    "rtl/kws/frontend/kws_fe_continuous_pcm_ring.sv",
    "rtl/kws/frontend/kws_fe_continuous_frame_win.sv",
    "rtl/kws/frontend/kws_fe_continuous_top.sv",
    "rtl/kws/control/abi2_axil_adapter.sv",
    "rtl/kws/control/abi2_kws_csr.sv",
    "rtl/kws/soc/kws_soc_pcm_session.sv",
    "rtl/kws/soc/kws_soc_descriptor_decode.sv",
    "rtl/kws/soc/kws_i2s_async_fifo.sv",
    "rtl/kws/soc/kws_pcm_format_adapter.sv",
    "rtl/kws/soc/kws_stream_result_writer.sv",
    "rtl/kws/soc/kws_soc_axi_transfer.sv",
    "rtl/kws/soc/kws_soc_ctrl_master.sv",
    "rtl/kws/soc/kws_soc_resource_ctrl.sv",
    "rtl/kws/soc/kws_soc_identity_csr.sv",
    "rtl/kws/soc/kws_soc_stream_session.sv",
    "rtl/kws/soc/abi2_kws_axi_top.sv",
]

SUPPORT_TB_FILES = [
    "soc/pulp_npu_v2/rtl/udma_i2s/rtl/i2s_rx_lifecycle.sv",
    "tb/v1/soc/str1_compact_tb.sv",
    "tb/v1/soc/kws_soc_writer_tb.sv",
    "tb/v1/soc/kws_soc_io_tb.sv",
    "tb/v1/soc/str1_lifecycle_tb.sv",
    "tb/v1/soc/kws_fifo_cdc_stress_tb.sv",
    "tb/v1/soc/kws_soc_top_tb.sv",
    "tb/v1/soc/sva/kws_str1_sva_binds.sv",
    "tb/v1/soc/str1_crv_cross_tb.sv",
]


def parse_summary_metrics(text):
    metrics = {}
    for line in text.splitlines():
        m = re.match(
            r"^\s*(Active Bins|Statements|Branches|Conditions|Expressions|FSM States|FSM Transitions|Toggles)\s+"
            r"(\d+)\s+(\d+)\s+(\d+)\s+([0-9.]+%)",
            line,
        )
        if m:
            metrics[m.group(1)] = {
                "bins": int(m.group(2)),
                "hits": int(m.group(3)),
                "misses": int(m.group(4)),
                "percent": m.group(5),
            }
    m_tot = re.search(r"Total coverage \(filtered view\):\s*([0-9.]+%)", text)
    if not m_tot:
        m_tot = re.search(r"Total coverage.*?:\s*([0-9.]+%)", text)
    if m_tot:
        metrics["total_coverage"] = m_tot.group(1)
    return metrics


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--vb31-fixture", type=Path, required=True)
    parser.add_argument("--vq01-root", type=Path, help="Optional VQ01 directory containing source/ and fixture/")
    parser.add_argument("--timeout", type=int, default=1800)
    args = parser.parse_args()

    root = args.root.resolve()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=False)
    vb31_fixture = args.vb31_fixture.resolve()

    env = os.environ.copy()
    env["MTI_VCO_MODE"] = "64"
    env.pop("MODELSIM", None)

    report = {
        "passed": False,
        "commands": [],
        "source_sha256": {},
        "baseline_runs": [],
        "sva_negative_self_test": {},
        "enhanced_runs": [],
        "baseline_coverage": {},
        "enhanced_coverage": {},
    }

    for rel in PRODUCTION_PKGS + PRODUCTION_RTL + SUPPORT_TB_FILES:
        p = root / rel
        if not p.is_file():
            raise FileNotFoundError(f"Missing required source: {p}")
        report["source_sha256"][rel] = sha256_file(p)

    def save():
        (out / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

    def run_cmd(name, argv, allow_fail=False, timeout=None):
        argv_s = [str(x) for x in argv]
        log_path = out / f"{len(report['commands'])+1:02d}_{name}.log"
        t0 = time.monotonic()
        proc = subprocess.Popen(
            argv_s,
            cwd=str(out),
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            start_new_session=(os.name == "posix"),
        )
        timed_out = False
        try:
            raw = proc.communicate(timeout=timeout or args.timeout)[0]
        except subprocess.TimeoutExpired:
            timed_out = True
            if os.name == "posix":
                os.killpg(proc.pid, signal.SIGTERM)
            else:
                proc.terminate()
            raw = proc.communicate()[0]
        log_path.write_bytes(raw)
        text = raw.decode("utf-8", errors="replace")
        entry = {
            "name": name,
            "argv": argv_s,
            "returncode": proc.returncode,
            "timed_out": timed_out,
            "seconds": round(time.monotonic() - t0, 3),
            "log": log_path.name,
            "log_sha256": sha256_file(log_path),
        }
        report["commands"].append(entry)
        save()
        print(f"[{name}] rc={proc.returncode} ({entry['seconds']}s)", flush=True)
        if not allow_fail:
            if timed_out or proc.returncode != 0 or re.search(
                r"(?mi)^\s*(?:#\s*)?(?:\*\*\s+(?:Error|Fatal|Failure)\b|FATAL_ERROR:)", text
            ):
                raise RuntimeError(f"{name} failed (see {log_path})")
        return proc.returncode, text

    try:
        run_cmd("vmap_c", ["vmap", "-c"], timeout=60)
        env["MODELSIM"] = str(out / "modelsim.ini")
        run_cmd("vlib", ["vlib", "work"], timeout=60)
        run_cmd("vmap_work", ["vmap", "work", str(out / "work")], timeout=60)
        run_cmd("vlog_version", ["vlog", "-64", "-version"], timeout=30)

        incdirs = [
            f"+incdir+{root}",
            f"+incdir+{root / 'rtl/kws/frontend'}",
            f"+incdir+{root / 'rtl/kws/stream'}",
            f"+incdir+{root / 'generated/abi2'}",
            f"+incdir+{root / 'generated/hw'}",
        ]
        defines = ["+define+KWS_MACRO_PROFILE_N32_M4"]

        # 1. Compile packages & production RTL with +cover=sbcef (strictly production code!)
        run_cmd(
            "compile_prod_rtl_cov",
            ["vlog", "-64", "-sv", "-mfcu", "-timescale", "1ns/1ps", "-work", "work", "+cover=sbcef"]
            + incdirs
            + defines
            + [root / f for f in PRODUCTION_PKGS + PRODUCTION_RTL],
            timeout=300,
        )

        # 2. Compile TBs & SVA binds individually WITHOUT code coverage instrumentation
        #    so TB lines don't pollute RTL % and `include models don't collide across TBs.
        for idx, tb_rel in enumerate(SUPPORT_TB_FILES):
            run_cmd(
                f"compile_tb_{idx:02d}_{Path(tb_rel).stem}",
                ["vlog", "-64", "-sv", "-timescale", "1ns/1ps", "-work", "work"]
                + incdirs
                + defines
                + [root / tb_rel],
                timeout=180,
            )

        baseline_cases = [
            ("compact", ["work.str1_compact_tb", "work.kws_str1_sva_binds"], [], "STR1_COMPACT_PASS"),
            ("writer", ["work.kws_soc_writer_tb"], [], "kws_soc_writer_tb PASS"),
            ("io", ["work.kws_soc_io_tb"], [], "kws_soc_io_tb PASS"),
            ("lifecycle", ["work.str1_lifecycle_tb"], [], "str1_lifecycle_tb PASS"),
            ("fifo_stress", ["work.kws_fifo_cdc_stress_tb", "work.kws_str1_sva_binds"], ["-GADDR_BITS=4"], "FIFO_STRESS_PASS"),
            (
                "soc_top_normal_short",
                ["work.kws_soc_top_tb", "work.kws_str1_sva_binds"],
                [f"+FIXTURE={vb31_fixture}", "+SAMPLES=16500", "+CANCEL=0"],
                "kws_soc_top_tb PASS",
            ),
            (
                "soc_top_abort",
                ["work.kws_soc_top_tb", "work.kws_str1_sva_binds"],
                [f"+FIXTURE={vb31_fixture}", "+SAMPLES=2000", "+CANCEL=1"],
                "kws_soc_top_tb PASS",
            ),
            (
                "soc_top_reclaim",
                ["work.kws_soc_top_tb", "work.kws_str1_sva_binds"],
                [f"+FIXTURE={vb31_fixture}", "+SAMPLES=2000", "+CANCEL=2"],
                "kws_soc_top_tb PASS",
            ),
            (
                "soc_top_pcm_fault",
                ["work.kws_soc_top_tb", "work.kws_str1_sva_binds"],
                [f"+FIXTURE={vb31_fixture}", "+SAMPLES=2000", "+CANCEL=3"],
                "kws_soc_top_tb PASS",
            ),
        ]

        baseline_ucdbs = []
        for cname, tops, plusargs, marker in baseline_cases:
            ucdb = out / f"base_{cname}.ucdb"
            do_cmd = (
                f"onerror {{quit -code 1}}; onbreak {{quit -code 2}}; "
                f"coverage save -onexit {ucdb}; run -all; quit -code 0"
            )
            _, txt = run_cmd(
                f"sim_{cname}",
                ["vsim", "-64", "-c", "-t", "1ps", "-suppress", "12036", "-coverage", "-onfinish", "exit"]
                + tops
                + plusargs
                + ["-do", do_cmd],
            )
            if marker not in txt:
                raise RuntimeError(f"{cname} missing expected marker: {marker}")
            baseline_ucdbs.append(str(ucdb))
            report["baseline_runs"].append({"case": cname, "ucdb": ucdb.name, "sha256": sha256_file(ucdb)})

        # 3. Prove bound SVA assertion actually catches protocol violations (Negative Mutation Self-Test!)
        rc_neg, txt_neg = run_cmd(
            "sim_sva_negative_mutation",
            [
                "vsim",
                "-64",
                "-c",
                "-t",
                "1ps",
                "-suppress",
                "12036",
                "-onfinish",
                "exit",
                "work.str1_crv_cross_tb",
                "work.kws_str1_sva_binds",
                f"+FIXTURE={vb31_fixture}",
                "+SVA_NEG_TEST=1",
                "-do",
                "run -all; quit -code 0",
            ],
            allow_fail=True,
            timeout=120,
        )
        sva_caught = ("SVA_FAIL A_WRITER_PRESSURE_IMPLIES_PUB" in txt_neg) and ("SVA_NEG_MISSED" not in txt_neg)
        report["sva_negative_self_test"] = {
            "returncode": rc_neg,
            "caught_expected_assertion": sva_caught,
            "expected_id": "A_WRITER_PRESSURE_IMPLIES_PUB",
        }
        if not sva_caught:
            raise RuntimeError("SVA negative self-test failed to trigger A_WRITER_PRESSURE_IMPLIES_PUB!")

        # 4. Run Enhanced P3 + P4 Multi-Dimensional Cross + Reload + HW Fault Suite
        crv_ucdb = out / "enh_str1_crv_cross.ucdb"
        _, txt_crv = run_cmd(
            "sim_str1_crv_cross",
            [
                "vsim",
                "-64",
                "-c",
                "-t",
                "1ps",
                "-suppress",
                "12036",
                "-coverage",
                "-onfinish",
                "exit",
                "work.str1_crv_cross_tb",
                "work.kws_str1_sva_binds",
                f"+FIXTURE={vb31_fixture}",
                "-do",
                f"onerror {{quit -code 1}}; onbreak {{quit -code 2}}; coverage save -onexit {crv_ucdb}; run -all; quit -code 0",
            ],
        )
        if "STR1_CRV_CROSS_PASS" not in txt_crv:
            raise RuntimeError("str1_crv_cross_tb missing STR1_CRV_CROSS_PASS marker")
        report["enhanced_runs"].append({"case": "str1_crv_cross", "ucdb": crv_ucdb.name, "sha256": sha256_file(crv_ucdb)})

        # 5. Merge Baseline UCDBs and Enhanced UCDBs, extract code + functional reports!
        base_merged = out / "baseline_merged.ucdb"
        enh_merged = out / "enhanced_merged.ucdb"
        run_cmd("merge_baseline", ["vcover", "merge", str(base_merged)] + baseline_ucdbs, timeout=120)
        run_cmd("merge_enhanced", ["vcover", "merge", str(enh_merged), str(base_merged), str(crv_ucdb)], timeout=120)

        _, base_sum = run_cmd("report_base_summary", ["vcover", "report", "-summary", str(base_merged)], timeout=120)
        _, enh_sum = run_cmd("report_enh_summary", ["vcover", "report", "-summary", str(enh_merged)], timeout=120)
        _, enh_mod = run_cmd(
            "report_enh_by_file",
            ["vcover", "report", "-summary", "-srcfile=*", "-code", "sbcef", str(enh_merged)],
            timeout=120,
        )
        _, enh_misses = run_cmd(
            "report_enh_uncovered",
            ["vcover", "report", "-details", "-zeros", "-code", "sbcf", str(enh_merged)],
            timeout=180,
        )
        _, crv_func = run_cmd(
            "report_crv_cvg",
            ["vcover", "report", "-details", "-cvg", str(crv_ucdb)],
            timeout=120,
        )

        report["baseline_coverage"] = parse_summary_metrics(base_sum)
        report["enhanced_coverage"] = parse_summary_metrics(enh_sum)
        (out / "by_file_summary.txt").write_text(enh_mod, encoding="utf-8")
        (out / "uncovered_details.txt").write_text(enh_misses, encoding="utf-8")
        (out / "crv_cross_cvg.txt").write_text(crv_func, encoding="utf-8")

        report["passed"] = True
    except Exception as exc:
        report["error"] = f"{type(exc).__name__}: {exc}"
        print(report["error"], flush=True)
        save()
        return 1

    save()
    print("QUESTA_CODECOV_CAMPAIGN_PASS", json.dumps(report["enhanced_coverage"]), flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
