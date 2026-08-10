#!/usr/bin/env python3
"""Run scaffold checks, vector/comparator self-tests, and optional RTL simulation."""

from __future__ import annotations

import argparse
import os
import re
import signal
import shutil
import subprocess
import sys
import time
import uuid
from dataclasses import dataclass
from pathlib import Path
from typing import Iterator, List, Sequence, Tuple


ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / "scripts"


@dataclass(frozen=True)
class SimulatorSelection:
    """Resolved commands for one simulator backend."""

    name: str
    commands: Tuple[str, ...]
    detail: str


def create_windows_kill_job() -> int | None:
    """Create a Windows job that kills assigned descendants when closed."""

    if os.name != "nt":
        return None
    try:
        import ctypes
        from ctypes import wintypes

        class BasicLimitInformation(ctypes.Structure):
            _fields_ = [
                ("PerProcessUserTimeLimit", ctypes.c_longlong),
                ("PerJobUserTimeLimit", ctypes.c_longlong),
                ("LimitFlags", wintypes.DWORD),
                ("MinimumWorkingSetSize", ctypes.c_size_t),
                ("MaximumWorkingSetSize", ctypes.c_size_t),
                ("ActiveProcessLimit", wintypes.DWORD),
                ("Affinity", ctypes.c_size_t),
                ("PriorityClass", wintypes.DWORD),
                ("SchedulingClass", wintypes.DWORD),
            ]

        class IoCounters(ctypes.Structure):
            _fields_ = [
                ("ReadOperationCount", ctypes.c_ulonglong),
                ("WriteOperationCount", ctypes.c_ulonglong),
                ("OtherOperationCount", ctypes.c_ulonglong),
                ("ReadTransferCount", ctypes.c_ulonglong),
                ("WriteTransferCount", ctypes.c_ulonglong),
                ("OtherTransferCount", ctypes.c_ulonglong),
            ]

        class ExtendedLimitInformation(ctypes.Structure):
            _fields_ = [
                ("BasicLimitInformation", BasicLimitInformation),
                ("IoInfo", IoCounters),
                ("ProcessMemoryLimit", ctypes.c_size_t),
                ("JobMemoryLimit", ctypes.c_size_t),
                ("PeakProcessMemoryUsed", ctypes.c_size_t),
                ("PeakJobMemoryUsed", ctypes.c_size_t),
            ]

        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel32.CreateJobObjectW.restype = wintypes.HANDLE
        kernel32.SetInformationJobObject.argtypes = [
            wintypes.HANDLE,
            ctypes.c_int,
            ctypes.c_void_p,
            wintypes.DWORD,
        ]
        kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
        job = kernel32.CreateJobObjectW(None, None)
        if not job:
            return None
        information = ExtendedLimitInformation()
        information.BasicLimitInformation.LimitFlags = 0x00002000
        configured = kernel32.SetInformationJobObject(
            job,
            9,
            ctypes.byref(information),
            ctypes.sizeof(information),
        )
        if not configured:
            kernel32.CloseHandle(job)
            return None
        return int(job)
    except (AttributeError, OSError):
        return None


def assign_windows_kill_job(job: int, process: subprocess.Popen[str]) -> bool:
    try:
        import ctypes
        from ctypes import wintypes

        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel32.AssignProcessToJobObject.argtypes = [
            wintypes.HANDLE,
            wintypes.HANDLE,
        ]
        return bool(
            kernel32.AssignProcessToJobObject(
                wintypes.HANDLE(job),
                wintypes.HANDLE(process._handle),
            )
        )
    except (AttributeError, OSError):
        return False


def close_windows_handle(handle: int) -> None:
    try:
        import ctypes
        from ctypes import wintypes

        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
        kernel32.CloseHandle(wintypes.HANDLE(handle))
    except (AttributeError, OSError):
        pass


def terminate_process_tree(
    process: subprocess.Popen[str], windows_job: int | None
) -> None:
    """Terminate a timed-out simulator and any compiler/kernel children."""

    if process.poll() is not None:
        if windows_job is not None:
            close_windows_handle(windows_job)
        return
    if os.name == "nt":
        if windows_job is not None:
            close_windows_handle(windows_job)
        else:
            try:
                subprocess.run(
                    ["taskkill", "/PID", str(process.pid), "/T", "/F"],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    check=False,
                    timeout=10,
                )
            except (OSError, subprocess.TimeoutExpired):
                pass
    else:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except OSError:
            pass
    if process.poll() is None:
        try:
            process.kill()
        except OSError:
            pass


def run_process(
    command: Sequence[str],
    *,
    cwd: Path = ROOT,
    quiet: bool = False,
    timeout_seconds: int = 120,
) -> subprocess.CompletedProcess[str]:
    windows_job = create_windows_kill_job()
    try:
        process = subprocess.Popen(
            command,
            cwd=cwd,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            creationflags=(
                subprocess.CREATE_NEW_PROCESS_GROUP if os.name == "nt" else 0
            ),
            start_new_session=os.name != "nt",
        )
        if windows_job is not None and not assign_windows_kill_job(
            windows_job, process
        ):
            close_windows_handle(windows_job)
            windows_job = None
        try:
            output, _ = process.communicate(timeout=timeout_seconds)
            result = subprocess.CompletedProcess(
                command,
                process.returncode,
                stdout=output,
            )
        except subprocess.TimeoutExpired as exc:
            terminate_process_tree(process, windows_job)
            windows_job = None
            try:
                output, _ = process.communicate(timeout=10)
            except subprocess.TimeoutExpired as final_timeout:
                try:
                    process.kill()
                    process.wait(timeout=2)
                except (OSError, subprocess.TimeoutExpired):
                    pass
                if process.stdout is not None:
                    process.stdout.close()
                output = (
                    final_timeout.stdout
                    if isinstance(final_timeout.stdout, str)
                    else ""
                )
            captured = output or (exc.stdout if isinstance(exc.stdout, str) else "")
            result = subprocess.CompletedProcess(
                command,
                124,
                stdout=(
                    captured
                    + f"\n[FAIL] command timed out after {timeout_seconds}s"
                ).lstrip(),
            )
    except OSError as exc:
        result = subprocess.CompletedProcess(
            command,
            127,
            stdout=f"[FAIL] unable to start command: {exc}",
        )
    finally:
        if windows_job is not None:
            close_windows_handle(windows_job)
    if not quiet and result.stdout:
        print(result.stdout.rstrip())
    return result


def record_command(results: List[Tuple[str, str]], name: str, command: Sequence[str]) -> bool:
    result = run_process(command)
    passed = result.returncode == 0
    results.append(("PASS" if passed else "FAIL", name))
    return passed


def memory_comparator_negative_test(temp_dir: Path) -> bool:
    expected = ROOT / "vectors/golden/smoke_output.hex"
    actual = temp_dir / "intentionally_bad_output.hex"
    lines = expected.read_text(encoding="utf-8").splitlines()
    data_line = next(
        index for index, line in enumerate(lines) if line and not line.startswith("@")
    )
    lines[data_line] = "01" if lines[data_line].lower() != "01" else "02"
    actual.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")
    result = run_process(
        [sys.executable, str(SCRIPTS / "compare_trace.py"), "--expected", str(expected), "--actual", str(actual)],
        quiet=True,
    )
    if result.returncode == 1:
        print("[PASS] comparator negative self-test rejected a modified output")
        return True
    print("[FAIL] comparator negative self-test did not report a data mismatch")
    if result.stdout:
        print(result.stdout.rstrip())
    return False


def trace_comparator_negative_test(temp_dir: Path) -> bool:
    expected = ROOT / "vectors/golden/smoke_trace.csv"
    actual = temp_dir / "intentionally_bad_trace.csv"
    text = expected.read_text(encoding="utf-8")
    actual.write_text(
        text.replace("DESC_ACCEPT", "DESC_CORRUPT", 1),
        encoding="utf-8",
        newline="\n",
    )
    result = run_process(
        [
            sys.executable,
            str(SCRIPTS / "compare_trace.py"),
            "--expected",
            str(expected),
            "--actual",
            str(actual),
        ],
        quiet=True,
    )
    if result.returncode == 1:
        print("[PASS] trace comparator negative self-test rejected a modified event")
        return True
    print("[FAIL] trace comparator negative self-test did not report an event mismatch")
    if result.stdout:
        print(result.stdout.rstrip())
    return False


def _version_key(text: str) -> Tuple[int, ...]:
    numbers = tuple(int(part) for part in re.findall(r"\d+", text))
    return numbers or (0,)


def _tool_in_directory(directory: Path, name: str) -> str | None:
    suffixes = (".bat", ".exe", "") if os.name == "nt" else ("",)
    for suffix in suffixes:
        candidate = directory / f"{name}{suffix}"
        if candidate.is_file() and (
            os.name == "nt" or os.access(candidate, os.X_OK)
        ):
            return str(candidate.resolve())
    return None


def _xsim_toolchain_in(directory: Path) -> SimulatorSelection | None:
    xvlog = _tool_in_directory(directory, "xvlog")
    xelab = _tool_in_directory(directory, "xelab")
    xsim = _tool_in_directory(directory, "xsim")
    if xvlog and xelab and xsim:
        return SimulatorSelection(
            "xsim",
            (xvlog, xelab, xsim),
            f"bin={directory.resolve()}",
        )
    return None


def _vivado_bin_dirs(root: Path, version: str = "") -> Iterator[Path]:
    if root.name.lower() == "bin":
        yield root
    yield root / "bin"
    if version:
        yield root / "Vivado" / version / "bin"
    vivado_root = root / "Vivado"
    if vivado_root.is_dir():
        children = sorted(
            (path for path in vivado_root.iterdir() if path.is_dir()),
            key=lambda path: _version_key(path.name),
            reverse=True,
        )
        for child in children:
            yield child / "bin"


def _windows_vivado_installations() -> List[Tuple[Tuple[int, ...], Path, str]]:
    if os.name != "nt":
        return []
    try:
        import winreg
    except ImportError:
        return []

    installations: List[Tuple[Tuple[int, ...], Path, str]] = []
    uninstall_key = r"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall"
    views = (winreg.KEY_WOW64_64KEY, winreg.KEY_WOW64_32KEY)
    for hive in (winreg.HKEY_LOCAL_MACHINE, winreg.HKEY_CURRENT_USER):
        for view in views:
            try:
                base = winreg.OpenKey(
                    hive,
                    uninstall_key,
                    0,
                    winreg.KEY_READ | view,
                )
            except OSError:
                continue
            with base:
                for index in range(winreg.QueryInfoKey(base)[0]):
                    try:
                        child_name = winreg.EnumKey(base, index)
                        with winreg.OpenKey(base, child_name) as child:
                            display_name = str(
                                winreg.QueryValueEx(child, "DisplayName")[0]
                            )
                            install_location = str(
                                winreg.QueryValueEx(child, "InstallLocation")[0]
                            )
                            try:
                                version = str(
                                    winreg.QueryValueEx(child, "DisplayVersion")[0]
                                )
                            except OSError:
                                version = display_name
                    except OSError:
                        continue
                    # Some Xilinx uninstall entries append the install path in
                    # parentheses. Do not mistake a path named "vivado" for
                    # the Vivado product itself (for example, DocNav).
                    lowered = display_name.split("(", 1)[0].lower()
                    if not install_location or not (
                        "vivado" in lowered or "vitis unified" in lowered
                    ):
                        continue
                    installations.append(
                        (_version_key(version), Path(install_location), version)
                    )
    installations.sort(key=lambda item: item[0], reverse=True)
    return installations


def find_xsim_toolchain(explicit_bin: Path | None) -> SimulatorSelection | None:
    if explicit_bin is not None:
        return _xsim_toolchain_in(explicit_bin.expanduser())

    candidate_dirs: List[Path] = []
    configured_bin = os.environ.get("NPU_XSIM_BIN")
    if configured_bin:
        candidate_dirs.append(Path(configured_bin).expanduser())
    for variable in ("XILINX_VIVADO", "VIVADO_HOME"):
        configured_root = os.environ.get(variable)
        if configured_root:
            candidate_dirs.extend(_vivado_bin_dirs(Path(configured_root).expanduser()))

    for directory in candidate_dirs:
        selection = _xsim_toolchain_in(directory)
        if selection is not None:
            return selection

    path_commands = tuple(shutil.which(name) for name in ("xvlog", "xelab", "xsim"))
    if all(path_commands):
        command_paths = tuple(Path(command) for command in path_commands if command)
        parent_dirs = {
            os.path.normcase(str(path.parent.resolve())) for path in command_paths
        }
        if len(parent_dirs) == 1:
            resolved = tuple(str(path.resolve()) for path in command_paths)
            return SimulatorSelection("xsim", resolved, "commands resolved from PATH")

    for _, install_root, version in _windows_vivado_installations():
        for directory in _vivado_bin_dirs(install_root, version):
            selection = _xsim_toolchain_in(directory)
            if selection is not None:
                return selection

    if os.name == "nt":
        for vivado_root in (Path("C:/AMD/Vivado"), Path("C:/Xilinx/Vivado")):
            if not vivado_root.is_dir():
                continue
            versions = sorted(
                (path for path in vivado_root.iterdir() if path.is_dir()),
                key=lambda path: _version_key(path.name),
                reverse=True,
            )
            for version_root in versions:
                selection = _xsim_toolchain_in(version_root / "bin")
                if selection is not None:
                    return selection
    return None


def _configured_executable(name: str, environment_variable: str) -> str | None:
    configured = os.environ.get(environment_variable)
    if configured:
        configured_path = Path(configured).expanduser()
        if configured_path.is_dir():
            executable = _tool_in_directory(configured_path, name)
            if executable:
                return executable
        elif configured_path.is_file():
            return str(configured_path.resolve())
    return None


def find_vcs_executable() -> str | None:
    configured = _configured_executable("vcs", "NPU_VCS_BIN")
    if configured:
        return configured
    vcs_home = os.environ.get("VCS_HOME")
    if vcs_home:
        configured = _tool_in_directory(Path(vcs_home).expanduser() / "bin", "vcs")
        if configured:
            return configured
    return shutil.which("vcs")


def select_simulator(
    requested: str, xsim_bin: Path | None
) -> Tuple[SimulatorSelection | None, str]:
    if requested == "none":
        return None, "disabled by --sim none"
    if requested in ("auto", "xsim"):
        xsim = find_xsim_toolchain(xsim_bin)
        if xsim is not None:
            return xsim, ""
        if xsim_bin is not None:
            return None, (
                f"--xsim-bin does not contain executable xvlog/xelab/xsim: "
                f"{xsim_bin}"
            )
        if requested == "xsim":
            return None, "requested xvlog/xelab/xsim toolchain not found"
    if requested in ("auto", "iverilog"):
        iverilog = shutil.which("iverilog")
        vvp = shutil.which("vvp")
        if iverilog and vvp:
            return SimulatorSelection(
                "iverilog",
                (iverilog, vvp),
                f"compiler={iverilog}",
            ), ""
        if requested == "iverilog":
            return None, "requested iverilog/vvp not found on PATH"
    if requested in ("auto", "verilator"):
        verilator = shutil.which("verilator")
        if verilator:
            return SimulatorSelection(
                "verilator",
                (verilator,),
                f"compiler={verilator}",
            ), ""
        if requested == "verilator":
            return None, "requested verilator not found on PATH"
    if requested == "vcs":
        vcs = find_vcs_executable()
        if vcs:
            return SimulatorSelection("vcs", (vcs,), f"compiler={vcs}"), ""
        return None, "requested VCS not found on PATH, NPU_VCS_BIN, or VCS_HOME"
    return None, "no supported RTL simulator found"


def simulation_sources(testbench: str, full_rtl: bool) -> List[str]:
    if full_rtl:
        entries = [
            line.strip()
            for line in (ROOT / "rtl/files.f").read_text(encoding="utf-8").splitlines()
            if line.strip() and not line.lstrip().startswith("#")
        ]
        sources = [str((ROOT / entry).resolve()) for entry in entries]
    elif testbench == "tb/unit/macro_dot_unit_tb.sv":
        sources = [
            str((ROOT / "rtl/common/npu_types_pkg.sv").resolve()),
            str((ROOT / "rtl/macro/macro_behavior_model.sv").resolve()),
        ]
    else:
        sources = [str((ROOT / "rtl/postop/int24_to_int8_quant.sv").resolve())]
    if testbench == "tb/npu_smoke_tb.sv":
        sources.append(str((ROOT / "tb/models/axi_memory_model.sv").resolve()))
    sources.append(str((ROOT / testbench).resolve()))
    return sources


def simulator_version(simulator: SimulatorSelection, work_dir: Path) -> str:
    version_commands = {
        "xsim": [simulator.commands[0], "--version"],
        "iverilog": [simulator.commands[0], "-V"],
        "verilator": [simulator.commands[0], "--version"],
        "vcs": [simulator.commands[0], "-ID"],
    }
    result = run_process(
        version_commands[simulator.name],
        cwd=work_dir,
        quiet=True,
        timeout_seconds=30,
    )
    lines = [line.strip() for line in (result.stdout or "").splitlines() if line.strip()]
    markers = {
        "xsim": ("Vivado Simulator",),
        "iverilog": ("Icarus Verilog version",),
        "verilator": ("Verilator",),
        "vcs": ("Compiler version", "VCS"),
    }
    for marker in markers[simulator.name]:
        for line in lines:
            if marker.lower() in line.lower():
                return line[:200]
    if lines:
        return lines[0][:200]
    return f"unavailable (version command exited {result.returncode})"


def simulate_iverilog(
    simulator: SimulatorSelection,
    work_dir: Path,
    testbench: str,
    top: str,
    full_rtl: bool,
    run_binary: bool = True,
) -> subprocess.CompletedProcess[str]:
    output = work_dir / f"{top}.vvp"
    command = [
        simulator.commands[0],
        "-g2012",
        f"-I{ROOT}",
        "-s",
        top,
        "-o",
        str(output),
        *simulation_sources(testbench, full_rtl),
    ]
    compiled = run_process(command, cwd=work_dir)
    if compiled.returncode != 0 or not run_binary:
        return compiled
    return run_process([simulator.commands[1], str(output)], cwd=work_dir)


def simulate_verilator(
    simulator: SimulatorSelection,
    work_dir: Path,
    testbench: str,
    top: str,
    full_rtl: bool,
    run_binary: bool = True,
) -> subprocess.CompletedProcess[str]:
    obj_dir = work_dir / f"obj_{top}"
    command = [
        simulator.commands[0],
        "--binary",
        "--timing",
        "-Wno-fatal",
        f"-I{ROOT}",
        "--top-module",
        top,
        "--Mdir",
        str(obj_dir),
        *simulation_sources(testbench, full_rtl),
    ]
    compiled = run_process(command, cwd=work_dir)
    if compiled.returncode != 0 or not run_binary:
        return compiled
    executable = obj_dir / (f"V{top}.exe" if sys.platform.startswith("win") else f"V{top}")
    return run_process([str(executable)], cwd=work_dir)


def simulate_xsim(
    simulator: SimulatorSelection,
    work_dir: Path,
    testbench: str,
    top: str,
    full_rtl: bool,
    run_binary: bool = True,
) -> subprocess.CompletedProcess[str]:
    xvlog, xelab, xsim = simulator.commands
    parsed = run_process(
        [
            xvlog,
            "--sv",
            "--include",
            str(ROOT),
            "--nolog",
            *simulation_sources(testbench, full_rtl),
        ],
        cwd=work_dir,
    )
    if parsed.returncode != 0:
        return parsed

    snapshot = f"{top}_sim"
    elaborated = run_process(
        [
            xelab,
            top,
            "--snapshot",
            snapshot,
            "--timescale",
            "1ns/1ps",
            "--nolog",
        ],
        cwd=work_dir,
    )
    if elaborated.returncode != 0 or not run_binary:
        return elaborated

    command = [
        xsim,
        snapshot,
        "--R",
        "--onerror",
        "quit",
        "--onfinish",
        "quit",
        "--nolog",
    ]
    if os.name == "nt":
        command.append("--nosignalhandlers")
    return run_process(command, cwd=work_dir)


def simulate_vcs(
    simulator: SimulatorSelection,
    work_dir: Path,
    testbench: str,
    top: str,
    full_rtl: bool,
    run_binary: bool = True,
) -> subprocess.CompletedProcess[str]:
    executable = work_dir / ("simv.exe" if os.name == "nt" else "simv")
    compiled = run_process(
        [
            simulator.commands[0],
            "-full64",
            "-sverilog",
            "-timescale=1ns/1ps",
            f"+incdir+{ROOT}",
            "-top",
            top,
            f"-Mdir={work_dir / 'csrc'}",
            "-o",
            str(executable),
            *simulation_sources(testbench, full_rtl),
        ],
        cwd=work_dir,
        timeout_seconds=300,
    )
    if compiled.returncode != 0 or not run_binary:
        return compiled
    return run_process([str(executable)], cwd=work_dir, timeout_seconds=300)


def simulate_rtl(
    simulator: SimulatorSelection,
    work_dir: Path,
    testbench: str,
    top: str,
    full_rtl: bool,
    run_binary: bool,
) -> subprocess.CompletedProcess[str]:
    backends = {
        "iverilog": simulate_iverilog,
        "verilator": simulate_verilator,
        "xsim": simulate_xsim,
        "vcs": simulate_vcs,
    }
    return backends[simulator.name](
        simulator,
        work_dir,
        testbench,
        top,
        full_rtl,
        run_binary,
    )


def publish_output(source: Path, destination: Path) -> None:
    """Atomically publish a per-test output for convenient inspection."""

    temporary = destination.with_name(
        f".{destination.name}.{uuid.uuid4().hex}.tmp"
    )
    try:
        shutil.copy2(source, temporary)
        os.replace(temporary, destination)
    finally:
        if temporary.exists():
            temporary.unlink()


def remove_work_directory(path: Path) -> str | None:
    """Remove a regression work directory without hiding the test result."""

    last_error: OSError | None = None
    for attempt in range(3):
        try:
            shutil.rmtree(path)
            return None
        except FileNotFoundError:
            return None
        except OSError as exc:
            last_error = exc
            if attempt < 2:
                time.sleep(0.2)
    return str(last_error) if last_error is not None else "unknown cleanup error"


def run_host_software_smoke(temp_dir: Path) -> Tuple[str, str]:
    compiler = next(
        (path for name in ("gcc", "clang", "cc") if (path := shutil.which(name))),
        None,
    )
    if compiler is None:
        print("[SKIP] host software smoke: no GCC-compatible C compiler found")
        return "SKIP", "host software smoke"

    executable = temp_dir / (
        "single_macro_smoke.exe" if sys.platform.startswith("win")
        else "single_macro_smoke"
    )
    compile_result = run_process(
        [
            compiler,
            "-std=c11",
            "-Wall",
            "-Wextra",
            "-Werror",
            "-pedantic",
            "-Isw/include",
            "sw/src/npu_driver.c",
            "sw/tests/single_macro_smoke.c",
            "-o",
            str(executable),
        ]
    )
    if compile_result.returncode != 0:
        return "FAIL", "host software compile"
    run_result = run_process([str(executable)])
    return (
        "PASS" if run_result.returncode == 0 else "FAIL",
        "host software smoke",
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--sim",
        choices=("auto", "xsim", "iverilog", "verilator", "vcs", "none"),
        default="auto",
    )
    parser.add_argument(
        "--xsim-bin",
        type=Path,
        help=(
            "directory containing xvlog/xelab/xsim; also configurable through "
            "NPU_XSIM_BIN"
        ),
    )
    parser.add_argument(
        "--suite",
        choices=("all", "compile", "unit", "smoke", "host"),
        default="all",
        help="select the subset to run; common structure/vector checks always run",
    )
    args = parser.parse_args()

    results: List[Tuple[str, str]] = []
    build_dir = ROOT / "build"
    build_dir.mkdir(parents=True, exist_ok=True)
    # Python 3.13 on Windows creates tempfile directories with a restrictive
    # ACL that is unusable under some managed workspaces. Creating a unique
    # directory directly inherits the workspace ACL and remains portable.
    temp_dir = build_dir / f"regression-{uuid.uuid4().hex}"
    temp_dir.mkdir()
    try:
        commands = [
            ("repository structure", [sys.executable, str(SCRIPTS / "check_structure.py")]),
            ("RTL structural lint", [sys.executable, str(SCRIPTS / "lint_rtl.py"), "--tool", "none"]),
            ("generated vectors", [sys.executable, str(SCRIPTS / "gen_smoke_vectors.py"), "--check"]),
        ]
        if args.suite in ("all", "smoke"):
            commands.extend([
              (
                "golden memory comparator",
                [sys.executable, str(SCRIPTS / "compare_trace.py"), "--expected", "vectors/golden/smoke_output.hex", "--actual", "vectors/golden/smoke_output.hex"],
              ),
              (
                "golden trace comparator",
                [sys.executable, str(SCRIPTS / "compare_trace.py"), "--expected", "vectors/golden/smoke_trace.csv", "--actual", "vectors/golden/smoke_trace.csv"],
              ),
            ])
        for name, command in commands:
            record_command(results, name, command)
        if args.suite in ("all", "smoke"):
            results.append(("PASS" if memory_comparator_negative_test(temp_dir) else "FAIL", "memory comparator negative self-test"))
            results.append(("PASS" if trace_comparator_negative_test(temp_dir) else "FAIL", "trace comparator negative self-test"))
        if args.suite in ("all", "smoke", "host"):
            results.append(run_host_software_smoke(temp_dir))

        if args.suite != "host":
            simulator, reason = select_simulator(args.sim, args.xsim_bin)
            if simulator is None:
                status = (
                    "FAIL"
                    if args.sim != "none"
                    and (args.sim != "auto" or args.xsim_bin is not None)
                    else "SKIP"
                )
                print(f"[{status}] RTL simulation: {reason}")
                results.append((status, "RTL simulation"))
            else:
                version = simulator_version(simulator, temp_dir)
                print(
                    f"[INFO] RTL simulator: {simulator.name}; "
                    f"version={version}; {simulator.detail}"
                )
                all_tests = (
                    ("unit", "quantize boundary RTL", "tb/unit/quantize_unit_tb.sv", "quantize_unit_tb", False),
                    ("unit", "Macro signed-DOT boundary RTL", "tb/unit/macro_dot_unit_tb.sv", "macro_dot_unit_tb", False),
                    ("smoke", "single-Macro smoke RTL", "tb/npu_smoke_tb.sv", "npu_smoke_tb", True),
                )
                selected = (
                    all_tests
                    if args.suite in ("all", "compile")
                    else tuple(test for test in all_tests if test[0] == args.suite)
                )
                for test_name, name, testbench, top, full_rtl in selected:
                    work_dir = temp_dir / top
                    work_dir.mkdir()
                    (work_dir / "build").mkdir()
                    if test_name == "smoke":
                        for vector_name in (
                            "input/smoke_input.hex",
                            "weights/smoke_weights.hex",
                        ):
                            destination = work_dir / "vectors" / vector_name
                            destination.parent.mkdir(parents=True, exist_ok=True)
                            shutil.copy2(ROOT / "vectors" / vector_name, destination)
                    if args.suite == "compile":
                        name = name.replace(" RTL", " RTL compile")
                    actual_output = ROOT / "build/rtl_smoke_output.hex"
                    actual_trace = ROOT / "build/rtl_smoke_trace.csv"
                    result = simulate_rtl(
                        simulator,
                        work_dir,
                        testbench,
                        top,
                        full_rtl,
                        run_binary=args.suite != "compile",
                    )
                    results.append(("PASS" if result.returncode == 0 else "FAIL", name))
                    if (
                        test_name == "smoke"
                        and args.suite != "compile"
                        and result.returncode == 0
                    ):
                        generated_output = work_dir / "build/rtl_smoke_output.hex"
                        compare_result = run_process(
                            [
                                sys.executable,
                                str(SCRIPTS / "compare_trace.py"),
                                "--expected",
                                "vectors/golden/smoke_output.hex",
                                "--actual",
                                str(generated_output),
                            ]
                        )
                        compare_passed = compare_result.returncode == 0
                        if compare_passed:
                            try:
                                publish_output(generated_output, actual_output)
                            except OSError as exc:
                                print(f"[FAIL] unable to publish RTL smoke output: {exc}")
                                compare_passed = False
                        results.append(
                            (
                                "PASS" if compare_passed else "FAIL",
                                "RTL writeback versus golden output",
                            )
                        )
                        generated_trace = work_dir / "build/rtl_smoke_trace.csv"
                        trace_result = run_process(
                            [
                                sys.executable,
                                str(SCRIPTS / "compare_trace.py"),
                                "--expected",
                                "vectors/golden/smoke_trace.csv",
                                "--actual",
                                str(generated_trace),
                            ]
                        )
                        trace_passed = trace_result.returncode == 0
                        if trace_passed:
                            try:
                                publish_output(generated_trace, actual_trace)
                            except OSError as exc:
                                print(f"[FAIL] unable to publish RTL smoke trace: {exc}")
                                trace_passed = False
                        results.append(
                            (
                                "PASS" if trace_passed else "FAIL",
                                "RTL event trace versus software golden trace",
                            )
                        )
    finally:
        cleanup_error = remove_work_directory(temp_dir)
        if cleanup_error is not None:
            print(f"[FAIL] unable to remove regression work directory: {cleanup_error}")
            results.append(("FAIL", "regression work-directory cleanup"))

    print("\nRegression summary")
    for status, name in results:
        print(f"  [{status}] {name}")
    failures = [name for status, name in results if status == "FAIL"]
    if failures:
        print(f"[FAIL] regression failed: {len(failures)} test(s)")
        return 1
    skipped = sum(status == "SKIP" for status, _ in results)
    if skipped:
        print(
            f"[INCOMPLETE] available checks passed "
            f"({len(results) - skipped} passed, {skipped} skipped)"
        )
    else:
        print(f"[PASS] regression passed ({len(results)} passed)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
