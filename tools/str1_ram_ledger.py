"""Compute declared RAM-array capacity for the V3 STR1-only SoC NPU wrapper.

This is an explicit, source-checked logical ledger, not a synthesis area report.
It excludes ROM, ordinary packet/control registers and the external CIM macro.
"""
from __future__ import annotations

import argparse
from datetime import datetime
import hashlib
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]


def make_ledger():
    sources = {}

    def source(path):
        if path not in sources:
            raw = (ROOT / path).read_bytes()
            sources[path] = {"sha256": hashlib.sha256(raw).hexdigest(), "bytes": len(raw),
                             "text": raw.decode("utf-8")}
        return sources[path]["text"]

    def number(path, name):
        match = re.search(r"\b" + name + r"\s*=\s*(\d+)\s*[;,)]", source(path))
        if not match:
            raise ValueError(f"literal parameter not found: {path}:{name}")
        return int(match[1])

    def check(path, text):
        if text not in source(path):
            raise ValueError(f"storage structure changed, re-audit required: {path}: {text}")

    abi = "generated/abi2/kws_npu_abi2_pkg.sv"
    rom = "generated/stream/kws_stream_vb31_schedule.svh"
    model = "rtl/kws/compute/abi2_model_mem.sv"
    spad = "rtl/v1/abi2/activation_spad_a8.sv"
    desc = "rtl/v1/abi2/abi2_descriptor_store.sv"
    state = "rtl/kws/stream/kws_stream_state_store.sv"
    nfu = "rtl/kws/compute/abi2_nfu_engine.sv"
    cim = "rtl/kws/compute/abi2_cim_dense_engine.sv"
    pcm = "rtl/kws/frontend/kws_fe_continuous_pcm_ring.sv"
    scratch = "rtl/kws/frontend/kws_fe_sram_sp.sv"
    fe = "rtl/kws/frontend/kws_fe_continuous_top.sv"
    mel = "rtl/kws/frontend/kws_fe_power_mel.sv"
    fifo = "rtl/kws/soc/kws_i2s_async_fifo.sv"
    quiet_gate = "rtl/kws/stream/kws_quiet_frame_gate.sv"
    writer = "rtl/kws/soc/kws_stream_result_writer.sv"
    soc_abi = "generated/soc/kws_soc_pkg.sv"
    identity = "rtl/kws/soc/kws_soc_identity_csr.sv"
    dual = "rtl/kws/stream/kws_npu_stream_top.sv"
    runtime = "rtl/kws/compute/abi2_runtime_pkg.sv"
    banks = number(abi, "SPAD_BANK_COUNT")
    params = number(abi, "PARAMETER_RECORD_COUNT")
    # Check instantiated hierarchy as well as declarations. The model/fabric
    # are shared; only stream history remains in the production hierarchy.
    for fragment in ("abi2_model_mem u_model",
                     "kws_stream_state_store #(.ENTRIES(STREAM_TOTAL_ENTRIES)) u_state"):
        check(dual, fragment)
    top='rtl/kws/soc/abi2_kws_axi_top.sv'
    check(top, "parameter bit QUIET_ENABLE = 1'b0")
    check(top, 'kws_npu_stream_top #(.QUIET_ENABLE(QUIET_ENABLE)')
    check(top, '.QUIET_FIFO_DEPTH(QUIET_FIFO_DEPTH)) u_core')
    check(dual, 'kws_quiet_frame_gate #(.FIFO_DEPTH(QUIET_FIFO_DEPTH)) u_gate')
    check(quiet_gate, 'logic [319:0] fifo_data_q [0:FIFO_DEPTH-1]')
    check(quiet_gate, 'logic [31:0] fifo_frame_q [0:FIFO_DEPTH-1]')
    check(quiet_gate, 'logic fifo_restore_q [0:FIFO_DEPTH-1]')
    for name in ('abi2_kws_dual_core','activation_spad_a8','abi2_descriptor_store','abi2_axi_dma'):
        if re.search(r'\b'+name+r'\s+(?:#\s*\(|\w+\s*\()',source(top)+'\n'+source(dual)):
            raise ValueError('Finite hierarchy reintroduced: '+name)
    hw=json.loads(source('spec/hw/kws_macro_profiles.json'))
    profile=hw['profiles'][hw['default']]
    check(model, "logic [127:0] parameter_mem [0:SPAD_BANK_COUNT-1][0:PARAMETER_ROWS-1]")
    check(model, "logic [7:0] lut_mem [0:LUT_BACKING_SECTION_BYTES-1]")
    check(model, "logic [7:0] mem [0:WEIGHT_ROWS-1]")
    check(state, "logic [7:0] mem [0:ENTRIES-1]")
    for name in ("act_a_mem", "act_b_mem"):
        check(spad, f"logic [31:0] {name} [0:SPAD_BANK_COUNT-1][0:ACT_PHYSICAL_ROWS-1]")
    for name in ("f1_p0_mem", "f1_p1_mem"):
        check(spad, f"logic [31:0] {name} [0:SPAD_BANK_COUNT-1][0:F1_PHYSICAL_ROWS-1]")
    for name in ("descriptor_bank0_mem", "descriptor_bank1_mem"):
        check(desc, f"logic [127:0] {name} [0:DESCRIPTOR_COUNT_MAX-1]")
    check(nfu, "logic [127:0] dw_weight_rows_q [0:DW_WEIGHT_CACHE_ROWS-1]")
    check(nfu, "(MAX_DW_WEIGHT_BYTES + 2*WEIGHT_LINE_BYTES - 2) / WEIGHT_LINE_BYTES")
    check(cim, "logic [7:0] mem [0:CIM_ICP-1]")
    check(cim, "bank < 2*CIM_M")
    check(pcm, "logic [15:0] pcm_mem [0:1023]")
    check(scratch, "logic [DATA_W-1:0] mem [0:DEPTH-1]")
    check(fe, "kws_fe_sram_sp #(.ADDR_W(12),.DEPTH(512),.TAG_W(40)) scratch")
    check(mel, "logic [63:0] accum[0:39]")
    check(fifo, "logic [48:0] mem [0:(1<<ADDR_BITS)-1]")
    check(writer, "localparam integer RECORD_BITS=RECORD_BYTES*8;")
    check(writer, "logic [RECORD_BITS-1:0] fifo [0:DEPTH-1]")
    check(runtime, "(2 * int'(ABI2_KERNEL_CODE_K5)) + 1")
    check(abi, "ABI2_KERNEL_CODE_K5 = 2'h2")
    rows = (number(abi, "DESC_CIN_MAX") * 5 ** 2 + 30) // 16
    entries = number(rom, "STREAM_TOTAL_ENTRIES")
    quiet_fifo_slots = number(top, "QUIET_FIFO_DEPTH")
    items = []

    def add(name, bits, formula, path, category):
        assert bits % 8 == 0
        items.append({"name": name, "bits": bits, "bytes": bits//8,
                      "formula": formula, "source": path, "category": category})

    add("Shared model weights", banks * number(abi,"WEIGHT_BANK_SECTION_BYTES") * 8,
        "4 banks x 2048 bytes", model, "shared_compute")
    add("Shared parameter records", params * 128, "2048 records x 128 bits", model, "shared_compute")
    add("Shared LUT backing", number(abi,"LUT_BACKING_SECTION_BYTES") * 8,
        "3072 bytes", model, "shared_compute")
    add("VB31 streaming history/state", banks * entries * 8,
        f"{banks} banks x {entries} bytes", state, "stream_compute")
    add("DW weight cache", rows * 128, f"{rows} physical lines x 128 bits", nfu, "shared_compute")
    add("CIM programming weight cache", profile['m']*profile['n']*8,
        f"{2*profile['m']} banks x {profile['n']//2} bytes", cim, "shared_compute")
    add("FE PCM ring", 1024*16, "1024 samples x 16 bits", pcm, "frontend")
    add("FE shared FFT scratch", 512*number(scratch,"DATA_W"), "512 words x 64 bits", scratch, "frontend")
    add("FE Mel accumulators", 40*64, "40 accumulators x 64 bits", mel, "frontend")
    fifo_slots = 1 << number(fifo, "ADDR_BITS")
    add("I2S asynchronous FIFO", fifo_slots * 49,
        f"{fifo_slots} slots x (32 data + 1 channel + 16 seq) bits", fifo, "soc_stream")
    result_slots = 1 << number(writer, "FIFO_BITS")
    width = re.search(r"\bRECORD_BYTES\s*=\s*32'h([0-9a-fA-F]+);", source(soc_abi))
    if not width:
        raise ValueError("STR1 record width not found in generated bindings")
    record_bytes = int(width[1], 16)
    add("Logit record FIFO", result_slots * record_bytes * 8,
        f"{result_slots} records x {record_bytes * 8} bits", writer, "soc_stream")
    check(identity,'logic [8191:0] weight_seen;')
    check(identity,'logic [STREAM_PARAMETER_RECORDS-1:0] parameter_seen;')
    check(identity,'logic [(STREAM_LUT_BYTES>0?STREAM_LUT_BYTES:1)-1:0] lut_seen;')
    seen=8192+number(rom,'STREAM_PARAMETER_RECORDS')+max(1,number(rom,'STREAM_LUT_BYTES'))
    subtotal = {}
    for item in items:
        subtotal[item["category"]] = subtotal.get(item["category"],0) + item["bytes"]
    return {"schema":"kws_str1_ram_ledger_v1", "profile":"VB31 STR1-only "+hw['default'],
            "scope":"Declared logical RAM arrays; no physical memory mapping claimed",
            "items":items, "bytes_by_category":subtotal, "total_ram_array_bytes":sum(subtotal.values()),
            "separate_register_state":{"model_coverage_bitmap_bits":seen,
                "gap_sum_and_work_bits":2*number(abi,"DESC_COUT_MAX")*32},
            "optional_quiet_gate": {"frame_fifo_slots": quiet_fifo_slots,
                "frame_fifo_payload_bits": quiet_fifo_slots * (320 + 32 + 1),
                "assembly_payload_bits": 320},
            "external_l2_bytes_per_session":f"128 descriptor + 64 control + {record_bytes} * ring_slots (no PCM L2 staging)",
            "exclusions":["external CIM Macro array", "SoC L2/CPU/cache/boot memories",
                          "constant ROMs and schedule logic", "ordinary packet/control/pipeline registers",
                          "SRAM macro/FPGA BRAM padding, ECC and physical mapping overhead"],
            "sources":[{"path":path,"sha256":v["sha256"],"bytes":v["bytes"]} for path,v in sources.items()]}


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--output", type=Path)
    args=p.parse_args()
    report=make_ledger()
    path=args.output or ROOT/"build"/("str1-ram-ledger-"+datetime.now().strftime("%Y%m%d-%H%M%S-%f")+".json")
    path.parent.mkdir(parents=True,exist_ok=True)
    with path.open("x",encoding="utf-8",newline="\n") as f:
        json.dump(report,f,indent=2); f.write("\n")
    print(f"RAM arrays: {report['total_ram_array_bytes']} bytes ({report['total_ram_array_bytes']/1024:.6f} KiB)")
    print(json.dumps(report["bytes_by_category"],indent=2))
    print(path)


if __name__=="__main__":
    main()
