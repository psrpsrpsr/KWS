#!/usr/bin/env python3
"""Run VQ04 55,360-sample quiet-template AXI SoC integration test (kws_soc_top_tb)
with abi2_sdcim_core internally bound inside abi2_kws_axi_top (INTERNAL_SDCIM_EN=1,
K_PRUNE_PROG=1, QUIET_ENABLE=1).
"""
from __future__ import annotations

import json
import re
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MAIN_ROOT = Path(r"E:\24212020150\intern\achieve_memory")
XSIM_BIN = Path(r"E:\vivado\Vivado\2019.2\bin")
VQ04_SRC_INC = MAIN_ROOT / "build/str_e24/axi_release/source"
VQ04_FIXTURE = MAIN_ROOT / "build/str_e24/axi_release/fixture"
BUILD_DIR = ROOT / "build/sdcim_vq04_soc_test"
OUT_DIR = ROOT / "docs/verification/sdcim_vq04_soc"

SRCS = [
    "generated/abi2/kws_npu_abi2_pkg.sv",
    "generated/soc/kws_soc_pkg.sv",
    "generated/hw/kws_macro_profile_pkg.sv",
    "rtl/kws/compute/abi2_runtime_pkg.sv",
    "rtl/kws/compute/abi2_desc_decode.sv",
    "rtl/kws/compute/abi2_desc_to_runtime.sv",
    "rtl/v1/abi2/abi2_descriptor_store.sv",
    "rtl/v1/abi2/abi2_job_sequencer.sv",
    "rtl/kws/compute/abi2_param_record_decode.sv",
    "rtl/kws/compute/abi2_param_program_reader.sv",
    "rtl/kws/compute/abi2_program_preflight.sv",
    "rtl/kws/compute/abi2_model_mem.sv",
    "rtl/v1/abi2/activation_spad_a8.sv",
    "rtl/v1/abi2/abi2_input_loader.sv",
    "rtl/v1/abi2/abi2_output_writer.sv",
    "rtl/kws/compute/abi2_mac4_acc32.sv",
    "rtl/kws/compute/abi2_nfu_engine.sv",
    "rtl/kws/compute/abi2_cim_dense_engine.sv",
    "rtl/kws/compute/abi2_output_math.sv",
    "rtl/kws/compute/abi2_postop_lane.sv",
    "rtl/kws/compute/abi2_shared_postop.sv",
    "rtl/kws/compute/abi2_spad_commit.sv",
    "rtl/kws/compute/abi2_copy_engine.sv",
    "rtl/kws/compute/abi2_execute_fabric.sv",
    "rtl/kws/compute/abi2_sdcim_icg.sv",
    "rtl/kws/compute/abi2_sdcim_csa42_tree.sv",
    "rtl/kws/compute/abi2_sdcim_core.sv",
    "rtl/v1/abi2/abi2_kws_job_controller.sv",
    "rtl/kws/stream/kws_stream_state_store.sv",
    "rtl/kws/stream/kws_stream_ctrl.sv",
    "rtl/kws/stream/kws_quiet_frame_gate.sv",
    "rtl/kws/stream/kws_npu_stream_top.sv",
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
    "rtl/v1/abi2_axi/abi2_axi_dma.sv",
    "rtl/v1/soc/abi2_kws_dual_core.sv",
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
    "tb/v1/soc/kws_soc_top_tb.sv",
]


def main() -> None:
    t0 = time.time()
    BUILD_DIR.mkdir(parents=True, exist_ok=True)
    OUT_DIR.mkdir(parents=True, exist_ok=True)

    prj = BUILD_DIR / "sources.prj"
    prj.write_text("".join(f'sv work "{(ROOT / s).as_posix()}"\n' for s in SRCS), encoding="utf-8")

    # Note: VQ04 selected schedule & quiet template ROMs live in VQ04_SRC_INC/generated/stream/
    # Put VQ04_SRC_INC BEFORE ROOT in include order so VQ04 schedule/template are picked up
    # while all RTL modules come from ROOT (with INTERNAL_SDCIM_EN=1!).
    xvlog_cmd = [
        str(XSIM_BIN / "xvlog.bat"), "--sv",
        "-d", "USE_SDCIM_CORE",
        "-d", "KWS_STREAM_PROFILE_SELECTED",
        "-d", "KWS_STREAM_PROFILE_VQ04",
        "-d", "KWS_MACRO_PROFILE_N32_M4",
        "-d", "KWS_QUIET_TEMPLATE_SELECTED",
        "-d", "KWS_SOC_TOP_QUIET_TEST",
        "-d", "KWS_220_BATCH_TRACE",
        "-i", VQ04_SRC_INC.as_posix(),
        "-i", ROOT.as_posix(),
        "-prj", prj.as_posix(),
    ]
    xelab_cmd = [
        str(XSIM_BIN / "xelab.bat"), "kws_soc_top_tb",
        "-s", "snap_vq04_sdcim_soc", "--debug", "off",
        "--timescale", "1ns/1ps", "--mt", "2",
    ]
    fix_p = VQ04_FIXTURE.as_posix()
    xsim_cmd = [
        str(XSIM_BIN / "xsim.bat"), "snap_vq04_sdcim_soc",
        "-runall", "--onerror", "quit", "--onfinish", "quit", "--nosignalhandlers",
        "-testplusarg", f'"FIXTURE={fix_p}"',
        "-testplusarg", f'"FIXTURE_DIR={fix_p}"',
        "-testplusarg", '"SEED=1"',
    ]

    for step, cmd in [("xvlog", xvlog_cmd), ("xelab", xelab_cmd), ("xsim", xsim_cmd)]:
        print(f"=== [VQ04 SoC+SA-SDCIM] Running {step} ===", flush=True)
        p = subprocess.run(cmd, cwd=str(BUILD_DIR), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        (BUILD_DIR / f"{step}.log").write_text(p.stdout, encoding="utf-8")
        if p.returncode != 0:
            print(f"[FAIL {step}]")
            print(p.stdout[-3000:])
            sys.exit(p.returncode)

    sim_txt = (BUILD_DIR / "xsim.log").read_text(encoding="utf-8", errors="replace")
    passed = ("kws_soc_top_tb PASS" in sim_txt) and not re.search(r"(?im)^\s*(fatal|error):|\$fatal", sim_txt)
    pass_lines = [ln for ln in sim_txt.splitlines() if any(k in ln for k in ("PASS", "QUIET", "BATCH_PUB", "checks"))]

    summary = {
        "timestamp_utc": datetime.now(timezone.utc).isoformat(),
        "elapsed_s": round(time.time() - t0, 2),
        "testbench": "kws_soc_top_tb (abi2_kws_axi_top INTERNAL_SDCIM_EN=1, K_PRUNE_PROG=1, QUIET_ENABLE=1)",
        "model": "VQ04/PQ04 (55,360 PCM samples, 345 FE frames, 16 quiet-skipped frames, 4,839-cycle restore, 229 sparse records)",
        "passed": passed,
        "key_lines": pass_lines[-20:],
    }
    (OUT_DIR / "vq04_soc_sdcim_summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    print("\n".join(pass_lines[-10:]), flush=True)
    if not passed:
        print("[FAIL] kws_soc_top_tb PASS marker not found!")
        sys.exit(1)
    print(f"VQ04 SoC + SA-SDCIM PASS in {summary['elapsed_s']}s!", flush=True)


if __name__ == "__main__":
    main()
