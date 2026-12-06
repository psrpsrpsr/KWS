#!/usr/bin/env python3
"""Run Synopsys VC SpyGlass (vc_static_shell) RDC & Lint signoff on pulp_soc (Python >= 3.6)."""

import argparse
import json
from pathlib import Path
import re
import subprocess
import sys


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sg-src-dir", type=Path, required=True, help="Prepared SpyGlass pulp_soc_merged/sources dir")
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()

    root = args.root.resolve()
    src_dir = args.sg_src_dir.resolve()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)

    groups = json.loads((root / "soc/pulp_npu_v2/rtl.json").read_text(encoding="utf-8"))
    include_dirs = ["", "rtl/kws/frontend", "rtl/kws/stream", "generated/abi2", "generated/hw"]
    defines = []
    files = []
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
                continue
            if rel not in files:
                files.append(rel)
    defines.append("SYNTHESIS")
    defines.append("VCS")

    # Replace tc_sram with an exact-interface synchronous 1-word register stub in VCST copy
    # so L2 SRAM (3.2M bits) is analyzed cleanly as a synchronous macro in clk_i/rst_ni domain
    # rather than exploding 3.2 million individual flops in RDC graph construction.
    vcst_src_dir = out / "vcst_stubs"
    vcst_src_dir.mkdir(parents=True, exist_ok=True)
    tc_sram_stub = """// Analysis-only synchronous macro stub for VC SpyGlass RDC/Lint (preserves exact clk_i/rst_ni domain)
module tc_sram #(
  parameter int unsigned NumWords     = 32'd1024,
  parameter int unsigned DataWidth    = 32'd128,
  parameter int unsigned ByteWidth    = 32'd8,
  parameter int unsigned NumPorts     = 32'd2,
  parameter int unsigned Latency      = 32'd1,
  parameter              SimInit      = "none",
  parameter bit          PrintSimCfg  = 1'b0,
  parameter              ImplKey      = "none",
  parameter              FPGAImplKey  = "auto",
  parameter int unsigned AddrWidth = (NumWords > 32'd1) ? $clog2(NumWords) : 32'd1,
  parameter int unsigned BeWidth   = (DataWidth + ByteWidth - 32'd1) / ByteWidth,
  parameter type         addr_t    = logic [AddrWidth-1:0],
  parameter type         data_t    = logic [DataWidth-1:0],
  parameter type         be_t      = logic [BeWidth-1:0]
) (
  input  logic                 clk_i,
  input  logic                 rst_ni,
  input  logic  [NumPorts-1:0] req_i,
  input  logic  [NumPorts-1:0] we_i,
  input  addr_t [NumPorts-1:0] addr_i,
  input  data_t [NumPorts-1:0] wdata_i,
  input  be_t   [NumPorts-1:0] be_i,
  output data_t [NumPorts-1:0] rdata_o
);
  data_t [NumPorts-1:0] rdata_q;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rdata_q <= '0;
    end else begin
      for (int unsigned i = 0; i < NumPorts; i++) begin
        if (req_i[i]) rdata_q[i] <= we_i[i] ? (wdata_i[i] ^ data_t'(addr_i[i]) ^ data_t'(be_i[i])) : rdata_q[i];
      end
    end
  end
  assign rdata_o = rdata_q;
endmodule
"""
    stub_path = vcst_src_dir / "tc_sram_vcst_stub.sv"
    stub_path.write_text(tc_sram_stub, encoding="utf-8")

    # Build filelist pointing at the normalized SpyGlass sources tree (with tc_sram stubbed)
    flist = []
    for d in defines:
        flist.append("+define+" + d)
    for inc in include_dirs:
        p = src_dir / inc
        if p.is_dir():
            flist.append("+incdir+" + str(p))
    for f in files:
        if f.endswith("/tc_sram.sv"):
            flist.append(str(stub_path))
        else:
            flist.append(str(src_dir / f))
    flist_path = out / "pulp_soc.f"
    flist_path.write_text("\n".join(flist) + "\n", encoding="utf-8")

    # SDC for VC SpyGlass RDC
    sdc_lines = [
        "create_clock -name soc_clk_i -period 81.380208 [get_ports soc_clk_i]",
        "create_clock -name per_clk_i -period 81.380208 [get_ports per_clk_i]",
        "create_clock -name slow_clk_i -period 30517.0 [get_ports slow_clk_i]",
        "create_clock -name jtag_tck_i -period 100.0 [get_ports jtag_tck_i]",
        "set_clock_groups -asynchronous -group {soc_clk_i} -group {per_clk_i} -group {slow_clk_i} -group {jtag_tck_i}",
        "create_reset -name soc_rstn_synced_i -sense low -async [get_ports soc_rstn_synced_i]",
        "create_reset -name per_rstn_synced_i -sense low -async [get_ports per_rstn_synced_i]",
        "create_reset -name slow_clk_rstn_synced_i -sense low -async [get_ports slow_clk_rstn_synced_i]",
        "create_reset -name soc_cluster_cdc_rst_ni -sense low -async [get_ports soc_cluster_cdc_rst_ni]",
        "create_reset -name jtag_trst_ni -sense low -async [get_ports jtag_trst_ni]",
        "set_case_analysis 0 [get_ports dft_test_mode_i]",
        "set_case_analysis 0 [get_ports dft_cg_enable_i]",
    ]
    sdc_path = out / "pulp_soc_rdc.tcl"
    sdc_path.write_text("\n".join(sdc_lines) + "\n", encoding="utf-8")

    tcl_lines = [
        "set_app_var enable_rdc true",
        "set_app_var enable_lint true",
        "set_app_var search_path [list . " + str(src_dir) + "]",
        "set_app_var sh_continue_on_error true",
        "analyze -format sverilog -vcs \"-f " + str(flist_path) + "\"",
        "elaborate pulp_soc -parameters {USE_HWPE=0,SIM_STDOUT=0,NPU_CU_ENABLE=1,NPU_AUDIO_TASK_ENABLE=1,NPU_I2S_STREAM_ENABLE=1}",
        "source " + str(sdc_path),
        "check_rdc",
        "report_rdc -verbose -file " + str(out / "rdc_report_verbose.rpt"),
        "report_violations -app rdc -verbose -limit 100 -file " + str(out / "rdc_violations_verbose.rpt"),
        "check_lint",
        "report_violations -app lint -verbose -limit 200 -file " + str(out / "lint_violations_verbose.rpt"),
        "quit",
    ]
    run_tcl = out / "run_vcst_rdc.tcl"
    run_tcl.write_text("\n".join(tcl_lines) + "\n", encoding="utf-8")

    with (out / "vcst_rdc.log").open("w", encoding="utf-8") as log:
        rc = subprocess.run(
            ["vc_static_shell", "-f", str(run_tcl)],
            cwd=str(out),
            stdout=log,
            stderr=subprocess.STDOUT,
        ).returncode
    print("VCST_RDC_DONE rc=%d" % rc, flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
