#!/usr/bin/env python3
"""Compile and run the isolated ABI2 AXI/AXI-Lite wrapper smoke tests."""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time
import uuid


ROOT = Path(__file__).resolve().parents[1]
FILELIST = ROOT / "rtl/v1/abi2_axi/files.f"
TESTS = (
    (
        "abi2_axi_dma_tb",
        ROOT / "tb/v1/abi2_axi/abi2_axi_dma_tb.sv",
        "abi2_axi_dma_tb PASS",
    ),
    (
        "abi2_kws_axi_top_smoke_tb",
        ROOT / "tb/v1/abi2_axi/abi2_kws_axi_top_smoke_tb.sv",
        "abi2_kws_axi_top_smoke_tb PASS",
    ),
)


def executable_in(directory: Path, stem: str) -> Path | None:
    for suffix in (".bat", ".exe", ""):
        candidate = directory / f"{stem}{suffix}"
        if candidate.is_file():
            return candidate.resolve()
    return None


def find_xsim_bin(requested: Path | None) -> Path | None:
    candidates: list[Path] = []
    if requested is not None:
        candidates.append(requested.expanduser())
    env_bin = os.environ.get("NPU_XSIM_BIN")
    if env_bin:
        candidates.append(Path(env_bin).expanduser())
    for variable in ("XILINX_VIVADO", "VIVADO_HOME"):
        install_root = os.environ.get(variable)
        if install_root:
            candidates.append(Path(install_root).expanduser() / "bin")
    candidates.extend(
        (
            Path(r"E:\vivado2021.1\Vivado\2021.1\bin"),
            Path(r"E:\vivado\Vivado\2019.2\bin"),
        )
    )
    path_xvlog = shutil.which("xvlog")
    if path_xvlog:
        candidates.append(Path(path_xvlog).resolve().parent)

    seen: set[Path] = set()
    for candidate in candidates:
        resolved = candidate.resolve()
        if resolved in seen:
            continue
        seen.add(resolved)
        if all(executable_in(resolved, tool) for tool in ("xvlog", "xelab", "xsim")):
            return resolved
    return None


def read_sources() -> list[str]:
    if not FILELIST.is_file():
        raise FileNotFoundError(f"wrapper RTL filelist not found: {FILELIST}")
    sources: list[str] = []
    for line_number, line in enumerate(
        FILELIST.read_text(encoding="utf-8").splitlines(), start=1
    ):
        entry = line.strip()
        if not entry or entry.startswith("#"):
            continue
        source = (ROOT / entry).resolve()
        if not source.is_file():
            raise FileNotFoundError(
                f"wrapper RTL source from line {line_number} not found: {source}"
            )
        sources.append(str(source))
    return sources


def run(
    command: list[str], cwd: Path, timeout: int = 180
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        command,
        cwd=cwd,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        timeout=timeout,
        check=False,
    )


def remove_tree(path: Path) -> None:
    resolved = path.resolve()
    temp_root = Path(tempfile.gettempdir()).resolve()
    if (
        resolved.parent != temp_root
        or not resolved.name.startswith("achieve_memory-abi2-axi-smoke-")
    ):
        raise RuntimeError(f"refusing to remove non-suite path: {resolved}")
    for attempt in range(4):
        try:
            shutil.rmtree(resolved)
            return
        except FileNotFoundError:
            return
        except OSError:
            if attempt == 3:
                raise
            time.sleep(0.25)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--xsim-bin", type=Path)
    parser.add_argument("--keep", action="store_true")
    parser.add_argument("--compile-only", action="store_true")
    parser.add_argument(
        "--test",
        action="append",
        choices=tuple(item[0] for item in TESTS),
        help="run only the named test; repeat to select both",
    )
    args = parser.parse_args()

    selected = tuple(
        item for item in TESTS if args.test is None or item[0] in args.test
    )
    try:
        sources = read_sources()
    except (OSError, UnicodeError) as exc:
        print(f"[FAIL] {exc}")
        return 1

    missing = [str(testbench) for _, testbench, _ in selected if not testbench.is_file()]
    if missing:
        print("[FAIL] missing wrapper testbench(es): " + ", ".join(missing))
        return 1

    xsim_bin = find_xsim_bin(args.xsim_bin)
    if xsim_bin is None:
        print("[FAIL] xvlog/xelab/xsim toolchain not found")
        return 1
    tools = {
        name: executable_in(xsim_bin, name) for name in ("xvlog", "xelab", "xsim")
    }
    if any(tool is None for tool in tools.values()):
        print(f"[FAIL] incomplete XSim toolchain in {xsim_bin}")
        return 1

    # Deliberately stay outside ROOT/build: this suite may run while UVM and
    # real-audio agents are using their own repository work products.
    temp_root = Path(tempfile.gettempdir()).resolve()
    work_root = temp_root / f"achieve_memory-abi2-axi-smoke-{uuid.uuid4().hex}"
    work_root.mkdir(parents=False)
    print(f"[INFO] isolated XSim work directory: {work_root}")

    failures: list[str] = []
    try:
        for top, testbench, marker in selected:
            work = work_root / top
            work.mkdir()
            compile_result = run(
                [
                    str(tools["xvlog"]),
                    "--sv",
                    "--include",
                    str(ROOT),
                    "--nolog",
                    *sources,
                    str(testbench.resolve()),
                ],
                work,
            )
            if compile_result.returncode != 0:
                print(f"[FAIL] {top}: xvlog")
                print(compile_result.stdout)
                failures.append(top)
                continue

            snapshot = f"{top}_sim"
            elaborate_result = run(
                [
                    str(tools["xelab"]),
                    top,
                    "--snapshot",
                    snapshot,
                    "--timescale",
                    "1ns/1ps",
                    "--nolog",
                ],
                work,
            )
            if elaborate_result.returncode != 0:
                print(f"[FAIL] {top}: xelab")
                print(elaborate_result.stdout)
                failures.append(top)
                continue
            if args.compile_only:
                print(f"[PASS] {top}: compile/elaborate")
                continue

            try:
                simulate_result = run(
                    [
                        str(tools["xsim"]),
                        snapshot,
                        "--R",
                        "--onerror",
                        "quit",
                        "--onfinish",
                        "quit",
                        "--nolog",
                        "--nosignalhandlers",
                    ],
                    work,
                )
            except subprocess.TimeoutExpired as exc:
                print(f"[FAIL] {top}: simulation timeout after {exc.timeout} seconds")
                failures.append(top)
                continue

            simulator_error = re.search(
                r"(?:^|\n)(?:Error:|Fatal:|FATAL_ERROR)",
                simulate_result.stdout,
                flags=re.IGNORECASE,
            )
            if (
                simulate_result.returncode == 0
                and simulator_error is None
                and marker in simulate_result.stdout
            ):
                print(f"[PASS] {top}")
            else:
                print(f"[FAIL] {top}: simulation/self-check")
                print(simulate_result.stdout)
                failures.append(top)
    finally:
        if args.keep:
            print(f"[INFO] kept isolated work directory: {work_root}")
        else:
            try:
                remove_tree(work_root)
            except OSError as exc:
                print(f"[WARN] could not remove temporary work directory {work_root}: {exc}")

    if failures:
        print(f"[FAIL] ABI2 AXI smoke: {len(failures)} test(s) failed")
        return 1
    print(f"[PASS] ABI2 AXI smoke: {len(selected)} test(s)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
