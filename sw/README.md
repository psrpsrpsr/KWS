# Single-Macro NPU software scaffold

This directory contains the v0.1 register definitions, a small portable C
driver, and a host-only MMIO smoke test. The smoke test validates the software
control sequence; it does **not** execute Macro arithmetic or prove the RTL.
The provisional payload contract accepts only DOT descriptors with
`element_count` in `1..256`; the driver rejects unsupported requests before
writing MMIO.

Layout:

```text
sw/
  include/npu_regs.h       register map shared by software and verification
  include/npu_driver.h     public driver API and descriptor definition
  src/npu_driver.c         descriptor submission and completion polling
  tests/single_macro_smoke.c  deterministic host MMIO model and smoke test
```

Compile from the repository root with GCC or Clang:

```sh
gcc -std=c11 -Wall -Wextra -Werror -pedantic -Isw/include \
  sw/src/npu_driver.c sw/tests/single_macro_smoke.c \
  -o single_macro_smoke
./single_macro_smoke
```

A successful run prints:

```text
PASS: single-Macro host MMIO submit/completion smoke
```

and exits with status `0`. Platform code can connect the same driver to real
MMIO by providing `read32`, `write32`, and (optionally) `fence` callbacks.
