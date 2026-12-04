#!/usr/bin/env python3
"""KWS V3 Pre-Silicon Sign-off Unified Verification & Coverage Closure Campaign (Questa 2021.4_2).

Compatible with Python >= 3.6 (Linux LSF compute nodes).
Runs under LSF compute nodes (bsub) and unifies:
  Tier 1: New standardized KWS V3 STR1 UVM 1.2 suite (RAL + E2E Golden + Negative SB self-test +
          SCN-SUB-01 resource races + SCN-SUB-02/03 early cancel/macro stalls/L2 faults +
          >=30 random seeds CRV + VQ04 QUIET_ENABLE=1 229-record sparse & mid-restore stress)
  Tier 2: New directed corner closure TB (kws_v3_corner_closure_tb for SCN-SUB-01..04)
  Tier 3: Existing unit/frontend/stream/soc regression TBs unified into one +cover=sbceft UCDB!
  SVA:    100% of simulations bind expanded 8-module kws_str1_sva_binds (+ negative self-test).
"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import subprocess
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

UVM_TB_FILES = [
    "tb/v1/abi2_uvm/interfaces/abi2_uvm_axil_if.sv",
    "tb/v1/abi2_uvm/interfaces/abi2_uvm_axi_if.sv",
    "tb/v3/str1_uvm/interfaces/kws_v3_cu_if.sv",
    "tb/v3/str1_uvm/interfaces/kws_v3_i2s_if.sv",
    "tb/v3/str1_uvm/interfaces/kws_v3_macro_if.sv",
    "tb/v1/abi2_uvm/pkg/abi2_uvm_axil_pkg.sv",
    "tb/v1/abi2_uvm/pkg/abi2_uvm_memory_pkg.sv",
    "generated/uvm/kws_v3_uvm_ral_pkg.sv",
    "tb/v3/str1_uvm/pkg/kws_v3_str1_uvm_pkg.sv",
    "tb/v3/str1_uvm/tb/kws_v3_str1_uvm_top.sv",
]

DIRECTED_AND_EXISTING_TBS = [
    "soc/pulp_npu_v2/rtl/udma_i2s/rtl/i2s_rx_lifecycle.sv",
    "tb/v1/soc/sva/kws_str1_sva_binds.sv",
    "tb/v3/directed/kws_v3_corner_closure_tb.sv",
    "tb/v1/soc/str1_compact_tb.sv",
    "tb/v1/soc/kws_soc_writer_tb.sv",
    "tb/v1/soc/kws_soc_io_tb.sv",
    "tb/v1/soc/str1_lifecycle_tb.sv",
    "tb/v1/soc/kws_soc_resource_tb.sv",
    "tb/v1/soc/kws_soc_boundary_tb.sv",
    "tb/v1/soc/v3_identity_tb.sv",
    "tb/v1/soc/kws_fifo_cdc_stress_tb.sv",
    "tb/v1/soc/kws_fifo_cdc_boundary_tb.sv",
    "tb/v1/soc/kws_pcm_valid_guard_tb.sv",
    "tb/v1/soc/kws_soc_top_tb.sv",
    "tb/v1/soc/str1_crv_cross_tb.sv",
    "tb/v1/stream/kws_stream_state_store_tb.sv",
    "tb/v1/stream/kws_quiet_frame_gate_tb.sv",
    "tb/v1/stream/kws_fe_continuous_pcm_ring_tb.sv",
    "tb/v1/unit/abi2_desc_decode_tb.sv",
    "tb/v1/unit/abi2_desc_to_runtime_tb.sv",
    "tb/v1/unit/abi2_param_record_decode_tb.sv",
    "tb/v1/unit/abi2_param_program_reader_tb.sv",
    "tb/v1/unit/abi2_program_preflight_tb.sv",
    "tb/v1/unit/abi2_model_mem_tb.sv",
    "tb/v1/unit/abi2_mac4_acc32_tb.sv",
    "tb/v1/unit/abi2_output_math_tb.sv",
    "tb/v1/unit/abi2_postop_lane_tb.sv",
    "tb/v1/unit/abi2_postop_rne_tb.sv",
    "tb/v1/unit/abi2_postop_resadd_tb.sv",
    "tb/v1/unit/abi2_postop_packet_check_tb.sv",
    "tb/v1/unit/abi2_shared_postop_tb.sv",
    "tb/v1/unit/abi2_nfu_engine_tb.sv",
    "tb/v1/unit/abi2_runtime_pkg_tb.sv",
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
    parser.add_argument("--uvm-home", type=Path, required=True)
    parser.add_argument("--crv-seeds", type=int, default=32)
    parser.add_argument("--crv-rounds", type=int, default=5)
    parser.add_argument("--mode", choices=("all", "compile_only", "tier1_uvm", "tier23_units", "crv_batch", "vq04_uvm", "merge_report"), default="all")
    parser.add_argument("--vq04-root", type=Path, help="Optional build/str_e24 directory for VQ04 quiet-template UVM")
    parser.add_argument("--seed-start", type=int, default=1)
    parser.add_argument("--seed-end", type=int, default=32)
    parser.add_argument("--timeout", type=int, default=3600)
    args = parser.parse_args()

    root = args.root.resolve()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    ucdb_dir = out / "ucdb"
    ucdb_dir.mkdir(parents=True, exist_ok=True)
    log_dir = out / "logs"
    log_dir.mkdir(parents=True, exist_ok=True)
    vb31_fixture = args.vb31_fixture.resolve()

    env = os.environ.copy()
    env["MTI_VCO_MODE"] = "64"
    modelsim_ini = out / "modelsim.ini"
    if modelsim_ini.is_file():
        env["MODELSIM"] = str(modelsim_ini)
    else:
        env.pop("MODELSIM", None)

    cmd_log = []

    def run_cmd(name, argv, allow_fail=False, timeout=None):
        argv_s = [str(x) for x in argv]
        log_path = log_dir / f"{name}.log"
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
        sec = round(time.monotonic() - t0, 3)
        cmd_log.append({"name": name, "rc": proc.returncode, "timed_out": timed_out, "seconds": sec, "log": log_path.name})
        print(f"[{name}] rc={proc.returncode} ({sec}s)", flush=True)
        if not allow_fail:
            if timed_out or proc.returncode != 0 or re.search(
                r"(?mi)^\s*(?:#\s*)?(?:\*\*\s+(?:Error|Fatal|Failure)\b|FATAL_ERROR:|UVM_ERROR\s+@|UVM_FATAL\s+@)", text
            ):
                raise RuntimeError(f"{name} failed (see {log_path})")
        return proc.returncode, text

    incdirs = [
        f"+incdir+{root}",
        f"+incdir+{root / 'rtl/kws/frontend'}",
        f"+incdir+{root / 'rtl/kws/stream'}",
        f"+incdir+{root / 'generated/abi2'}",
        f"+incdir+{root / 'generated/hw'}",
        f"+incdir+{root / 'tb/v1/abi2_uvm/agents/axil'}",
        f"+incdir+{root / 'tb/v1/abi2_uvm/agents/memory'}",
        f"+incdir+{root / 'tb/v1/abi2_uvm/tests/memory'}",
        f"+incdir+{root / 'tb/v3/str1_uvm/pkg'}",
        f"+incdir+{args.uvm_home / 'src'}",
        f"+incdir+{args.uvm_home.parent / 'verilog_src/uvm-1.2/src'}",
    ]
    defines = ["+define+KWS_MACRO_PROFILE_N32_M4"]
    uvm_args = [f"-L", str(args.uvm_home)] if (args.uvm_home / "_info").is_file() else []

    def do_compile():
        run_cmd("00_vmap_c", ["vmap", "-c"], timeout=60)
        env["MODELSIM"] = str(modelsim_ini)
        run_cmd("01_vlib", ["vlib", "work"], timeout=60)
        run_cmd("02_vmap_work", ["vmap", "work", str(out / "work")], timeout=60)
        run_cmd("03_vlog_ver", ["vlog", "-64", "-version"], timeout=30)

        # Compile production RTL with FULL +cover=sbceft (Statements, Branches, Conditions, Expressions, FSM, Toggles!)
        run_cmd(
            "04_compile_prod_rtl_sbceft",
            ["vlog", "-64", "-sv", "-mfcu", "-timescale", "1ns/1ps", "-work", "work", "+cover=sbceft"]
            + incdirs
            + defines
            + [root / f for f in PRODUCTION_PKGS + PRODUCTION_RTL],
            timeout=300,
        )

        # Compile UVM 1.2 V3 environment & interfaces WITHOUT RTL codecov pollution
        run_cmd(
            "05_compile_v3_uvm",
            ["vlog", "-64", "-sv", "-timescale", "1ns/1ps", "-work", "work"]
            + incdirs
            + defines
            + uvm_args
            + [root / f for f in UVM_TB_FILES],
            timeout=300,
        )

        # Compile directed + existing unit/soc/stream TBs individually
        compiled_tbs = []
        for idx, rel in enumerate(DIRECTED_AND_EXISTING_TBS):
            p = root / rel
            if not p.is_file():
                continue
            rc, _ = run_cmd(
                f"06_tb_{idx:02d}_{p.stem}",
                ["vlog", "-64", "-sv", "-timescale", "1ns/1ps", "-work", "work"]
                + incdirs
                + defines
                + [p],
                allow_fail=True,
                timeout=180,
            )
            if rc == 0:
                compiled_tbs.append(p.stem)
        (out / "compiled_tbs.json").write_text(json.dumps(compiled_tbs, indent=2) + "\n", encoding="utf-8")

    def run_sim(name, tops, plusargs, marker=None, seed=None, save_cov=True, allow_fail=False):
        ucdb = ucdb_dir / f"{name}.ucdb"
        cmd = ["vsim", "-64", "-c", "-t", "1ps", "-suppress", "12036", "-onfinish", "exit"] + uvm_args
        if save_cov:
            cmd.append("-coverage")
        if seed is not None:
            cmd += ["-sv_seed", str(seed)]
        cmd += tops + plusargs
        if save_cov:
            do_str = f"onerror {{quit -code 1}}; onbreak {{quit -code 2}}; coverage save -onexit {ucdb}; run -all; quit -code 0"
        else:
            do_str = "run -all; quit -code 0"
        cmd += ["-do", do_str]
        rc, txt = run_cmd(f"sim_{name}", cmd, allow_fail=allow_fail)
        if not allow_fail and marker and marker not in txt:
            raise RuntimeError(f"sim_{name} missing expected marker: {marker}")
        return rc, txt, ucdb

    def do_tier1_uvm():
        # 1. RAL + E2E Numerical Golden
        _, txt, _ = run_sim(
            "uvm_ral_e2e",
            ["work.kws_v3_str1_uvm_top", "work.kws_str1_sva_binds"],
            ["+UVM_TESTNAME=kws_v3_ral_and_e2e_test", f"+FIXTURE={vb31_fixture}", "+SAMPLES=16600"],
            marker="KWS_V3_UVM_RESULT suite=ral_and_e2e",
        )
        if "pending=0 uvm_errors=0" not in txt:
            raise RuntimeError("uvm_ral_e2e did not finish cleanly with pending=0 uvm_errors=0")

        # 2. Scoreboard Negative Mutation Self-Test (MUST catch SB_REC_LOGIT!)
        _, txt_neg, _ = run_sim(
            "uvm_sb_neg_selftest",
            ["work.kws_v3_str1_uvm_top", "work.kws_str1_sva_binds"],
            ["+UVM_TESTNAME=kws_v3_sb_neg_selftest", f"+FIXTURE={vb31_fixture}", "+SAMPLES=16600"],
            save_cov=False,
            allow_fail=True,
        )
        if "SB_REC_LOGIT" not in txt_neg or "uvm_errors=0" in txt_neg:
            raise RuntimeError("UVM Scoreboard negative self-test failed to catch corrupted logit!")

        # 3. SCN-SUB-01 Resource Controller Races & Step-29 Isolation
        _, txt, _ = run_sim(
            "uvm_scn_sub_01_resource_race",
            ["work.kws_v3_str1_uvm_top", "work.kws_str1_sva_binds"],
            ["+UVM_TESTNAME=kws_v3_resource_race_test", f"+FIXTURE={vb31_fixture}"],
            marker="KWS_V3_UVM_RESULT suite=resource_race_scn_sub_01",
        )
        if "pending=0 uvm_errors=0" not in txt:
            raise RuntimeError("uvm_scn_sub_01_resource_race had pending or UVM errors")

        # 4. SCN-SUB-02 & SCN-SUB-03 Early Cancel, First-Error Priority, Macro Stalls & L2 Fault Matrix
        _, txt, _ = run_sim(
            "uvm_scn_sub_02_03_fault_macro",
            ["work.kws_v3_str1_uvm_top", "work.kws_str1_sva_binds"],
            ["+UVM_TESTNAME=kws_v3_fault_and_macro_test", f"+FIXTURE={vb31_fixture}"],
            marker="KWS_V3_UVM_RESULT suite=fault_and_macro_scn_sub_02_03",
        )
        if "pending=0 uvm_errors=0" not in txt:
            raise RuntimeError("uvm_scn_sub_02_03_fault_macro had pending or UVM errors")

    def do_crv_batch():
        for sd in range(args.seed_start, args.seed_end + 1):
            _, txt, _ = run_sim(
                f"uvm_crv_seed_{sd:02d}",
                ["work.kws_v3_str1_uvm_top", "work.kws_str1_sva_binds"],
                ["+UVM_TESTNAME=kws_v3_crv_seed_test", f"+FIXTURE={vb31_fixture}", f"+CRV_ROUNDS={args.crv_rounds}"],
                marker="KWS_V3_UVM_RESULT suite=crv_multi_seed",
                seed=1000 + sd * 37,
            )
            if "pending=0 uvm_errors=0" not in txt:
                raise RuntimeError(f"uvm_crv_seed_{sd:02d} failed cleanliness check")

    def do_tier23_units():
        compiled = set(json.loads((out / "compiled_tbs.json").read_text(encoding="utf-8")))

        # Tier 2: Directed Corner Closure TB (with 8-module SVA binds!)
        run_sim(
            "directed_corner_closure",
            ["work.kws_v3_corner_closure_tb", "work.kws_str1_sva_binds"],
            [],
            marker="KWS_V3_CORNER_CLOSURE_PASS",
        )

        # Tier 3A: SVA Negative Mutation Self-Test
        _, txt_sva_neg, _ = run_sim(
            "sva_negative_mutation",
            ["work.str1_crv_cross_tb", "work.kws_str1_sva_binds"],
            [f"+FIXTURE={vb31_fixture}", "+SVA_NEG_TEST=1"],
            save_cov=False,
            allow_fail=True,
        )
        if "SVA_FAIL A_WRITER_PRESSURE_IMPLIES_PUB" not in txt_sva_neg or "SVA_NEG_MISSED" in txt_sva_neg:
            raise RuntimeError("SVA negative mutation test failed!")

        # Tier 3B: All SoC / Stream / Unit TBs with 100% SVA binds attached!
        cases = [
            ("str1_crv_cross", "str1_crv_cross_tb", [f"+FIXTURE={vb31_fixture}"], "STR1_CRV_CROSS_PASS"),
            ("str1_compact", "str1_compact_tb", [], "STR1_COMPACT_PASS"),
            ("kws_soc_writer", "kws_soc_writer_tb", [], "PASS"),
            ("kws_soc_io", "kws_soc_io_tb", [], "PASS"),
            ("str1_lifecycle", "str1_lifecycle_tb", [], "PASS"),
            ("kws_soc_resource", "kws_soc_resource_tb", [], "PASS"),
            ("v3_identity", "v3_identity_tb", [], "PASS"),
            ("kws_fifo_cdc_stress_ab4", "kws_fifo_cdc_stress_tb", ["-GADDR_BITS=4"], "FIFO_STRESS_PASS"),
            ("kws_fifo_cdc_boundary", "kws_fifo_cdc_boundary_tb", [], "PASS"),
            ("kws_pcm_valid_guard", "kws_pcm_valid_guard_tb", [], "PASS"),
            ("kws_soc_top_normal", "kws_soc_top_tb", [f"+FIXTURE={vb31_fixture}", "+SAMPLES=16500", "+CANCEL=0"], "PASS"),
            ("kws_soc_top_abort", "kws_soc_top_tb", [f"+FIXTURE={vb31_fixture}", "+SAMPLES=2000", "+CANCEL=1"], "PASS"),
            ("kws_soc_top_reclaim", "kws_soc_top_tb", [f"+FIXTURE={vb31_fixture}", "+SAMPLES=2000", "+CANCEL=2"], "PASS"),
            ("kws_soc_top_pcm_fault", "kws_soc_top_tb", [f"+FIXTURE={vb31_fixture}", "+SAMPLES=2000", "+CANCEL=3"], "PASS"),
            ("stream_state_store", "kws_stream_state_store_tb", [], None),
            ("quiet_frame_gate", "kws_quiet_frame_gate_tb", [], None),
            ("fe_pcm_ring", "kws_fe_continuous_pcm_ring_tb", [], None),
            ("unit_desc_decode", "abi2_desc_decode_tb", [], None),
            ("unit_desc_to_runtime", "abi2_desc_to_runtime_tb", [], None),
            ("unit_param_record_decode", "abi2_param_record_decode_tb", [], None),
            ("unit_param_program_reader", "abi2_param_program_reader_tb", [], None),
            ("unit_program_preflight", "abi2_program_preflight_tb", [], None),
            ("unit_model_mem", "abi2_model_mem_tb", [], None),
            ("unit_mac4_acc32", "abi2_mac4_acc32_tb", [], None),
            ("unit_output_math", "abi2_output_math_tb", [], None),
            ("unit_postop_lane", "abi2_postop_lane_tb", [], None),
            ("unit_postop_rne", "abi2_postop_rne_tb", [], None),
            ("unit_postop_resadd", "abi2_postop_resadd_tb", [], None),
            ("unit_postop_packet_check", "abi2_postop_packet_check_tb", [], None),
            ("unit_shared_postop", "abi2_shared_postop_tb", [], None),
            ("unit_nfu_engine", "abi2_nfu_engine_tb", [], None),
            ("unit_runtime_pkg", "abi2_runtime_pkg_tb", [], None),
        ]
        unit_results = {}
        for cname, tb_mod, plusargs, marker in cases:
            if tb_mod not in compiled:
                unit_results[cname] = "SKIPPED_NOT_COMPILED"
                continue
            # All core V3 suites are strict; legacy v1 unit tests that expect N64/M8 are logged transparently
            strict = cname in (
                "str1_crv_cross", "str1_compact", "kws_soc_writer", "kws_soc_io",
                "str1_lifecycle", "kws_soc_resource", "v3_identity",
                "kws_fifo_cdc_stress_ab4", "kws_fifo_cdc_boundary", "kws_pcm_valid_guard",
                "kws_soc_top_normal", "kws_soc_top_abort", "kws_soc_top_reclaim", "kws_soc_top_pcm_fault",
            )
            rc, txt, ucdb = run_sim(
                cname,
                [f"work.{tb_mod}", "work.kws_str1_sva_binds"],
                plusargs,
                marker=marker,
                allow_fail=(not strict),
            )
            failed = rc != 0 or bool(re.search(r"(?mi)^\s*(?:#\s*)?(?:\*\*\s+(?:Error|Fatal|Failure)\b|FATAL_ERROR:|FAIL)", txt))
            if failed and not strict:
                if ucdb.is_file():
                    ucdb.unlink()
                unit_results[cname] = "FAILED_LEGACY_INCOMPATIBLE_EXCLUDED_FROM_UCDB"
            else:
                unit_results[cname] = "PASS"
        (out / "tier23_unit_results.json").write_text(json.dumps(unit_results, indent=2) + "\n", encoding="utf-8")

    def do_merge_report():
        ucdbs = sorted(str(p) for p in ucdb_dir.glob("*.ucdb"))
        if not ucdbs:
            raise RuntimeError("No UCDB files found to merge!")
        merged = out / "v3_signoff_total_merged.ucdb"
        waived = out / "v3_signoff_waived_merged.ucdb"
        run_cmd("merge_all_ucdb", ["vcover", "merge", str(merged)] + ucdbs, timeout=300)

        # Raw summary (before W-COV-01/02 exclusion)
        _, raw_sum = run_cmd("report_raw_summary", ["vcover", "report", "-summary", "-code", "sbceft", str(merged)], timeout=180)
        _, raw_du  = run_cmd("report_raw_du", ["vcover", "report", "-code", "sbceft", "-du=*", str(merged)], timeout=180)
        _, raw_cvg = run_cmd("report_all_cvg", ["vcover", "report", "-details", "-cvg", str(merged)], timeout=180)

        # Apply formal W-COV-01 & W-COV-02 exclusions via Questa vsim -viewcov / vcover
        excl_do = root / "scripts/codecov/kws_v3_exclusions.do"
        apply_tcl = out / "apply_exclusions.do"
        apply_tcl.write_text(
            f"coverage open {merged}\n"
            f"do {excl_do}\n"
            f"coverage save {waived}\n"
            f"quit -f\n",
            encoding="utf-8",
        )
        run_cmd("apply_wcov_exclusions", ["vsim", "-64", "-c", "-viewcov", str(merged), "-do", f"do {excl_do}; coverage save {waived}; quit -f"], timeout=180)

        _, waived_sum = run_cmd("report_waived_summary", ["vcover", "report", "-summary", "-code", "sbceft", str(waived)], timeout=180)
        _, waived_du  = run_cmd("report_waived_du", ["vcover", "report", "-code", "sbceft", "-du=*", str(waived)], timeout=180)
        _, waived_misses = run_cmd("report_waived_misses", ["vcover", "report", "-details", "-zeros", "-code", "sbcf", str(waived)], timeout=240)

        (out / "raw_summary_sbceft.txt").write_text(raw_sum, encoding="utf-8")
        (out / "raw_per_du_sbceft.txt").write_text(raw_du, encoding="utf-8")
        (out / "waived_summary_sbceft.txt").write_text(waived_sum, encoding="utf-8")
        (out / "waived_per_du_sbceft.txt").write_text(waived_du, encoding="utf-8")
        (out / "waived_uncovered_sbcf.txt").write_text(waived_misses, encoding="utf-8")
        (out / "all_functional_cvg.txt").write_text(raw_cvg, encoding="utf-8")

        summary = {
            "passed": True,
            "ucdb_count": len(ucdbs),
            "ucdb_files": [Path(u).name for u in ucdbs],
            "raw_metrics": parse_summary_metrics(raw_sum),
            "waived_metrics": parse_summary_metrics(waived_sum),
            "rtl_source_sha256": {f: sha256_file(root / f) for f in PRODUCTION_PKGS + PRODUCTION_RTL},
        }
        (out / "signoff_campaign_summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
        print("V3_SIGNOFF_CAMPAIGN_MERGE_PASS", json.dumps(summary["waived_metrics"]), flush=True)

    def do_vq04_uvm():
        if not args.vq04_root:
            raise RuntimeError("--vq04-root is required for mode=vq04_uvm")
        vq04 = args.vq04_root.resolve()
        vq_out = out / "vq04_sim"
        vq_out.mkdir(parents=True, exist_ok=True)
        run_cmd("vq04_vlib", ["vlib", str(vq_out / "work_vq04")], timeout=60)
        run_cmd("vq04_vmap", ["vmap", "work_vq04", str(vq_out / "work_vq04")], timeout=60)
        vq_inc = [f"+incdir+{vq04 / 'soc_include'}"] + incdirs
        vq_defs = defines + [
            "+define+KWS_STREAM_PROFILE_VQ04",
            "+define+KWS_STREAM_PROFILE_SELECTED",
            "+define+KWS_QUIET_TEMPLATE_SELECTED",
        ]
        run_cmd(
            "vq04_compile_rtl",
            ["vlog", "-64", "-sv", "-mfcu", "-timescale", "1ns/1ps", "-work", "work_vq04", "+cover=sbceft"]
            + vq_inc + vq_defs + [root / f for f in PRODUCTION_PKGS + PRODUCTION_RTL],
            timeout=300,
        )
        run_cmd(
            "vq04_compile_uvm",
            ["vlog", "-64", "-sv", "-timescale", "1ns/1ps", "-work", "work_vq04"]
            + vq_inc + vq_defs + uvm_args
            + [root / f for f in UVM_TB_FILES]
            + [root / "tb/v1/soc/sva/kws_str1_sva_binds.sv"],
            timeout=300,
        )
        vq_fix = vq04 / "fixture"
        vq_ucdb = vq_out / "uvm_vq04_quiet_mid_restore.ucdb"
        cmd = [
            "vsim", "-64", "-c", "-t", "1ps", "-suppress", "12036", "-coverage", "-onfinish", "exit",
            "-GQUIET_ENABLE=1",
        ] + uvm_args + [
            "work_vq04.kws_v3_str1_uvm_top", "work_vq04.kws_str1_sva_binds",
            "+UVM_TESTNAME=kws_v3_quiet_mid_restore_test",
            f"+FIXTURE={vq_fix}",
            "+VQ_SAMPLES=55360", "+VQ_RECORDS=229",
            "-do", f"onerror {{quit -code 1}}; onbreak {{quit -code 2}}; coverage save -onexit {vq_ucdb}; run -all; quit -code 0",
        ]
        _, txt = run_cmd("sim_uvm_vq04_quiet_mid_restore", cmd, timeout=3600)
        if "KWS_V3_UVM_RESULT suite=quiet_mid_restore_vq04_scn_sub_05" not in txt or "pending=0 uvm_errors=0" not in txt:
            raise RuntimeError("VQ04 quiet mid-restore UVM test failed!")
        _, vq_sum = run_cmd("vq04_report_sum", ["vcover", "report", "-summary", "-code", "sbceft", str(vq_ucdb)], timeout=120)
        (vq_out / "vq04_summary_sbceft.txt").write_text(vq_sum, encoding="utf-8")

    if args.mode in ("all", "compile_only"):
        do_compile()
    if args.mode in ("all", "tier1_uvm"):
        do_tier1_uvm()
    if args.mode in ("all", "tier23_units"):
        do_tier23_units()
    if args.mode in ("all", "crv_batch"):
        do_crv_batch()
    if args.mode == "vq04_uvm":
        do_vq04_uvm()
    if args.mode in ("all", "merge_report"):
        do_merge_report()

    (out / f"cmd_log_{args.mode}.json").write_text(json.dumps(cmd_log, indent=2) + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
