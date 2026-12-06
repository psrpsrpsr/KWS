"""Source/cache identity and acceptance gates for the native Questa CPU runner.

The cache identity intentionally covers more than explicit HDL filelist entries:
all production tree files, include directories, generated headers/ROMs, ordered
compile groups/options, tool versions, UVM library bytes and declared overlays.
"""
import hashlib
import json
from pathlib import Path
import re

IDENTITY_SCHEMA = "kws-fullsoc-questa-compile-v1"
PRODUCTION_TREES = ("rtl/kws", "rtl/v1", "generated", "soc/pulp_npu_v2/rtl")
MACRO_MODEL = "tb/v1/models/abi2_cim_macro_model.sv"
ROOT_INCLUDE_SUFFIXES = (".sv", ".svh", ".v", ".vh", ".mem", ".hex", ".bin", ".rom")


def file_sha256(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as source:
        while True:
            block = source.read(1024 * 1024)
            if not block:
                break
            digest.update(block)
    return digest.hexdigest()


def tree_hashes(root, ignore_locks=False):
    root = Path(root)
    if not root.is_dir():
        raise ValueError("Missing input directory: " + str(root))
    result = {}
    for path in sorted(root.rglob("*")):
        if not path.is_file() or "__pycache__" in path.parts or path.suffix == ".pyc":
            continue
        if ignore_locks and path.name.startswith("_lock"):
            continue
        result[path.relative_to(root).as_posix()] = file_sha256(path)
    return result


def canonical_digest(value):
    text = json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=True)
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def _relative(root, path):
    try:
        return Path(path).resolve().relative_to(root).as_posix()
    except ValueError:
        raise ValueError("Compile dependency escapes the frozen project: " + str(path))


def audit_literal_includes(root, groups, captured_paths):
    """Bind literal include resolution without guessing preprocessor branches.

    Inactive optional includes may be absent (e.g. FORMAL/trace files); record
    them and leave active-branch syntax checking to vlog. Every target that does
    exist must be inside the frozen dependency set. A root include cannot pull
    research/build files into a run or silently depend on the original checkout.
    """
    resolved, missing, text_cache = set(), set(), {}
    captured_paths = {path.resolve() for path in captured_paths}
    for group in groups:
        directories = [root / directory for directory in group["incdirs"]]
        pending, visited = [root / path for path in group["files"]], set()
        while pending:
            path = pending.pop().resolve()
            if path in visited or path.suffix.lower() not in (".sv", ".svh", ".v", ".vh"):
                continue
            visited.add(path)
            if path not in text_cache:
                contents = path.read_text(encoding="utf-8", errors="replace")
                text_cache[path] = re.sub(r"/\*.*?\*/|//[^\n]*", "", contents, flags=re.S)
            for target in re.findall(r'`include\s+"([^"\n]+)"', text_cache[path]):
                choices = [path.parent / target] + [directory / target for directory in directories]
                selected = next((choice.resolve() for choice in choices if choice.is_file()), None)
                if selected is None:
                    missing.add((_relative(root, path), target))
                    continue
                relative = _relative(root, selected)
                if selected not in captured_paths:
                    raise ValueError("Literal include is outside frozen production dependencies: " + relative)
                resolved.add((_relative(root, path), target, relative))
                pending.append(selected)
    return {"resolved": [list(entry) for entry in sorted(resolved)],
            "optional_or_missing": [list(entry) for entry in sorted(missing)],
            "conditional_policy": "Record all literal branches; vlog rejects unresolved active includes"}


def build_compile_identity(root, manifest, tool_identity, uvm_library, excluded_defines=(), overlays=None):
    root = Path(root).resolve()
    manifest = Path(manifest)
    if not manifest.is_absolute():
        manifest = root / manifest
    manifest = manifest.resolve()
    manifest_relative = _relative(root, manifest)
    groups = json.loads(manifest.read_text(encoding="utf-8"))
    source_paths = {manifest}
    for directory in PRODUCTION_TREES:
        base = root / directory
        if base.is_dir():
            source_paths.update(path for path in base.rglob("*")
                                if path.is_file() and "__pycache__" not in path.parts and path.suffix != ".pyc")
    if (root / MACRO_MODEL).is_file():
        source_paths.add(root / MACRO_MODEL)
    normalized_groups = []
    scanned_includes = set()
    for group in groups:
        files = []
        for filename in group["files"]:
            path = (manifest.parent / filename).resolve()
            files.append(_relative(root, path))
            if not path.is_file():
                raise ValueError("Missing filelist input: " + str(path))
            source_paths.add(path)
        includes = []
        for directory in group["incdirs"]:
            path = (manifest.parent / directory).resolve()
            includes.append(_relative(root, path))
            if not path.is_dir():
                raise ValueError("Missing include directory: " + str(path))
            if path not in scanned_includes:
                scanned_includes.add(path)
                if path == root:
                    # The manifest's ../.. include root resolves rtl/kws and
                    # generated paths. Those complete production trees are
                    # already captured above. Recursing the project root would
                    # incorrectly consume build/ (including this very run).
                    source_paths.update(candidate for candidate in path.iterdir()
                                        if candidate.is_file() and candidate.suffix.lower() in ROOT_INCLUDE_SUFFIXES)
                else:
                    source_paths.update(candidate for candidate in path.rglob("*")
                                        if candidate.is_file() and "__pycache__" not in candidate.parts and candidate.suffix != ".pyc")
        normalized_groups.append({"file_type": group["file_type"], "files": files,
                                  "incdirs": includes, "defines": group["defines"],
                                  "effective_defines": [entry for entry in group["defines"] if entry[0] not in excluded_defines]})
    include_audit = audit_literal_includes(root, normalized_groups, source_paths)
    identity = {
        "schema": IDENTITY_SCHEMA, "manifest": manifest_relative,
        "manifest_sha256": file_sha256(manifest), "groups": normalized_groups,
        "sources_sha256": {_relative(root, path): file_sha256(path) for path in sorted(source_paths)},
        "excluded_defines": list(excluded_defines), "tool_identity": tool_identity,
        "uvm": {"path": str(Path(uvm_library).resolve()), "files_sha256": tree_hashes(uvm_library, ignore_locks=True)},
        "overlays": dict(overlays or {"bus_waits": False}),
        "project_root_include_scope": {"trees": list(PRODUCTION_TREES),
                                       "direct_file_suffixes": list(ROOT_INCLUDE_SUFFIXES)},
        "literal_include_audit": include_audit,
    }
    identity["fingerprint"] = canonical_digest(identity)
    return identity


def validate_reuse(previous_report, current_identity):
    previous = previous_report.get("compile_identity")
    if not isinstance(previous, dict) or previous.get("schema") != IDENTITY_SCHEMA:
        raise ValueError("Previous report has no complete supported compile identity; rebuild")
    for name, identity in (("previous", previous), ("current", current_identity)):
        payload = dict(identity)
        supplied = payload.pop("fingerprint", None)
        if supplied != canonical_digest(payload):
            raise ValueError(name + " compile identity fingerprint is inconsistent")
    old_waits = bool(previous.get("overlays", {}).get("bus_waits"))
    new_waits = bool(current_identity.get("overlays", {}).get("bus_waits"))
    if bool(previous_report.get("bus_waits")) != old_waits:
        raise ValueError("Previous report overlay metadata is inconsistent")
    if old_waits != new_waits:
        raise ValueError("Previous bus-wait overlay differs from requested run")
    if previous["fingerprint"] != current_identity["fingerprint"]:
        raise ValueError("Compile identity differs: sources/includes/manifest/options/tool/UVM/overlay; rebuild")


def _allowlisted_unused_dpi_warnings(text):
    """Exclude only the two observed unused compilation-unit binding warnings.

    The actual full-SoC top derives from tb_pulp_simple, which instantiates
    neither SimDTM nor SimJTAG and uses SV jtag_pkg tasks. Their file-scope DPI
    imports are nevertheless bound by Questa's shared riscv_pkg_sv_unit at t=0.
    This is not an exemption for a called/missing DPI implementation: severity,
    number, function, immediately following source/unit context and time must
    all match. Other text on either line prevents the exemption.
    """
    header = re.compile(
        r"^\s*(?:#\s*)?\*\*\s+Warning: \(vsim-3770\) "
        r"Failed to find user specified function '(debug_tick|jtag_tick)' "
        r"in DPI C/C\+\+ source files\.\s*$")
    context = re.compile(
        r"^\s*(?:#\s*)?Time:\s+0\s+ps\s+Iteration:\s+0\s+"
        r"Region:\s+/riscv_pkg_sv_unit\s+File:\s+"
        r"(.*/soc/pulp_npu_v2/rtl/pulpissimo/target/sim/tb/tb_lib/SimDTM\.sv)\s*$")
    lines, allowed, excluded = text.splitlines(), [], set()
    for index, line in enumerate(lines[:-1]):
        match = header.fullmatch(line)
        location = context.fullmatch(lines[index + 1].replace("\\", "/")) if match else None
        if match is None or location is None:
            continue
        allowed.append({"policy": "unused_tb_compilation_unit_dpi_binding",
                        "diagnostic": "vsim-3770", "function": match.group(1),
                        "line": index + 1, "warning": line,
                        "context": lines[index + 1], "source_file": location.group(1)})
        excluded.update((index, index + 1))
    return "\n".join(line for index, line in enumerate(lines) if index not in excluded), allowed


def evaluate_run_log(text, require_irq=True, require_bus_waits=False, flash_boot=False, live=False):
    failure_text, allowed_warnings = _allowlisted_unused_dpi_warnings(text)
    required = ["FULLSOC_STREAM_CPU_PASS", "FULLSOC_PER_GATE_PASS"]
    if live:
        required = ["VQ03_LIVE_PASS", "FULLSOC_PER_GATE_PASS"]
    elif require_irq:
        required.append("FULLSOC_IRQ_PASS")
    markers = {name: bool(re.search(r"\b" + name + r"\b", text)) for name in required}
    jtag = {"bypass_passed": bool(re.search(r"\bBypass Test Passed\b", text)),
            "dtm_id_passed": bool(re.search(r"\bTap ID Test PASSED\b", text))}
    errors = []
    if not all(markers.values()):
        errors.append("Required full-SoC PASS marker missing")
    if flash_boot and "FLASH_KWS_ENTRY" not in text:
        errors.append("Missing Flash application entry")
    if not flash_boot and not all(jtag.values()):
        errors.append("Legacy JTAG BYPASS or RISC-V DTM ID PASS marker missing")
    if re.search(r"\bFAILED\b", failure_text, flags=re.I):
        errors.append("Displayed FAILED diagnostic present")
    if re.search(r"(?mi)^\s*(?:#\s*)?(?:\*\*\s*)?(?:error|fatal(?:[ _]error)?|assertion failure)\s*(?:\([^\n)]*\)\s*)?:", failure_text):
        errors.append("Simulator Error/Fatal diagnostic present")
    waits = [int(value) for value in re.findall(r"FULLSOC_AXI_WAIT_CYCLES\s+(\d+)", text)]
    if require_bus_waits and (not waits or any(value <= 0 for value in waits)):
        errors.append("Positive measured AXI wait count missing")
    return {"passed": not errors, "errors": errors, "markers": markers,
            "jtag": jtag, "axi_wait_cycles": waits,
            "allowlisted_warnings": allowed_warnings,
            "jtag_scope": "Legacy BYPASS and RISC-V DTM ID (0x50001db3) only; PULP TAP ID (0x5fffedb3) requires its independent directed test"}
