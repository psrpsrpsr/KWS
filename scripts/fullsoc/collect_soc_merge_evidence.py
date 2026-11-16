"""Archive only explicitly selected SoC merge runs, fixtures and extra files.

Example (run outcomes may be failed):
  python scripts/fullsoc/collect_soc_merge_evidence.py --out releases/NEW \
    --run units=build/soc_merge_units/FINAL --run failed=build/FAILED \
    --fixture pcm=build/FIXTURE --extra docs/versioning/versions/RECORD.md

Optional --source NAME=PATH selections go into source_snapshot.zip. There is no
automatic workspace/build search. Output must be new and outside selected input
directories. The external manifest binds every ZIP member to its exact original
path, byte count and SHA256. ZIP CRC, exact member sets, per-member hashes and
unchanged input bytes are verified before the collection is marked complete.
"""
from __future__ import annotations

import argparse
from collections import Counter
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import sys
import zipfile

CHUNK = 1024 * 1024
SKIP_DIRS = {
    "work", "xsim.dir", ".xil", "__pycache__", ".cache", "cache",
    ".pytest_cache", ".mypy_cache", ".ruff_cache", "node_modules", ".git", ".svn",
}
FIXTURE_SKIP_DIRS = {"trace", "traces", "intermediate", "intermediates", "waveforms", "waves"}
HARD_SKIP_SUFFIXES = {
    ".exe", ".dll", ".so", ".dylib", ".o", ".obj", ".a", ".lib", ".pyc",
    ".pyo", ".wdb", ".vcd", ".fst", ".vpd", ".pb", ".pdb", ".ilk",
    ".dcp", ".rtd", ".jsonl", ".bin",
}
TEXT_AND_INPUT_SUFFIXES = {
    ".json", ".log", ".rpt", ".txt", ".md", ".prj", ".tcl", ".f",
    ".sv", ".v", ".svh", ".vh", ".h", ".c", ".cc", ".cpp", ".py",
    ".s", ".srec", ".mem", ".hex", ".coe", ".dis", ".elf", ".ld",
    ".sgdc", ".xdc", ".xml", ".yaml", ".yml", ".toml", ".ini", ".cfg",
    ".sh", ".csh", ".bat", ".cmd", ".ps1", ".patch", ".diff", ".csv", ".tsv",
    ".do", ".sha256", ".sha", ".crc", ".sum", ".lst", ".map",
}
FIXTURE_SUFFIXES = {".mem", ".hex", ".coe", ".json", ".txt", ".md", ".csv", ".tsv", ".srec", ".sha256", ".sha", ".sum"}
REPORT_NAMES = {"report.json", "receipt.json", "acceptance.json", "summary.json"}
OUTCOME_KEYS = ("passed", "status", "error", "scope", "validation_scope",
                "validation_inputs_unchanged", "frozen_inputs_unchanged",
                "immutable_source_inputs", "immutable_frozen_inputs")


def fingerprint(path: Path) -> tuple[int, str]:
    digest = hashlib.sha256()
    size = 0
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(CHUNK), b""):
            size += len(chunk)
            digest.update(chunk)
    return size, digest.hexdigest()


def named_selection(value: str) -> tuple[str, Path]:
    name, separator, raw_path = value.partition("=")
    if not separator or not raw_path or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]*", name):
        raise argparse.ArgumentTypeError("Expected NAME=PATH; NAME uses letters, digits, _, - or .")
    if name in (".", ".."):
        raise argparse.ArgumentTypeError("Selection name cannot be . or ..")
    return name, Path(raw_path).expanduser().resolve()


def is_link(path: Path) -> bool:
    return path.is_symlink() or (hasattr(path, "is_junction") and path.is_junction())


def excluded_file(path: Path, role: str) -> str | None:
    if path.name.casefold().startswith('webtalk'):
        return 'tool telemetry, not validation evidence'
    suffix = path.suffix.casefold()
    if suffix in HARD_SKIP_SUFFIXES:
        return "simulator/cache/binary/trace format"
    if role == "fixtures":
        # Preserve manifests identifying traces, without copying their data.
        metadata = any(word in path.stem.casefold() for word in ("manifest", "identity", "provenance", "receipt"))
        if "trace" in path.name.casefold() and not metadata:
            return "fixture trace data"
        if suffix not in FIXTURE_SUFFIXES:
            return "not a digital memory/PCM/logits/identity input"
    elif (suffix not in TEXT_AND_INPUT_SUFFIXES and path.name.casefold() not in
          ("transcript", "makefile", "authors") and path.stem.casefold() not in ("license", "copying", "notice")):
        return "not a selected evidence/source format"
    return None


def walk_selection(root: Path, role: str):
    """Yield (relative path, file or None, exclusion reason or None)."""
    if root.is_file():
        yield root.name, root, excluded_file(root, role)
        return
    for directory, directories, filenames in os.walk(root, followlinks=False):
        directory = Path(directory)
        for name in sorted(directories, key=str.casefold):
            child = directory / name
            reason = None
            if name.casefold() in SKIP_DIRS:
                reason = "simulator library/cache/VCS directory"
            elif role == "fixtures" and name.casefold() in FIXTURE_SKIP_DIRS:
                reason = "fixture trace/intermediate directory"
            elif is_link(child) or not child.resolve().is_relative_to(root):
                reason = "linked or escaping directory"
            if reason:
                directories.remove(name)
                yield child.relative_to(root).as_posix() + "/", None, reason
        directories.sort(key=str.casefold)
        for name in sorted(filenames, key=str.casefold):
            path = directory / name
            reason = "linked or escaping file" if is_link(path) or not path.resolve().is_relative_to(root) else excluded_file(path, role)
            yield path.relative_to(root).as_posix(), path, reason


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", required=True, type=Path)
    for option in ("run", "fixture", "source"):
        parser.add_argument("--" + option, action="append", type=named_selection, default=[], metavar="NAME=PATH")
    parser.add_argument("--extra", type=Path, action="append", default=[], metavar="FILE")
    args = parser.parse_args()
    out = args.out.expanduser().resolve()
    if out.exists():
        parser.error(f"Output already exists; nothing overwritten: {out}")
    selections = []
    for role, pairs, archive in (("runs", args.run, "evidence.zip"),
                                 ("fixtures", args.fixture, "evidence.zip"),
                                 ("sources", args.source, "source_snapshot.zip")):
        seen = set()
        for name, path in pairs:
            if name.casefold() in seen:
                parser.error(f"Duplicate {role} name: {name}")
            seen.add(name.casefold())
            if not path.exists() or not (path.is_dir() or path.is_file()):
                parser.error(f"Missing input selection: {path}")
            if path.is_dir() and (out == path or out.is_relative_to(path)):
                parser.error(f"Output must be outside selected input directories: {path}")
            selections.append((role, name, path, archive))
    for number, supplied in enumerate(args.extra, 1):
        path = supplied.expanduser().resolve()
        if not path.is_file():
            parser.error(f"--extra requires an existing file: {path}")
        if path.suffix.casefold() in HARD_SKIP_SUFFIXES:
            parser.error(f"Explicit extra is an excluded simulator/cache/binary/trace file: {path}")
        selections.append(("extras", f"{number:04d}", path, "evidence.zip"))
    if not selections:
        parser.error("Select at least one --run, --fixture, --extra or --source")

    # A single exclusive mkdir is the final protection against races/overwrites.
    out.mkdir(parents=True, exist_ok=False)
    manifest = {"schema": "kws_soc_merge_evidence_manifest", "revision": 1,
                "files": {}, "archives": {}}
    summary = {"schema": "kws_soc_merge_evidence_summary", "revision": 1,
               "collection_complete": False, "started_utc": datetime.now(timezone.utc).isoformat(),
               "selections": [], "policy": {
                   "only_explicit_selections": True, "run_success_required": False,
                   "automatic_source_snapshot": False,
                   "excluded_directories": sorted(SKIP_DIRS),
                   "fixture_excluded_directories": sorted(FIXTURE_SKIP_DIRS),
                   "excluded_suffixes": sorted(HARD_SKIP_SUFFIXES)}}
    members = {}
    occupied = set()
    archive_handles = {}

    def save_metadata():
        (out / "manifest.json").write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        (out / "summary.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

    try:
        # evidence.zip always exists; --source adds a second, separate archive.
        archive_handles["evidence.zip"] = zipfile.ZipFile(out / "evidence.zip", "w", zipfile.ZIP_DEFLATED, allowZip64=True)
        for role, name, root, archive_name in selections:
            if archive_name not in archive_handles:
                archive_handles[archive_name] = zipfile.ZipFile(out / archive_name, "w", zipfile.ZIP_DEFLATED, allowZip64=True)
            selection = {"role": role, "name": name, "source": str(root), "archive": archive_name,
                         "included_files": 0, "bytes": 0, "exclusions": [], "outcomes": {}}
            summary["selections"].append(selection)
            candidates = [(root.name, root, None)] if role == "extras" else walk_selection(root, role)
            for relative, path, reason in candidates:
                if reason:
                    selection["exclusions"].append({"path": relative, "reason": reason})
                    continue
                if path is None:
                    raise RuntimeError(f"Missing file for selected member {relative}")
                member = f"{role}/{name}/{relative}"
                folded = member.casefold()
                if folded in occupied:
                    raise RuntimeError(f"Archive member collision (including case aliases): {member}")
                occupied.add(folded)
                before = path.stat()
                size = 0
                digest = hashlib.sha256()
                with path.open("rb") as source, archive_handles[archive_name].open(member, "w", force_zip64=True) as destination:
                    for chunk in iter(lambda: source.read(CHUNK), b""):
                        destination.write(chunk)
                        digest.update(chunk)
                        size += len(chunk)
                after = path.stat()
                if before.st_size != size or after.st_size != size or before.st_mtime_ns != after.st_mtime_ns:
                    raise RuntimeError(f"Input changed while archiving: {path}")
                manifest["files"][member] = {"archive": archive_name, "bytes": size,
                                              "sha256": digest.hexdigest(), "source": str(path.resolve())}
                members[member] = path
                selection["included_files"] += 1
                selection["bytes"] += size
                if role == "runs" and ((root.is_file() and path.suffix.casefold() == ".json") or path.name.casefold() in REPORT_NAMES or
                                       path.name.casefold().endswith(("_report.json", "_receipt.json", ".receipt.json"))):
                    try:
                        data = json.loads(path.read_text(encoding="utf-8-sig"))
                        if isinstance(data, dict):
                            selection["outcomes"][relative] = {key: data[key] for key in OUTCOME_KEYS if key in data}
                    except (ValueError, UnicodeError) as exc:
                        # Failed/truncated reports are evidence too; retain raw bytes.
                        selection["outcomes"][relative] = {"metadata_parse_error": str(exc)}
            selection["exclusion_reasons"] = dict(Counter(x["reason"] for x in selection["exclusions"]))
        archive_names = set(archive_handles)
        for handle in archive_handles.values():
            handle.close()
        archive_handles.clear()

        for archive_name in sorted(archive_names):
            archive_path = out / archive_name
            expected = {name: entry for name, entry in manifest["files"].items() if entry["archive"] == archive_name}
            with zipfile.ZipFile(archive_path) as archive:
                bad = archive.testzip()
                if bad is not None:
                    raise RuntimeError(f"ZIP CRC failed: {archive_name}:{bad}")
                names = archive.namelist()
                if len(names) != len(set(names)) or set(names) != set(expected):
                    raise RuntimeError(f"ZIP member set differs from manifest: {archive_name}")
                for member, entry in expected.items():
                    digest = hashlib.sha256()
                    size = 0
                    with archive.open(member) as stream:
                        for chunk in iter(lambda: stream.read(CHUNK), b""):
                            digest.update(chunk)
                            size += len(chunk)
                    if size != entry["bytes"] or digest.hexdigest() != entry["sha256"]:
                        raise RuntimeError(f"ZIP size/SHA256 failed: {archive_name}:{member}")
            size, sha = fingerprint(archive_path)
            manifest["archives"][archive_name] = {"bytes": size, "sha256": sha,
                                                   "file_count": len(expected), "crc_and_member_hashes_verified": True}
        for member, path in members.items():
            if fingerprint(path) != (manifest["files"][member]["bytes"], manifest["files"][member]["sha256"]):
                raise RuntimeError(f"Input changed before collection completed: {path}")
        manifest["file_count"] = len(manifest["files"])
        manifest["total_input_bytes"] = sum(entry["bytes"] for entry in manifest["files"].values())
        summary.update(collection_complete=True, file_count=manifest["file_count"],
                       total_input_bytes=manifest["total_input_bytes"],
                       integrity={"zip_crc": True, "exact_member_sets": True,
                                  "all_member_sizes_and_sha256": True, "source_inputs_unchanged": True},
                       archives=manifest["archives"])
    except Exception as exc:
        summary["error"] = str(exc)
        print(f"SOC_MERGE_EVIDENCE_FAIL {exc}", file=sys.stderr)
    finally:
        for handle in archive_handles.values():
            handle.close()
        summary["finished_utc"] = datetime.now(timezone.utc).isoformat()
        save_metadata()
    if summary["collection_complete"]:
        print(f"SOC_MERGE_EVIDENCE_PASS files={manifest['file_count']} bytes={manifest['total_input_bytes']} out={out}")
        return 0
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
