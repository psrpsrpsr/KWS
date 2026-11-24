"""Compile/run the independent CSV driver with a host MMIO model, never EDA.

The test proves byte formatting and software queue/drain behavior; it is not
evidence that the UART RTL, actual DMA bus, pad, or PER gate has passed.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]
SOURCES = [ROOT / "sw/fullsoc/str1_uart_csv.c",
           ROOT / "sw/fullsoc/str1_uart_csv.h",
           ROOT / "sw/tests/test_str1_uart_csv.c"]


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cc", default=shutil.which("gcc") or shutil.which("clang"))
    parser.add_argument("--riscv-cc", type=Path,
                        help="optional GCC: compile/link the real RV32 MMIO backend, without execution")
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    if not args.cc:
        parser.error("a host C compiler is required (--cc)")
    cc = str(Path(args.cc).resolve())
    out = args.out.resolve() if args.out else Path(tempfile.mkdtemp(prefix="uart-csv-"))
    out.mkdir(parents=True, exist_ok=True)
    report_path = out / "report.json"
    if report_path.exists():
        parser.error("output already contains report.json; choose a new output")
    report = {"passed": False, "scope": "host_formatter_and_MMIO_model_only",
              "source_sha256": {str(p.relative_to(ROOT)): digest(p) for p in SOURCES},
              "commands": []}
    env = dict(os.environ)
    env["PATH"] = str(Path(cc).parent) + os.pathsep + env.get("PATH", "")

    def run(command, label, marker=None):
        result = subprocess.run(command, cwd=str(ROOT), env=env,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                universal_newlines=True, timeout=60)
        log = out / (label + ".log")
        log.write_text(result.stdout, encoding="utf-8")
        report["commands"].append({"command": command,
            "returncode": result.returncode, "log": str(log),
            "log_sha256": digest(log)})
        if result.returncode or (marker and marker not in result.stdout):
            raise RuntimeError(label + " failed: " + result.stdout[-3000:])
        return result.stdout

    try:
        report["compiler_version"] = subprocess.check_output(
            [cc, "--version"], env=env, universal_newlines=True)
        for optimization in ("0", "2"):
            exe = out / ("test-o" + optimization + (".exe" if os.name == "nt" else ""))
            commands = [
                [cc, "-std=c99", "-Wall", "-Wextra", "-Werror", "-O" + optimization,
                 "-DSTR1_UART_CSV_TEST_MMIO", "-I" + str(ROOT / "sw/fullsoc"),
                 str(SOURCES[0]), str(SOURCES[2]), "-o", str(exe)],
                [str(exe)],
            ]
            for index, command in enumerate(commands):
                label = "o" + optimization + ("-compile" if index == 0 else "-run")
                output = run(command, label, "STR1_UART_CSV_HOST_PASS" if index == 1 else None)
                if index == 1:
                    print(output.strip())
        if args.riscv_cc:
            cross = args.riscv_cc.resolve()
            env["PATH"] = str(cross.parent) + os.pathsep + env["PATH"]
            if cross.name.endswith("gcc.exe"):
                prefix, suffix = cross.name[:-7], ".exe"
            elif cross.name.endswith("gcc"):
                prefix, suffix = cross.name[:-3], ""
            else:
                raise ValueError("--riscv-cc must name GCC; sibling nm/size are required")
            nm = cross.with_name(prefix + "nm" + suffix)
            size = cross.with_name(prefix + "size" + suffix)
            for source in (ROOT / "sw/fullsoc/start.S", ROOT / "sw/fullsoc/link.ld"):
                report["source_sha256"][str(source.relative_to(ROOT))] = digest(source)
            harness = out / "rv32_link_only.c"
            harness.write_text("/* Link-only probe: no MMIO is executed. */\nint main(void) { return 0; }\n", encoding="utf-8")
            report["harness_sha256"] = digest(harness)
            flags = ["-march=rv32imc_zicsr", "-mabi=ilp32", "-Os", "-g",
                     "-ffreestanding", "-fno-builtin", "-msmall-data-limit=0",
                     "-Wall", "-Wextra", "-Werror", "-I" + str(ROOT / "sw/fullsoc")]
            obj = out / "str1_uart_csv-rv32.o"
            elf = out / "str1_uart_csv-link-only.elf"
            run([str(cross)] + flags + ["-c", str(SOURCES[0]), "-o", str(obj)], "rv32-compile")
            run([str(cross)] + flags + ["-nostdlib", "-nostartfiles", "-Wl,--no-relax",
                "-T", str(ROOT / "sw/fullsoc/link.ld"),
                str(ROOT / "sw/fullsoc/start.S"), str(harness), str(obj), "-o", str(elf)], "rv32-link")
            undefined = run([str(nm), "-u", str(elf)], "rv32-undefined")
            if undefined.strip():
                raise RuntimeError("RV32 linked image has undefined symbols: " + undefined)
            size_output = run([str(size), "-A", str(elf)], "rv32-size")
            report["riscv"] = {"compiled_and_linked": True, "executed": False,
                "test_mmio_define": False, "undefined_symbols": undefined.strip(),
                "production_linker_bss_assertion_passed": True,
                "compiler_version": run([str(cross), "--version"], "rv32-version"),
                "elf_sha256": digest(elf), "object_sha256": digest(obj),
                "section_sizes": size_output}
            print("STR1_UART_CSV_RV32_LINK_PASS undefined=0 production_linker_bss_assertion=PASS executed=false")
        report["inputs_unchanged"] = all(
            digest(ROOT / name) == expected for name, expected in report["source_sha256"].items())
        if not report["inputs_unchanged"]:
            raise RuntimeError("test source changed while testing")
        report["passed"] = True
    except Exception as error:
        report["error"] = str(error)
        print(str(error), file=sys.stderr)
    finally:
        report_path.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print("report=" + str(report_path))
    return 0 if report["passed"] else 1


if __name__ == "__main__":
    sys.exit(main())
