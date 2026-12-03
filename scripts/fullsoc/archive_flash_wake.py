"""Archive execution evidence and the precise changed test inputs for one campaign."""
import argparse
import hashlib
import json
import tarfile
from pathlib import Path

BASE_FILES=("report.json","firmware.json","fixture_config.h","firmware.srec","tb_kws_fullsoc_stream.sv",
            "flash.json","flash.hex","flash_load.map","firmware.log","tb_compile.log","run.log",
            "run.ucdb","offline_ucdb.log","ucdb_report.log","uart_rx.hex","fixture/pcm_fixture/logits.mem","fixture/source.json")


def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument("root",type=Path)
    ap.add_argument("destination",type=Path)
    ap.add_argument("--audit",type=Path,required=True)
    ap.add_argument("--reference-tx",type=Path,required=True)
    args=ap.parse_args()
    root=args.root.resolve()
    manifest={}
    with tarfile.open(str(args.destination),"x:gz") as archive:
        def add(path):
            name=path.relative_to(root).as_posix()
            archive.add(str(path),arcname=name,recursive=False)
            manifest[name]=hashlib.sha256(path.read_bytes()).hexdigest()
        add(args.audit.resolve())
        reference_name="legacy_reference/uart_rx.hex"
        archive.add(str(args.reference_tx),arcname=reference_name,recursive=False)
        manifest[reference_name]=hashlib.sha256(args.reference_tx.read_bytes()).hexdigest()
        for helper in ("audit_flash_wake.py","audit_flash_wake_lsf.csh","archive_flash_wake.py"):
            add(root/helper)
        for bundle in sorted(root.glob("*.tar.gz")):
            if bundle.resolve()!=args.destination.resolve(): add(bundle)
        for report in sorted(root.glob("**/build/*/report.json")):
            run=report.parent
            for f in BASE_FILES:
                path=run/f
                if path.is_file(): add(path)
            job_log=run.parent/(run.name+"_lsf.log")
            if job_log.is_file(): add(job_log)
        note=args.destination.with_suffix(".manifest.json")
        note.write_text(json.dumps(manifest,sort_keys=True,indent=2))
        archive.add(str(note),arcname="manifest.json")
    print(len(manifest),hashlib.sha256(args.destination.read_bytes()).hexdigest())

if __name__=="__main__":
    main()
