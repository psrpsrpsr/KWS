# results/hw/nc_probe — cycle baseline of the collaborator's NPU

Generated artifacts only. One command, run from the project root (about 40 seconds on 8 cores):

```bash
~/miniforge3/envs/py312/bin/python scripts/ncp_probe.py --record <record>
```

`<record>` is one of the perf records the collaborator delivered with the design
(`ref/hardware/nebulacore_20261007/collaborator_data_v1/snapshot/05_asic_history/rtl/*.perf.json`; the two files
there hold the same counters). It is optional: without it the comparison table of section 1 and one check are left
out, every other number is the same.

| File | Content |
|---|---|
| `probe.md` | The report: cycles per kind of operation and per category, memory traffic, the macro, the checks |
| `probe.json` | The same numbers as data, per run, per kind and per descriptor (with the cycles of every state) |
| `descriptors.csv` | One row per run and descriptor: shape, MAC, cycles by category, events, derived rates |
| `states.csv` | Cycles per run, kind of operation and state of the owning engine, with the category |
| `nc_baseline.html` | The animated page (Chinese, self-contained, light and dark): the 69 descriptors on one cycle axis, the table per kind, a cycle-by-cycle replay of the first 1,000 cycles of every descriptor (data path, waveform, counters), the average loop of the selected descriptor, the table per descriptor, the checks |

Open the page from a file manager or with any static server bound to 127.0.0.1. The address keeps the selection
(`#d=<descriptor>&c=<cycle>`).

The probe is `hw/npu/nc_probe/` (its README describes the records and the categories); the reader is
`src/kwsnpu/cycleprobe.py`; the page template is `scripts/templates/ncp_baseline.html`.

Inputs:

- `ref/hardware/nebulacore_20261007/targets/nc_a0_single_macro` (`--nebulacore`; read, never modified; not in git):
  the design, its full-network testbench and the testbench's fixture. The names of states, opcodes, engines and
  phases in the outputs are read from its sources at run time.
- `bundle/bcresnet_w8a8_v1` (`--bundle`; not in git): the network the fixture was made from; gives the MAC,
  the node names and the output bytes of every descriptor.
- `hw/macro/cim_macro_param/` for the `cimp` run, `hw/npu/nc_probe/tb/` for the probe and the bind file.
- Verilator (`--verilator`, default: on PATH). Without it, or without `ref/`, the script writes nothing and exits
  with code 2.
- Work files (the two Verilator builds, the raw probe records, a link to the fixture) go to `.scratch/ncp_probe/`.
  Material under `ref/` appears in the outputs as file counts and sha256 only; the simulators' console output is
  not stored. The probe reads no data bus: no weight, activation or logit value is in any file here.

Checks the script makes itself (it exits with code 1 and writes nothing if one fails): the testbench prints the same
PASS line in both runs; the histogram adds up to the cycles sampled; no cycle is unclassified; the categories add up
to the execute phase; every descriptor writes exactly its output bytes; macro pulses equal macro results and the
testbench's own count; both runs execute the same descriptors with the same memory traffic; only descriptors of the
dense engine pulse the macro; 32 global writes per weight group; for descriptors traced from start to end, the
event counts rebuilt from the trace equal the counters; and, with `--record`, the collaborator's own counters equal
ours where the definitions are alike. The page repeats five consistency checks on the data it embeds.

Limits: simulated cycles of this RTL revision on one sample, with the model already loaded and no bus in front of
the core. Not synthesised: no area, timing, power or energy follows from these files. The categories are assigned
from state names (`RULES` in `src/kwsnpu/cycleprobe.py`).
