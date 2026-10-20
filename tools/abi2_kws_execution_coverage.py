"""Independent fixed-program execution coverage: 69 observed descriptors x 2 events.

The expected map validates observed command data; it never creates a coverage hit.
This scope is separate from ABI2's 129 control/recovery bins and numerical coverage.
"""
from __future__ import annotations
from collections import Counter
import hashlib
import json
import math
from pathlib import Path
import re

from tools.abi2_uvm_fixture import ROOT, FIXTURE_SHA, IMAGE_SHA, SIDECAR_SHA, decode_mem, require

SCHEMA = "abi2-kws-execution-v1"
COUNT = 69
TOTAL = COUNT * 2
FLAGS = ("last", "phase_barrier", "swap_on_done", "has_shortcut", "fuse_bias",
         "fuse_bn", "fuse_ssn", "fuse_relu", "fuse_silu")


def sha(raw):
    return hashlib.sha256(raw).hexdigest()


def inventory(path):
    path = Path(path).resolve()
    raw = path.read_bytes()
    return dict(path=str(path), bytes=len(raw), sha256=sha(raw))


def build_manifest(root=ROOT):
    """Authenticate fixed inputs, independently extract fields using JSON bit definitions.

    No RTL decoder or reference-runtime descriptor helper is used. The complete
    runner additionally calls authenticate(), including independent logits replay.
    """
    root = Path(root)
    sources = []

    def read(relative, expected=None):
        path = root / relative
        raw = path.read_bytes()
        require(expected is None or sha(raw) == expected, f"SHA mismatch: {relative}")
        sources.append(inventory(path))
        return raw

    fixture_path = "build/w8a8_rtl_fixture_s0/"
    fixture = json.loads(read(fixture_path + "fixture_manifest.json", FIXTURE_SHA))
    sidecar = json.loads(read("build/w8a8_program/manifest.json", SIDECAR_SHA))
    image = read("build/w8a8_program/model_image.bin", IMAGE_SHA)
    spec = json.loads(read("spec/abi2/kws_npu_abi2.json", sidecar["abi_schema_sha256"]))
    require(spec["limits"]["production_descriptor_count"] == COUNT and
            sidecar["descriptor_count"] == COUNT and fixture["counts"]["descriptor"] == COUNT,
            "fixed69 scope mismatch")
    artifacts = {e["file"]: e for e in fixture["artifacts"]}
    raw = read(fixture_path + "descriptors.mem", artifacts["descriptors.mem"]["sha256"])
    payload = decode_mem(raw, 128, COUNT)
    section = next(s for s in sidecar["sections"] if s["name"] == "DESCRIPTOR")
    require(payload == image[section["offset"]:section["offset"] + section["length"]] and
            sha(payload) == section["sha256"] == artifacts["descriptors.mem"]["payload_sha256"],
            "descriptor image/payload mismatch")
    index = json.loads(read(fixture_path + "post_descriptor_index.json",
                           artifacts["post_descriptor_index.json"]["sha256"]))
    require(index["count"] == COUNT and len(index["entries"]) == COUNT, "post index count")
    op_names = {v: k for k, v in spec["enums"]["opcode"]["values"].items()}
    engine_names = {v: k for k, v in spec["enums"]["engine"]["values"].items()}
    entries = []
    for i in range(COUNT):
        word = int.from_bytes(payload[i*16:(i+1)*16], "little")
        fields = {f["name"]: (word >> (32*f["word"] + f["lsb"])) & ((1 << f["width"]) - 1)
                  for f in spec["descriptor"]["fields"]}
        post = index["entries"][i]
        require(post["descriptor_index"] == i, "post index order")
        opcode = op_names[fields["opcode"]]
        engine = engine_names[fields["engine"]]
        require(engine == ("CIM" if opcode in ("CONV2D", "PWCONV", "FC") else "NFU"),
                "fixed program engine policy")
        width_out = 1 if opcode == "GAP_W" else fields["width"]
        output_count = width_out * fields["hout"] * fields["cout"]
        require(output_count == post["elements"] and
                post["export_shape_whc"] == [width_out, fields["hout"], fields["cout"]],
                f"decoded/index geometry mismatch at {i}")
        require(fields["last"] == int(i == COUNT-1), "last descriptor mismatch")
        require(fields["fuse_bn"] == 0, "unsupported unfolded batch norm")
        flags = sum(fields[name] << b for b, name in enumerate(FLAGS))
        # Layout is local observer interchange, not a new hardware ABI.
        check_word = fields["opcode"] | (fields["engine"] << 5) | (flags << 7) | (output_count << 16)
        tensor = post["source_tensor"]
        boundary = (i == 0 or tensor.endswith(".residual") or ".classifier_" in tensor or
                    tensor.endswith(".logits"))
        entries.append(dict(descriptor_index=i, opcode=fields["opcode"], opcode_name=opcode,
                            engine=fields["engine"], engine_name=engine, flags=flags,
                            flag_values={name: fields[name] for name in FLAGS},
                            output_count=output_count, source_tensor=tensor,
                            graph_node_index=post["graph_node_index"], network_boundary=boundary,
                            check_word=f"{check_word:016x}"))
    hist = dict(Counter(e["opcode_name"] for e in entries))
    require(hist == dict(CONV2D=1, PWCONV=17, DWCONV=25, AVGPOOL_H=12, RESADD=12, GAP_W=1, FC=1),
            "unexpected fixed program operator histogram")
    require(sum(e["network_boundary"] for e in entries) == 17, "network boundary map")
    return dict(schema=SCHEMA, scope="fixed_sample0_execution_not_numeric_or_all_network_corners",
                descriptor_count=COUNT, total_bins=TOTAL, bin_id="2*observed_descriptor_index+event",
                event_codes={"accept": 0, "successful_retire": 1}, entries=entries,
                model_id=sidecar["model_id"], program_id=sidecar["program_id"], numeric_profile=2,
                opcode_histogram=hist, engine_histogram=dict(Counter(e["engine_name"] for e in entries)),
                sources=sources, no_exclusions="NOP/COPY absent from this fixed program, not waived generic NPU obligations",
                limitations=["Not merged with the existing 129-bin ABI2 scope",
                             "17 layer labels are projections of descriptor hits, not extra denominator bins",
                             "Execution coverage alone does not prove arithmetic boundaries or model accuracy"])


def publish_manifest(directory, manifest):
    directory = Path(directory)
    directory.mkdir(parents=True, exist_ok=False)
    path = directory / "execution_manifest.json"
    path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    mem = directory / "execution_map.mem"
    mem.write_text("".join(e["check_word"] + "\n" for e in manifest["entries"]), encoding="ascii")
    return path, mem


def parse(log, manifest, expected_jobs=1):
    """Replay raw observed events independently and reconcile native coverage/counts.

    Every accepted event belongs to a real execution-start epoch/submission/job.
    Full success requires an ordered complete job, not unions of partial jobs.
    """
    require(manifest["schema"] == SCHEMA and manifest["total_bins"] == TOTAL, "manifest scope")
    require(expected_jobs > 0, "non-vacuous expected jobs")
    require("ABI2_KWS_EXEC_FAIL" not in log, "observer emitted failure")
    active = pending = None
    starts = successes = cancellations = 0
    counts = [0] * TOTAL
    summaries = []
    maps = 0
    reported = {}
    witnesses = {i: [] for i in range(TOTAL)}
    completed = []
    ordinal = 0
    for line in log.splitlines():
        if not line.startswith("ABI2_KWS_EXEC_"):
            continue
        tokens = line.split()
        kind = tokens[0].removeprefix("ABI2_KWS_EXEC_")
        pairs = [token.split("=", 1) for token in tokens[1:]]
        require(all(len(p) == 2 for p in pairs) and len({p[0] for p in pairs}) == len(pairs),
                "malformed or duplicate event fields")
        values = dict(pairs)
        expected_fields = {
            "MAP": "count total", "START": "seq epoch submission job count model program profile generation",
            "ACCEPT": "seq epoch submission job descriptor tag opcode engine flags output_count",
            "RETIRE": "seq epoch submission job descriptor tag error produced",
            "RESULT": "seq epoch submission job success error retired cim nfu barriers swaps",
            "CANCEL": "seq epoch submission job pending", "HIT": "id count",
            "SUMMARY": "total hit events native starts successes cancelled active pending failures"}
        require(kind in expected_fields and set(values) == set(expected_fields[kind].split()),
                "unknown record or wrong event fields")
        try:
            v = {k: float(x) if k == "native" else int(x) for k, x in values.items()}
        except ValueError as exc:
            raise ValueError("non-numeric observer event") from exc
        require(all(math.isfinite(x) and x >= 0 for x in v.values()), "nonfinite/negative event value")
        if kind == "MAP":
            maps += 1
            require(maps == 1 and v == dict(count=COUNT, total=TOTAL), "duplicate/wrong check map declaration")
            continue
        if kind in ("START", "ACCEPT", "RETIRE", "RESULT", "CANCEL"):
            require(maps == 1 and v["job"] < 2**16, "missing map declaration or bad job ID")
            ordinal += 1
            require(v["seq"] == ordinal, "event sequence gap/duplicate")
        if kind == "START":
            require(active is None and pending is None, "overlapping execution jobs")
            starts += 1
            require(v["submission"] == starts and v["count"] == COUNT, "start submission/count")
            require(v["model"] == manifest["model_id"] and v["program"] == manifest["program_id"] and
                    v["profile"] == manifest["numeric_profile"], "wrong program metadata")
            active = dict(key=(v["epoch"], v["submission"], v["job"]), accepted=0, retired=0,
                          cim=0, nfu=0, barriers=0, swaps=0)
        elif kind in ("ACCEPT", "RETIRE", "RESULT", "CANCEL"):
            require(active is not None and
                    (v["epoch"], v["submission"], v["job"]) == active["key"], "orphan/wrong job identity")
            if kind == "ACCEPT":
                i = v["descriptor"]
                require(pending is None and 0 <= i < COUNT and i == active["accepted"] and
                        v["tag"] == i, "duplicate/out-of-order/unexpected acceptance")
                e = manifest["entries"][i]
                require(all(v[k] == e[k] for k in ("opcode", "engine", "flags", "output_count")),
                        "observed command does not match authenticated descriptor map")
                pending = dict(v)
                active["accepted"] += 1
                active["cim" if v["engine"] == 2 else "nfu"] += 1
                active["barriers"] += (v["flags"] >> 1) & 1
                active["swaps"] += (v["flags"] >> 2) & 1
                bin_id = 2*i
            elif kind == "RETIRE":
                require(pending is not None and all(v[k] == pending[k] for k in ("descriptor", "tag")),
                        "retire identity has no matching accepted command")
                require(v["error"] == 0 and v["produced"] == pending["output_count"],
                        "failed or wrong-count retirement")
                active["retired"] += 1
                bin_id = 2*v["descriptor"] + 1
                pending = None
            elif kind == "RESULT":
                require(pending is None and v["success"] == 1 and v["error"] == 0 and
                        active["accepted"] == active["retired"] == COUNT and
                        all(v[k] == active[k] for k in ("retired", "cim", "nfu", "barriers", "swaps")),
                        "incomplete/failed/inconsistent execution result")
                require((v["cim"], v["nfu"], v["barriers"], v["swaps"]) == (19, 50, 44, 20),
                        "fixed69 result histogram")
                successes += 1
                completed.append(active)
                active = None
                continue
            else:
                require(v["pending"] == int(pending is not None), "cancel pending mismatch")
                cancellations += 1
                active = pending = None
                continue
            counts[bin_id] += 1
            witnesses[bin_id].append(dict(epoch=v["epoch"], submission=v["submission"],
                                          job_id=v["job"], op_tag=v["tag"], event_sequence=v["seq"]))
        elif kind == "HIT":
            require(0 <= v["id"] < TOTAL and v["id"] not in reported and v["count"] > 0,
                    "duplicate/invalid hit")
            reported[v["id"]] = v["count"]
        elif kind == "SUMMARY":
            summaries.append(v)
        else:
            raise ValueError(f"unknown observer record {kind}")
    require(maps == 1 and len(summaries) == 1, "missing/duplicate map or observer summary")
    s = summaries[0]
    hit = sum(c > 0 for c in counts)
    require(active is None and pending is None and successes == expected_jobs and starts == successes + cancellations,
            "pending/vacuous/wrong completed job count")
    require(reported == {i: c for i, c in enumerate(counts) if c}, "hit counts differ from observed events")
    require(s["total"] == TOTAL and s["hit"] == hit and s["events"] == sum(counts) and
            s["starts"] == starts and s["successes"] == successes and s["cancelled"] == cancellations and
            s["active"] == s["pending"] == s["failures"] == 0, "summary reconciliation failed")
    require(abs(s["native"] - 100*hit/TOTAL) <= 0.011, "native covergroup percentage mismatch")
    return dict(schema=SCHEMA, total=TOTAL, hit=hit, percent=round(100*hit/TOTAL, 6),
                event_counts=counts, native_percent=s["native"], successful_jobs=successes,
                cancelled_jobs=cancellations, completed_jobs=completed,
                bins=[dict(id=i, descriptor_index=i//2, event="accept" if i % 2 == 0 else "successful_retire",
                           count=c, witnesses=witnesses[i]) for i, c in enumerate(counts)],
                network_boundaries=[dict(descriptor_index=e["descriptor_index"], tensor=e["source_tensor"],
                                         retired=counts[2*e["descriptor_index"]+1] > 0)
                                    for e in manifest["entries"] if e["network_boundary"]])
