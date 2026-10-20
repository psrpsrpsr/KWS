"""Extend a passing functional campaign with new case/seed pairs and verified snapshots."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
import json
from pathlib import Path
from queue import Empty, Queue
import sys
from threading import Event, Lock
import uuid

from run_abi2_uvm import ROOT, evaluate_uvm, run_stage, sha256_file, source_inventory
sys.path.insert(0, str(ROOT))
from tools.abi2_functional_coverage import aggregate, parse
from tools.abi2_coverage_provenance import validate_seed

SNAPSHOT_SUFFIXES = frozenset((".exe", ".dll", ".mem", ".rtti", ".reloc",
                               ".svtype", ".type", ".xdbg", ".dbg"))


def run_pairs(rows):
    result = []
    for row in rows:
        case, seed = row["case"], row["seed"]
        if not isinstance(case, str) or type(seed) is not int or seed < 0:
            raise ValueError("invalid case/seed pair")
        result.append((case, seed))
    return result


def validate_completed_plan(report):
    """Reject missing, duplicate or unexpected runs, including legacy one-seed reports."""
    actual = run_pairs(report["runs"])
    if not actual or len(set(actual)) != len(actual):
        raise ValueError("empty or duplicate executed case/seed pairs")
    cases = report["selected_cases"]
    if len(set(cases)) != len(cases):
        raise ValueError("duplicate selected cases")
    if "selected_runs" in report:
        planned = run_pairs(report["selected_runs"])
        if not planned or len(set(planned)) != len(planned):
            raise ValueError("empty or duplicate planned case/seed pairs")
        if set(planned) != set(actual) or len(planned) != len(actual):
            raise ValueError("missing or unexpected planned case/seed pair")
    else:
        # Historical reports selected each case exactly once, without selected_runs.
        if sorted(cases) != sorted(case for case, _ in actual):
            raise ValueError("legacy campaign has missing or duplicate case")
        planned = actual
    if set(cases) != {case for case, _ in planned}:
        raise ValueError("selected_cases does not match selected_runs")
    return planned


def select_new_runs(report, cases, seeds):
    prior = set(validate_completed_plan(report))
    selected = list(dict.fromkeys(cases))
    chosen_seeds = list(dict.fromkeys(seeds))
    if not selected or not chosen_seeds or any(type(s) is not int or s < 0 for s in chosen_seeds):
        raise ValueError("cases and nonnegative seeds are required")
    return [dict(case=case, seed=seed) for seed in chosen_seeds for case in selected
            if (case, seed) not in prior]


def verify_hashes(entries, label):
    if not entries:
        raise ValueError(f"missing {label} inventory")
    seen = {}
    for entry in entries:
        path = Path(entry["path"]).resolve()
        if path in seen and seen[path] != entry["sha256"]:
            raise ValueError(f"conflicting {label} hashes: {path}")
        seen[path] = entry["sha256"]
        if (not path.is_file() or path.stat().st_size != entry["bytes"]
                or sha256_file(path) != entry["sha256"]):
            raise ValueError(f"changed {label}: {path}")


def verified_workers(report):
    """Require hashes captured when the original worker was elaborated, not invented now."""
    records = report.get("compiled_snapshots", [])
    if not records:
        raise ValueError("campaign lacks compiled snapshot hashes; rebuild before extending")
    elaborations = {}
    for stage in report["stages"]:
        if stage["stage"].startswith("elaborate_worker_"):
            cwd = Path(stage["cwd"]).resolve()
            if cwd in elaborations or stage["exit_code"] != 0 or stage["timeout"]:
                raise ValueError("duplicate or unsuccessful worker elaboration")
            elaborations[cwd] = int(stage["stage"].rsplit("_", 1)[1])
    workers, ids = {}, set()
    for record in records:
        cwd = Path(record["cwd"]).resolve()
        worker_id = record["worker"]
        if (cwd in workers or worker_id in ids or elaborations.get(cwd) != worker_id
                or record["snapshot"] != "exception_snapshot"):
            raise ValueError("snapshot does not uniquely match an elaborated worker")
        snapshot_dir = cwd / "xsim.dir" / record["snapshot"]
        expected = {Path(entry["path"]).resolve() for entry in record["files"]}
        actual = {p.resolve() for p in snapshot_dir.iterdir()
                  if p.is_file() and p.suffix.lower() in SNAPSHOT_SUFFIXES}
        if (not expected or expected != actual
                or not any(p.name.lower() == "xsimk.exe" for p in expected)):
            raise ValueError("compiled snapshot file set changed or is incomplete")
        verify_hashes(record["files"], "compiled snapshot")
        workers[cwd] = record
        ids.add(worker_id)
    if set(workers) != set(elaborations):
        raise ValueError("missing compiled snapshot for an elaborated worker")
    return list(workers.values())


def main():
    # Case registration is a command action, not a side effect of importing
    # pure plan/hash validation helpers in another host test suite.
    import run_abi2_uvm_coverage
    from run_abi2_uvm_exception import CASES, evidence
    from audit_abi2_functional_coverage import audit
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("report", type=Path)
    parser.add_argument("--case", action="append", choices=tuple(CASES))
    parser.add_argument("--seed", type=int, action="append", help="Repeat for multiple seeds; default 1")
    parser.add_argument("--stage-timeout", type=int, default=1200)
    args = parser.parse_args()
    seeds = list(dict.fromkeys(args.seed or [1]))
    if args.stage_timeout <= 0 or any(seed < 0 for seed in seeds):
        parser.error("timeout must be positive and seeds nonnegative")
    sys.stdout.reconfigure(errors="replace")

    audit(args.report)
    report = json.loads(args.report.read_text(encoding="utf-8"))
    if report.get("coverage_mode") != "functional":
        raise ValueError("native-code shutdown issue not resolved")
    planned = validate_completed_plan(report)
    selected = select_new_runs(report, args.case or CASES, seeds)
    if not selected:
        raise ValueError("no additional case/seed pairs")
    verify_hashes(report["sources"], "source")
    verify_hashes(report["installed_inputs"], "installed input")
    workers = verified_workers(report)

    # Use the exact simulator and fixture location of the authenticated prior runs.
    commands = [row["stage"]["command"] for row in report["runs"]]
    tools = {cmd[0] for cmd in commands}
    assets = {arg.strip('"') for cmd in commands for arg in cmd if "ABI2_FIXTURE_DIR=" in arg}
    if len(tools) != 1 or len(assets) != 1:
        raise ValueError("campaign has inconsistent simulator or fixture locations")
    simulator, asset_arg = tools.pop(), assets.pop()
    work = ROOT / "build" / f"abi2-coverage-extension-{datetime.now():%Y%m%d-%H%M%S}-{uuid.uuid4().hex[:8]}"
    work.mkdir(parents=True, exist_ok=False)
    snapshot_files = [Path(entry["path"]) for record in workers for entry in record["files"]]
    extra_sources = source_inventory([Path(__file__), *snapshot_files], [])
    known_sources = {entry["path"]: entry for entry in report["sources"]}
    for entry in extra_sources:
        prior = known_sources.get(entry["path"])
        if prior and prior != entry:
            raise ValueError("extension source or snapshot changed: " + entry["path"])
        known_sources[entry["path"]] = entry
    report["sources"] = list(known_sources.values())
    report["continued_from"] = dict(path=str(args.report.resolve()), sha256=sha256_file(args.report))
    report["selected_runs"] = [dict(case=case, seed=seed) for case, seed in planned] + selected
    report["selected_cases"] = list(dict.fromkeys(row["case"] for row in report["selected_runs"]))
    report["passed"] = False
    report["extension_command"] = sys.argv
    report["extension_started_utc"] = datetime.now(timezone.utc).isoformat()
    queue, lock, stop = Queue(), Lock(), Event()
    for chosen in selected:
        queue.put(chosen)

    def save():
        (work / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

    save()
    print("[INFO] extension: " + str(work), flush=True)

    def worker(record):
        cwd = Path(record["cwd"])
        worker_id = record["worker"]
        try:
            verify_hashes(record["files"], "compiled snapshot")
            while not stop.is_set():
                try:
                    chosen = queue.get_nowait()
                except Empty:
                    return
                case, seed = chosen["case"], chosen["seed"]
                _, suite, test, jobs, plus, _ = CASES[case]
                covdir = work / f"{case}_seed{seed}"
                covdir.mkdir()
                cmd = [simulator, record["snapshot"], "--R", "--cov_db_dir", covdir.as_posix(),
                       "--cov_db_name", "observed", "--onerror", "quit", "--onfinish", "quit",
                       "--nosignalhandlers", "--sv_seed", str(seed)]
                for arg in (asset_arg, "ABI2_FUNCTIONAL_COVERAGE", f"ABI2_W3_JOBS={jobs}",
                            f"UVM_TESTNAME={test}", f"BP_SEED={seed}", *plus):
                    cmd += ["--testplusarg", '"' + arg + '"']
                stage, log = run_stage(cmd, cwd, str(covdir / "simulation"), args.stage_timeout)
                verdict = evaluate_uvm(log, stage["exit_code"], suite, stage["timeout"])
                row = dict(case=case, suite=suite, seed=seed, worker=worker_id, stage=stage,
                           verdict=verdict, passed=verdict["passed"] and evidence(log, case))
                try:
                    row["functional_coverage"] = parse(log)
                    if report.get('required_named_groups') and row['functional_coverage']['named_groups_status']!='native_verified':
                        raise ValueError('current campaign requires all native named groups')
                    validate_seed(cmd,seed,log,case.startswith('covbp_'))
                    database = covdir / "xsim.covdb/observed/xsim.covinfo"
                    if not database.is_file() or database.stat().st_size == 0:
                        raise ValueError("missing nonempty functional coverage database")
                    row["coverage_databases"] = source_inventory([database], [])
                except Exception as exc:
                    row["passed"] = False
                    row["coverage_failure"] = str(exc)
                with lock:
                    report["runs"].append(row)
                    save()
                    print(f"[{'PASS' if row['passed'] else 'FAIL'}] {case} seed={seed}", flush=True)
                    if not row["passed"]:
                        print(log[-5000:], flush=True)
                        stop.set()
        except Exception as exc:
            stop.set()
            with lock:
                report.setdefault("worker_failures", []).append(
                    f"worker {worker_id}: {type(exc).__name__}: {exc}")
                save()

    with ThreadPoolExecutor(max_workers=len(workers)) as pool:
        list(pool.map(worker, workers))
    report["changed_inputs"] = [entry["path"] for entry in report["sources"] + report["installed_inputs"]
                                if not Path(entry["path"]).is_file()
                                or sha256_file(Path(entry["path"])) != entry["sha256"]]
    report["functional_coverage"] = aggregate(report["runs"])
    try:
        validate_completed_plan(report)
        verified_workers(report)
        report["passed"] = (all(row["passed"] for row in report["runs"])
                            and not report["changed_inputs"] and not report.get("worker_failures"))
    except Exception as exc:
        report["failure"] = f"{type(exc).__name__}: {exc}"
        report["passed"] = False
    report["finished_utc"] = datetime.now(timezone.utc).isoformat()
    save()
    if report["passed"]:
        try:
            result = audit(work / "report.json")
            (work / "functional_audit.json").write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
        except Exception as exc:
            report["passed"] = False
            report["failure"] = f"final audit: {type(exc).__name__}: {exc}"
            save()
    print(work / "report.json", flush=True)
    return int(not report["passed"])


if __name__ == "__main__":
    raise SystemExit(main())
