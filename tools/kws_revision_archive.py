"""Freeze and safely restore ignored KWS build assets using a SHA-256 manifest.

Only repository-relative build/ files may be archived/restored. Source code is
versioned by Git. Restore never overwrites an existing file with different bytes.
The archive is local evidence, not a claim that simulations have been rerun.
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import zipfile

ROOT = Path(__file__).resolve().parents[1]


def digest(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def asset_path(root: Path, name: str) -> Path:
    """Reject traversal, Windows drive/ADS names, and links outside the root."""
    if not isinstance(name, str) or "\\" in name or ":" in name:
        raise ValueError(f"unsafe asset path: {name!r}")
    parts = name.split("/")
    if len(parts) < 2 or parts[0] != "build" or any(p in ("", ".", "..") for p in parts):
        raise ValueError(f"asset must be a normalized build/ file: {name!r}")
    if PurePosixPath(name).is_absolute():
        raise ValueError(f"absolute asset path: {name}")
    root = root.resolve()
    path = root.joinpath(*parts)
    path.resolve().relative_to(root / "build")
    current = root
    for part in parts:
        current = current / part
        if current.is_symlink():
            raise ValueError(f"symbolic-link asset component: {current}")
    return path


def create(root: Path, selection: Path, archive_dir: Path, revision: str) -> dict:
    names = json.loads(selection.read_text(encoding="utf-8"))
    if not isinstance(names, list) or not names:
        raise ValueError("selection must be a nonempty JSON list of build/ paths")
    if len({str(n).casefold() for n in names}) != len(names):
        raise ValueError("duplicate or case-colliding asset paths")
    payloads = [(name, asset_path(root, name).read_bytes()) for name in sorted(names)]
    archive_dir.mkdir(parents=True, exist_ok=True)
    archive = archive_dir / "assets.zip"
    manifest_path = archive_dir / "assets_manifest.json"
    if archive.exists() or manifest_path.exists():
        raise ValueError("immutable archive already exists; use a new revision directory")
    with zipfile.ZipFile(archive, "x", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as bundle:
        for name, raw in payloads:
            info = zipfile.ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o100644 << 16
            bundle.writestr(info, raw)
    manifest = {
        "format": "kws_ignored_build_assets",
        "version": 1,
        "revision": revision,
        "archive": "assets.zip",
        "archive_sha256": digest(archive.read_bytes()),
        "restore_policy": "create missing files; identical files retained; conflicts rejected before writing",
        "files": [{"path": name, "bytes": len(raw), "sha256": digest(raw)} for name, raw in payloads],
    }
    manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return manifest


def load_verified(root: Path, archive_dir: Path) -> tuple[dict, list[tuple[Path, bytes]]]:
    manifest = json.loads((archive_dir / "assets_manifest.json").read_text(encoding="utf-8"))
    if (manifest.get("format"), manifest.get("version"), manifest.get("archive")) != (
        "kws_ignored_build_assets", 1, "assets.zip"
    ):
        raise ValueError("unsupported archive manifest")
    archive = archive_dir / "assets.zip"
    if digest(archive.read_bytes()) != manifest["archive_sha256"]:
        raise ValueError("archive SHA-256 mismatch")
    records = manifest["files"]
    if not isinstance(records, list) or not records:
        raise ValueError("empty or invalid asset manifest")
    names = [r["path"] for r in records]
    if len({str(n).casefold() for n in names}) != len(names):
        raise ValueError("duplicate or case-colliding manifest paths")
    paths = [asset_path(root, name) for name in names]
    payloads = []
    with zipfile.ZipFile(archive) as bundle:
        if len(bundle.namelist()) != len(names) or set(bundle.namelist()) != set(names):
            raise ValueError("archive entries differ from the manifest")
        for record, path in zip(records, paths):
            raw = bundle.read(record["path"])
            if len(raw) != record["bytes"] or digest(raw) != record["sha256"]:
                raise ValueError(f"asset hash/size mismatch: {record['path']}")
            payloads.append((path, raw))
    return manifest, payloads


def restore(root: Path, archive_dir: Path) -> tuple[int, int]:
    _, payloads = load_verified(root, archive_dir)
    missing = []
    for path, raw in payloads:
        parent = path.parent
        while parent != root.resolve():
            if parent.exists() and not parent.is_dir():
                raise ValueError(f"restore parent conflict; use a fresh checkout: {parent}")
            parent = parent.parent
        if path.exists():
            if not path.is_file() or path.read_bytes() != raw:
                raise ValueError(f"restore conflict; use a fresh checkout: {path}")
        else:
            missing.append((path, raw))
    # Complete validation and conflict checks before the first filesystem write.
    for path, raw in missing:
        asset_path(root, path.relative_to(root.resolve()).as_posix())
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open("xb") as stream:
            stream.write(raw)
    return len(missing), len(payloads) - len(missing)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("create", "verify", "restore"))
    parser.add_argument("--archive-dir", required=True, type=Path)
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--selection", type=Path)
    parser.add_argument("--revision")
    parser.add_argument("--check-worktree", action="store_true")
    args = parser.parse_args()
    root = args.root.resolve()
    try:
        if args.command == "create":
            if not args.selection or not args.revision:
                parser.error("create requires --selection and --revision")
            manifest = create(root, args.selection, args.archive_dir, args.revision)
            print(f"CREATED {len(manifest['files'])} assets: {args.archive_dir}")
        elif args.command == "restore":
            created, unchanged = restore(root, args.archive_dir)
            print(f"RESTORED created={created} identical={unchanged}")
        else:
            manifest, payloads = load_verified(root, args.archive_dir)
            if args.check_worktree:
                for path, raw in payloads:
                    if not path.is_file() or path.read_bytes() != raw:
                        raise ValueError(f"worktree asset missing or different: {path}")
            print(f"PASS {len(manifest['files'])} asset hashes; worktree_checked={args.check_worktree}")
    except (ValueError, OSError, KeyError, TypeError, zipfile.BadZipFile) as error:
        print(f"archive error: {error}")
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
