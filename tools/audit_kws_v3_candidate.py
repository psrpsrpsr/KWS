"""Read-only graph/asset audit for the proposed V3 model (not an ABI exporter)."""
from __future__ import annotations
import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import re
import sys
import numpy as np

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))


def baseline_audit():
    from tools.kws_abi2_reference import abi
    path = ROOT / "generated/stream/kws_stream_caf1_schedule.svh"
    raw = re.findall(r"kws_stream_raw_descriptor = 128.h([0-9a-f]+)", path.read_text())
    descs = [abi.unpack_descriptor(bytes.fromhex(h)[::-1]) for h in raw]
    convs = [d for d in descs if d["opcode"] in (1, 2, 3, 7)]
    def k(d):
        return (2 * d["kernel_h_code"] + 1) * (2 * d["kernel_w_code"] + 1) * (1 if d["opcode"] == 3 else d["cin"])
    dense = [d for d in convs if d["opcode"] != 3]
    profiles = {}
    for n, m in [(64, 8), (32, 4)]:
        groups = sum((d["cout"] + m - 1) // m for d in dense)
        profiles[f"N{n}_M{m}"] = dict(oc_groups_per_frame=groups,
            global_writes_per_frame=groups * (n // 2),
            global_write_payload_bytes_per_frame=groups * n * m,
            compute_requests_per_frame=sum(((d["cout"] + m - 1) // m) * d["hout"] for d in dense))
    return dict(rom_sha256=hashlib.sha256(path.read_bytes()).hexdigest(),
                conv_count=len(convs), dense_count=len(dense),
                weight_elements=sum(k(d) * d["cout"] for d in convs),
                convolution_macs_per_frame=sum(k(d) * d["cout"] * d["hout"] for d in convs),
                profiles=profiles)


def audit(root: Path):
    manifest = json.loads((root / "network.json").read_text(encoding="utf-8"))
    checksums = json.loads((root / "SHA256SUMS.json").read_text(encoding="utf-8"))
    for name, digest in checksums.items():
        assert hashlib.sha256((root / name).read_bytes()).hexdigest() == digest, name
    arrays = np.load(root / "tensors.npz", allow_pickle=False)
    rows = []
    history = 0
    lookback = 0

    def sequence(names, shape):
        nonlocal history, lookback
        channels, height = shape
        for name in names:
            op = manifest["ops"][name]
            if op["type"] != "conv":
                continue
            weight = arrays[name + "_w"]
            oc, ic_per_group, kh, kw = weight.shape
            assert ic_per_group * op["groups"] == channels
            dh, dw = op["dilation"]
            sh, sw = op["stride"]
            assert sw == 1
            out_h = (height + 2 * op["padding"][0] - dh * (kh - 1) - 1) // sh + 1
            dw_op = op["groups"] == channels and ic_per_group == 1 and oc == channels and channels > 1
            k = kh * kw * ic_per_group
            rows.append(dict(name=name, engine="NFU_DW" if dw_op else "CIM",
                             cin=channels, cout=oc, hout=out_h, k=k,
                             weight_bytes=int(weight.nbytes), mac_per_frame=out_h * oc * k))
            if kw > 1:
                assert op["causal"]
                history += (kw - 1) * dw * channels * height
                lookback += (kw - 1) * dw
            channels, height = oc, out_h
        return channels, height

    shape = sequence(manifest["head"], (1, 40))
    for block in manifest["blocks"]:
        aux = sequence(block["frequency"], shape)
        temporal = sequence(block["temporal"], (aux[0], 1))
        assert temporal == (aux[0], 1)
        if not block["transition"]:
            assert shape == aux
        shape = aux
    shape = sequence(manifest["classifier"], shape)
    pool_channels = shape[0]
    sequence(["classifier.5"], (pool_channels, 1))
    dense = [row for row in rows if row["engine"] == "CIM"]
    profiles = {}
    for n, m in [(64, 8), (32, 4)]:
        groups = sum((r["cout"] + m - 1) // m for r in dense)
        profiles[f"N{n}_M{m}"] = dict(
            compatible=all(r["k"] <= n for r in dense),
            oc_groups_per_frame=groups,
            global_writes_per_frame=groups * (n // 2),
            global_write_payload_bytes_per_frame=groups * n * m,
            compute_requests_per_frame=sum(((r["cout"] + m - 1) // m) * r["hout"] for r in dense))
    return dict(scope="Static graph audit; one steady-state feature column and one pooled FC per frame; not compiled ABI2, RTL cycles or power",
                package_files_verified=len(checksums), package_hashes=checksums,
                manifest_sha256=hashlib.sha256((root / "network.json").read_bytes()).hexdigest(),
                operator_types=dict(Counter(op["type"] for op in manifest["ops"].values())),
                conv_count=len(rows), dense_count=len(dense), max_dense_k=max(r["k"] for r in dense),
                weight_elements=sum(r["weight_bytes"] for r in rows),
                convolution_macs_per_frame=sum(r["mac_per_frame"] for r in rows),
                dense_macs_per_frame=sum(r["mac_per_frame"] for r in dense),
                convolution_history_int8_bytes=history,
                feature_lookback_frames=lookback, first_full_window_frame_0based=100 + lookback,
                pool_channels=pool_channels,
                unused_silu_array_bytes=int(arrays["silu_lut"].nbytes),
                profiles=profiles, convolutions=rows, caf1_baseline=baseline_audit())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--package", type=Path, default=Path("model/hamming_qat_integer_with_source_1021"))
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    result = audit(args.package)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open("x", encoding="utf-8", newline="\n") as stream:
        json.dump(result, stream, indent=2)
        stream.write("\n")
    print(json.dumps({k: v for k, v in result.items() if k not in ("package_hashes", "convolutions")}, indent=2))
