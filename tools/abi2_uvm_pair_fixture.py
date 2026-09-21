"""Bind a second real input from the historical 100-audio assets to packed math.

This does not inherit any historical RTL pass; both chosen inputs are recomputed.
"""
import json
from pathlib import Path
from tools.abi2_uvm_fixture import ROOT, authenticate, require, digest

MULTI_SHA = "f5fb38cc143a9a5e18dbc3e934e9ea9270fbaaee7bcaba8b501967714437e5f6"


def authenticate_pair(directory=ROOT/"build/w8a8_rtl_logits_fixture_100"):
    assets, metadata, report = authenticate()
    directory = Path(directory)
    def read(path, sha):
        raw = path.read_bytes()
        require(digest(raw)==sha, f"pair SHA mismatch: {path}")
        report["inputs"].append({"path":str(path.resolve()),"bytes":len(raw),"sha256":digest(raw)})
        return raw
    manifest = json.loads(read(directory/"fixture_manifest.json", MULTI_SHA))
    require(manifest["program"]["model_id"]==metadata[0] and
            manifest["program"]["program_id"]==metadata[1] and
            manifest["sources"]["model_image"]["sha256"]==report["image_sha256"],
            "second input belongs to another model")
    vectors=manifest["vectors"]
    require(vectors["count"]==100 and vectors["input_bytes_per_sample"]==4040 and
            vectors["logits_bytes_per_sample"]==12, "unexpected vector layout")
    raw_input=read(directory/"inputs.bin", vectors["input_payload_sha256"])
    raw_logits=read(directory/"golden_logits.bin", vectors["logits_payload_sha256"])
    require(len(raw_input)==404000 and len(raw_logits)==1200,"truncated vectors")
    sample=vectors["samples"][1]
    require(sample["fixture_index"]==1 and sample["input_shape_whc"]==[101,40,1],"sample identity/layout")
    second_input=raw_input[4040:8080]; offline=raw_logits[12:24]
    require(digest(second_input)==sample["input_whc_sha256"] and
            digest(offline)==sample["logits_sha256"],"sample slice identity")
    require(second_input!=assets["input.mem"],"pair must contain different inputs")
    from tools.kws_abi2_reference import PackedProgram
    import numpy as np
    image_path=ROOT/"build/w8a8_program/model_image.bin"
    sidecar_path=ROOT/"build/w8a8_program/manifest.json"
    image=read(image_path,report["image_sha256"])
    from tools.abi2_uvm_fixture import SIDECAR_SHA
    sidecar=read(sidecar_path,SIDECAR_SHA)
    predicted=PackedProgram.from_bytes(image,sidecar).run(
        np.frombuffer(second_input,dtype=np.int8).reshape(101,40,1),layout="WHC").output_nchw
    require(predicted.shape==(1,12,1,1) and predicted.dtype==np.int8,"reference shape")
    require(predicted.tobytes()==offline,"second packed reference/offline disagreement")
    assets.update({"input1.mem":second_input,"expected1.mem":offline+bytes(4),"offline1.mem":offline+bytes(4)})
    report["pair"]={"first":"frozen W3 sample0", "second_fixture_index":1,
                    "input_sha256":digest(second_input),"logits_sha256":digest(offline),
                    "packed_reference_recomputed":True,"source":sample["source"]}
    return assets, metadata, report
