"""Reauthenticate 100 source WAVs/A8 tensors and recompute packed-image logits."""
from datetime import datetime, timezone
import json
from pathlib import Path
import sys
import uuid
from run_abi2_uvm import ROOT, sha256_file, source_inventory
import run_abi2_rtl_logits as legacy
sys.path.insert(0,str(ROOT))
from tools.abi2_uvm_fixture import authenticate,publish_assets

FIXTURE_SHA="f5fb38cc143a9a5e18dbc3e934e9ea9270fbaaee7bcaba8b501967714437e5f6"


def main():
    work=ROOT/"build"/f"abi2-audio-assets-{datetime.now():%Y%m%d-%H%M%S}-{uuid.uuid4().hex[:8]}"
    work.mkdir(); report=dict(passed=False,started_utc=datetime.now(timezone.utc).isoformat(),command=sys.argv)
    print(f"[INFO] {work}",flush=True)
    try:
        fixture=ROOT/"build/w8a8_rtl_logits_fixture_100"
        if sha256_file(fixture/"fixture_manifest.json")!=FIXTURE_SHA: raise ValueError("100-sample manifest not pinned")
        root,manifest,digest=legacy.verify_fixture(fixture)
        vectors=manifest["vectors"]; assert vectors["count"]==100
        external=manifest["sources"]["vectors"]
        paths=[*fixture.glob("*"),legacy.PRODUCTION_IMAGE,legacy.PRODUCTION_IMAGE_MANIFEST,
               Path(external["checkpoint"]["path"]),Path(external["source_checkpoint"]["path"]),
               Path(external["reference_root"])/"hw_qat/data.py",
               *[Path(s["source"]["path"]) for s in vectors["samples"]]]
        before=source_inventory([p for p in paths if p.is_file()],[])
        report["source_binding"]=legacy.verify_vector_source_binding(root,manifest)
        print("[PASS] source WAV -> A8: 100/100",flush=True)
        report["packed_reference_samples"]=legacy.verify_production_binding(root,manifest)
        print("[PASS] freshly recomputed packed integer golden: 100/100",flush=True)
        assets,metadata,base=authenticate(); report["base_fixture"]=base
        inp=(root/"inputs.bin").read_bytes(); golden=(root/"golden_logits.bin").read_bytes()
        for i in range(100):
            assets[f"audio_{i}_input.mem"]=inp[i*4040:(i+1)*4040]
            assets[f"audio_{i}_expected.mem"]=golden[i*12:(i+1)*12]+bytes(4)
        publish_assets(work/"assets",assets,metadata)
        host=[Path(m.__file__).resolve() for m in list(sys.modules.values()) if getattr(m,"__file__",None)
              and Path(m.__file__).suffix==".py" and Path(m.__file__).is_file() and Path(m.__file__).resolve().is_relative_to(ROOT)]
        report["inputs"]=source_inventory([Path(e["path"]) for e in before]+host+[Path(__file__),
            *[Path(e["path"]) for e in base["inputs"]]],[])
        captured={e["path"]:e["sha256"] for e in report["inputs"]}
        for e in before+base["inputs"]:
            if captured[e["path"]]!=e["sha256"]: raise ValueError("input changed during authentication: "+e["path"])
        report["assets"]=source_inventory(list((work/"assets").glob("*.mem")),[])
        report["asset_dir"]=str(work/"assets"); report["samples"]=vectors["samples"]
        report["fixture_sha256"]=digest; report["expected_classification_correct"]=vectors["expected_correct"]
        import torch,soundfile,numpy
        report["libraries"]={"torch":torch.__version__,"numpy":numpy.__version__,"soundfile":soundfile.__version__}
        report["passed"]=True
    except Exception as exc:
        report["failure"]=repr(exc); print(repr(exc),flush=True)
    report["finished_utc"]=datetime.now(timezone.utc).isoformat()
    (work/"report.json").write_text(json.dumps(report,indent=2)+"\n",encoding="utf-8")
    print(f"[{'PASS' if report['passed'] else 'FAIL'}] {work/'report.json'}",flush=True)
    return 0 if report["passed"] else 1


if __name__=="__main__": raise SystemExit(main())
