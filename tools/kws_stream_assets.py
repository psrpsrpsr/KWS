#!/usr/bin/env python3
"""SV-friendly stream fixtures, authenticated model banks and continuous PCM.

Column metadata is one 128-bit hexadecimal word per commit:
  [127:96] input frame, [95:64] descriptor, [63:32] byte offset, [31:0] count.
Column bytes are signed A8 in frequency-major/channel-minor order. All offsets
count bytes/elements (not words). Model-bank copies are checked against BOTH
their original fixture manifest and the source production image's sections.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import sys
import wave

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from tools import kws_abi2_reference as packed_ref
from tools import w8a8_bundle_reader as reader
from tools.kws_stream_common import (DEFAULT_BUNDLE, DEFAULT_IMAGE, DEFAULT_MANIFEST,
    DEFAULT_OUT, canonical_bytes, read_json, require, sha256, write_json)
from tools.kws_stream_fixture import _mem_bytes, compare_continuous, export_session
from tools.kws_stream_reference import PackedStream, execute_stream

DEFAULT_FE_TABLES = ROOT/"kws-stream-eval-20261013/bundle/frontend_alternate/frontend"
DEFAULT_MODEL_FIXTURE = ROOT/"build/w8a8_rtl_fixture_s0"


def _hex_words(values, bits):
    mask = (1 << bits)-1
    return "".join(f"{int(value)&mask:0{bits//4}x}\n" for value in values).encode("ascii")


def _json_lines(raw):
    return [json.loads(line) for line in raw.decode("utf-8").splitlines() if line.strip()]


def _checked_file(root, name, records):
    raw = (root/name).read_bytes()
    record = records[name]
    require(sha256(raw) == record["sha256"] and len(raw) == record["bytes"],
            f"fixture file hash/size mismatch: {name}")
    return raw


def export_columns(fixture_dir=DEFAULT_OUT/"fixture"):
    root = Path(fixture_dir)
    fixture = read_json(root/"fixture_manifest.json")
    outputs = []
    for session in fixture["sessions"]:
        number = session["session_id"]
        prefix = f"session{number}"
        data = _checked_file(root, prefix+"_columns.bin", session["files"])
        index = _json_lines(_checked_file(root, prefix+"_columns.jsonl", session["files"]))
        gap_raw = _checked_file(root, prefix+"_gap_sums.bin", session["files"])
        gap_index = _json_lines(_checked_file(root, prefix+"_gap_sums.jsonl", session["files"]))
        require(len(gap_raw) == len(gap_index)*32*4, "bad GAP sum byte count")
        for q, row in enumerate(gap_index):
            require(row["projection_frame"] == q and row["offset"] == q*128 and
                    row["bytes"] == 128, "noncontiguous GAP sum records")
        gap_words = np.frombuffer(gap_raw, dtype="<i4")
        cursor = 0
        previous = (-1,-1)
        for row in index:
            require(row["offset"] == cursor and row["bytes"] > 0, "noncontiguous column data")
            require(row["bytes"] == row["shape_cf"][0]*row["shape_cf"][1], "bad column shape")
            identity = (row["input_frame"], row["descriptor_id"])
            require(identity > previous, "columns are not in frame/descriptor commit order")
            previous = identity
            cursor += row["bytes"]
        require(cursor == len(data), "column stream size mismatch")
        out = root/prefix
        out.mkdir(parents=True, exist_ok=True)
        metadata = [(r["input_frame"] << 96) | (r["descriptor_id"] << 64) |
                    (r["offset"] << 32) | r["bytes"] for r in index]
        counts = (len(index), len(data), session["terminal"]["committed_frames"],
                  session["terminal"]["decisions"])
        payloads = {"column_data.mem": _mem_bytes(data), "column_meta.mem": _hex_words(metadata,128),
                    "column_counts.mem": _hex_words(counts,32),
                    "gap_sums.mem": _hex_words(gap_words,32)}
        pre_data = _checked_file(root, prefix+"_pre_lut.bin", session["files"])
        pre_index = _json_lines(_checked_file(root, prefix+"_pre_lut.jsonl", session["files"]))
        pre_cursor, previous = 0, (-1, -1)
        for row in pre_index:
            identity = (row["input_frame"], row["descriptor_id"])
            require(row["offset"] == pre_cursor and row["bytes"] > 0 and
                    row["bytes"] == row["shape_cf"][0]*row["shape_cf"][1] and
                    identity > previous, "invalid pre-LUT column records")
            previous = identity
            pre_cursor += row["bytes"]
        require(pre_cursor == len(pre_data), "pre-LUT column size mismatch")
        pre_metadata = [(r["input_frame"] << 96) | (r["descriptor_id"] << 64) |
                        (r["offset"] << 32) | r["bytes"] for r in pre_index]
        payloads.update({
            "pre_lut_data.mem": _mem_bytes(pre_data),
            "pre_lut_meta.mem": _hex_words(pre_metadata, 128),
            "pre_lut_counts.mem": _hex_words((len(pre_index), len(pre_data)), 32),
        })
        # Parallel 32-bit arrays make benches without packed metadata equally
        # simple; they encode exactly the same sequence, not a second ordering.
        for name, key in (("frame","input_frame"), ("step","descriptor_id"),
                          ("offset","offset"), ("count","bytes")):
            payloads[f"column_{name}.mem"] = _hex_words((r[key] for r in index),32)
        for name, raw in payloads.items():
            (out/name).write_bytes(raw)
        report = dict(format="kws_stream_sv_column_fixture", version=1, status="PASS",
            session_id=number, schedule_sha256=fixture["schedule_sha256"],
            column_count=len(index), data_bytes=len(data),
            gap_sum_frames=len(gap_index), gap_sum_words=len(gap_words),
            gap_layout="one signed INT32 two's-complement word per line; q*32+channel",
            source_columns_sha256=sha256(data),
            metadata_fields_msb_to_lsb=["input_frame_u32","descriptor_id_u32","byte_offset_u32","byte_count_u32"],
            counts_order=["column_count","data_bytes","input_frames","decisions"],
            data_layout="one A8 byte per line; each column frequency then channel",
            files={name:dict(bytes=len(raw),sha256=sha256(raw)) for name,raw in payloads.items()})
        write_json(out/"column_manifest.json",report)
        outputs.append(report)
    return outputs


def copy_model_banks(source_dir=DEFAULT_MODEL_FIXTURE, out_dir=DEFAULT_OUT/"model",
                     image_path=DEFAULT_IMAGE, manifest_path=DEFAULT_MANIFEST):
    source, out = Path(source_dir), Path(out_dir)
    raw_manifest = (source/"fixture_manifest.json").read_bytes()
    digest_file = (source/"fixture_manifest.sha256").read_text(encoding="ascii").split()
    require(digest_file and digest_file[0] == sha256(raw_manifest), "source fixture manifest hash mismatch")
    fixture = read_json(source/"fixture_manifest.json")
    image, manifest = Path(image_path).read_bytes(), Path(manifest_path).read_bytes()
    require(fixture["sources"]["model_image"]["sha256"] == sha256(image), "source fixture uses another image")
    require(fixture["sources"]["image_manifest"]["sha256"] == sha256(manifest), "source fixture uses another sidecar")
    validated = packed_ref.image_packer.validate_image(image, manifest_bytes=manifest)
    reverse = {code:name for name,code in packed_ref.abi.SECTION_TYPES.items()}
    sections = {reverse[e["section_type"]]:image[e["offset"]:e["offset"]+e["length"]]
                for e in validated["sections"]}
    mapping = [(f"weight_bank{i}.mem",f"WEIGHT_BANK{i}") for i in range(4)]
    mapping += [(f"param_bank{i}.mem",f"PARAMETER_BANK{i}") for i in range(4)]
    mapping += [("lut.mem","LUT_BACKING"),("descriptors.mem","DESCRIPTOR")]
    records = {a["file"]:a for a in fixture["artifacts"]}
    checked = {}
    for name, section in mapping:
        raw = _checked_file(source,name,records)
        record = records[name]
        bits = record["word_bits"]
        words = raw.decode("ascii").split()
        require(len(words) == record["element_count"], f"bad model word count: {name}")
        require(all(len(w) == bits//4 for w in words), f"bad model word width: {name}")
        payload = b"".join(int(word,16).to_bytes(bits//8,"little") for word in words)
        require(len(payload) == record["payload_bytes"] and sha256(payload) == record["payload_sha256"],
                f"decoded model payload hash mismatch: {name}")
        require(payload == sections[section], f"model bank differs from production image: {name}")
        checked[name] = (raw, dict(section=section,word_bits=bits,words=len(words),bytes=len(raw),
                                  sha256=sha256(raw),payload_sha256=sha256(payload)))
    # Do not emit partial model banks if any source check fails.
    out.mkdir(parents=True,exist_ok=True)
    for name,(raw,_) in checked.items():
        (out/name).write_bytes(raw)
    report = dict(format="kws_stream_model_bank_fixture",version=1,status="PASS",
        image_sha256=sha256(image),image_manifest_sha256=sha256(manifest),
        source_fixture_manifest_sha256=sha256(raw_manifest),
        files={name:record for name,(_,record) in checked.items()})
    write_json(out/"model_manifest.json",report)
    return report


def read_pcm_wav(path, samples):
    """Read exact PCM16 input; never resample, pad, normalize or trim a fixture."""
    path = Path(path)
    raw = path.read_bytes()
    import io
    with wave.open(io.BytesIO(raw), "rb") as audio:
        require(audio.getnchannels() == 1 and audio.getsampwidth() == 2 and
                audio.getframerate() == 16000 and audio.getcomptype() == "NONE",
                "PCM WAV must be uncompressed mono 16-bit 16000 Hz")
        require(audio.getnframes() == samples, "PCM WAV sample count differs from --samples")
        payload = audio.readframes(samples)
    require(len(payload) == samples * 2, "truncated PCM WAV payload")
    return np.frombuffer(payload, dtype="<i2").astype(np.int64).tolist(), dict(
        path=str(path.resolve()), sha256=sha256(raw),
        pcm16_payload_sha256=sha256(payload), samples=samples)


def export_pcm(samples=32000, tables_dir=DEFAULT_FE_TABLES, out_dir=DEFAULT_OUT/"pcm_fixture",
               bundle_dir=DEFAULT_BUNDLE, image_path=DEFAULT_IMAGE, manifest_path=DEFAULT_MANIFEST,
               schedule_path=DEFAULT_OUT/"stream_schedule.json", salt=0, pcm_wav=None):
    from tools.kws_continuous_fe_reference import (ContinuousFrontend, complete_frame_count,
        feature_beats, required_samples, stimulus)
    from tools.kws_fe_contract import load_tables
    require(type(samples) is int and complete_frame_count(samples) >= 1, "PCM must complete a frame")
    tables_dir, out = Path(tables_dir), Path(out_dir)
    tables, hashes = load_tables(tables_dir)
    canonical = reader.load_bundle(bundle_dir)
    expected_scale = canonical.manifest["metadata"]["model"]["input"]["scale"]
    require(tables["metadata.network_input_scale"] == [expected_scale], "FE output scale differs from production NPU")
    frontend = ContinuousFrontend(tables)
    pcm, wav_source = (read_pcm_wav(pcm_wav, samples) if pcm_wav is not None
                       else (stimulus(samples,salt), None))
    codes = frontend.run(pcm)
    require(len(codes) == complete_frame_count(samples), "continuous FE frame count mismatch")
    features = np.asarray(codes,np.int8).T.copy()
    schedule = read_json(schedule_path)
    machine = PackedStream.from_files(image_path,manifest_path,schedule_path)
    results, terminal = execute_stream(machine,features,epoch=0,capture=True)
    comparison = compare_continuous(schedule,features,results,bundle_dir)
    out.mkdir(parents=True,exist_ok=True)
    provenance = dict(kind="continuous_PCM_integer_FE_to_production_packed_NPU", samples=samples,
        feature_frames=len(codes), pcm_stimulus="kws_continuous_fe_reference.stimulus", salt=salt,
        frontend_manifest_sha256=sha256((tables_dir/"manifest.json").read_bytes()),
        frontend_table_sha256=hashes, network_input_scale=expected_scale,
        frontend_left_padding="reflect_excluding_edge_at_session_start",frontend_right_padding="none",
        network_end_of_stream="DROP_TAIL")
    if wav_source is not None:
        provenance.update(pcm_stimulus="explicit_PCM16_WAV_without_transform",
                          wav_source=wav_source)
        del provenance["salt"]
    session = export_session(out,0,features,results,terminal,provenance,comparison)
    payloads = {"pcm.mem":_hex_words(pcm,16),
        "feature.mem":_mem_bytes(features.T.tobytes()),
        "feature_beats.mem":_hex_words((beat for frame in codes for beat in feature_beats(frame)),64),
        "logits.mem":_mem_bytes(b"".join(r.logits.tobytes() for r in results if r.logits is not None)),
        "counts.mem":_hex_words((samples,len(codes),len(codes)*5,terminal["decisions"]),32),
        "feature_frontier.mem":_hex_words((required_samples(f) for f in range(len(codes))),32)}
    for name,raw in payloads.items():
        (out/name).write_bytes(raw)
    fixture = dict(format="kws_npu_stream_fixture",version=1,status="PASS",
        schedule_sha256=schedule["schedule_sha256"],source=schedule["source"],sessions=[session],
        pcm=provenance, counts_order=["pcm_samples","feature_frames","feature_beats","decisions"],
        pcm_files={name:dict(bytes=len(raw),sha256=sha256(raw)) for name,raw in payloads.items()},
        limitations=["Functional PCM-to-logits fixture; no RTL/cycle result implied.",
                     ("Synthetic PCM, not speech-recognition accuracy evidence." if wav_source is None
                      else "Explicit WAV functional fixture, not a recognition-accuracy evaluation.")])
    write_json(out/"fixture_manifest.json",fixture)
    export_columns(out)
    return fixture


def main(argv=None):
    parser=argparse.ArgumentParser(description=__doc__)
    sub=parser.add_subparsers(dest="command",required=True)
    col=sub.add_parser("columns")
    col.add_argument("--fixture",type=Path,default=DEFAULT_OUT/"fixture")
    model=sub.add_parser("model")
    model.add_argument("--source",type=Path,default=DEFAULT_MODEL_FIXTURE)
    model.add_argument("--out-dir",type=Path,default=DEFAULT_OUT/"model")
    model.add_argument("--image",type=Path,default=DEFAULT_IMAGE)
    model.add_argument("--manifest",type=Path,default=DEFAULT_MANIFEST)
    pcm=sub.add_parser("pcm")
    pcm.add_argument("--samples",type=int,default=32000)
    pcm.add_argument("--salt",type=int,default=0)
    pcm.add_argument("--pcm-wav",type=Path,
                     help="exact mono PCM16/16kHz WAV with --samples samples; no padding or resampling")
    pcm.add_argument("--tables",type=Path,default=DEFAULT_FE_TABLES)
    pcm.add_argument("--out-dir",type=Path,default=DEFAULT_OUT/"pcm_fixture")
    pcm.add_argument("--bundle",type=Path,default=DEFAULT_BUNDLE)
    pcm.add_argument("--image",type=Path,default=DEFAULT_IMAGE)
    pcm.add_argument("--manifest",type=Path,default=DEFAULT_MANIFEST)
    pcm.add_argument("--schedule",type=Path,default=DEFAULT_OUT/"stream_schedule.json")
    args=parser.parse_args(argv)
    if args.command=="columns":
        reports=export_columns(args.fixture)
        print(json.dumps(dict(status="PASS",sessions=[dict(session=r["session_id"],columns=r["column_count"],
              bytes=r["data_bytes"]) for r in reports],output=str(args.fixture))))
    elif args.command=="model":
        report=copy_model_banks(args.source,args.out_dir,args.image,args.manifest)
        print(json.dumps(dict(status=report["status"],files=len(report["files"]),output=str(args.out_dir))))
    else:
        report=export_pcm(args.samples,args.tables,args.out_dir,
                          args.bundle,args.image,args.manifest,args.schedule,salt=args.salt,
                          pcm_wav=args.pcm_wav)
        print(json.dumps(dict(status=report["status"],samples=report["pcm"]["samples"],
            frames=report["pcm"]["feature_frames"],decisions=report["sessions"][0]["terminal"]["decisions"],
            output=str(args.out_dir))))
    return 0


if __name__=="__main__":
    raise SystemExit(main())
