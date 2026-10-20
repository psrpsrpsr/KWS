# results/exec_plane — one streamed frame of BC-ResNet-1 against a grid of PE geometries

Generated artifacts only (this README excepted). One command, run from the project root (a few seconds):

```bash
~/miniforge3/envs/py312/bin/python scripts/exec_plane.py
```

| File | Content |
|---|---|
| `exec_plane.md` | The report: the demand of one frame, the geometry grid, power and area per residency option, the measured baseline rescheduled per frame, checks, limits |
| `exec_plane.json` | The same numbers as data: facts, every layer, every geometry, every descriptor, the checks |
| `exec_plane.html` | The page (Chinese, self-contained, no network access): choose N, M and the residency option; shape map of the layers against the PE, heatmap and Pareto front of the grid, power terms, baseline per frame. Counts only, no weight or activation value |
| `demand.csv` | Per convolution and frame: kind, reduction K, outputs that share an input vector, input vectors, outputs, MAC, weights |
| `offpe.csv` | Per frame, the operators outside the PE (pooling, residual add, table lookup): nodes, outputs, requantizations |
| `geometry.csv` | One row per geometry (88): rows, cell bytes, fill, beats, lowest clock, input bytes, partial sums, the single-row schedule, and per residency option the total, its terms, area and duty |
| `geometry_kinds.csv` | The same counts per geometry and kind of layer |
| `baseline_frame.csv` | Per descriptor of the measured window re-run: per-call cycles, cycles per column, cycles per frame by category |

Code: `src/kwsnpu/execplane.py` (demand, one geometry, Pareto filter, the per-column model), `scripts/exec_plane.py`
(grid, pricing, report, page), `scripts/templates/exec_plane.html`; tests in `tests/test_exec_plane.py`.

Inputs:

- `bundle/bcresnet_w8a8_v1` (`--bundle`; read, never modified; not in git): layer shapes and parameter sizes
  only. Its identity is recorded in `results/workload/README.md`.
- `results/hw/nc_probe/descriptors.csv` and `probe.json` (`--probe`; `scripts/ncp_probe.py`): measured cycles per
  descriptor of the window re-run on the collaborator's NPU, run `cimp`.
- `results/cim/hops.csv` (`--cim`; `scripts/cim_map.py`): used only for a check.
- `configs/memcim.json`: the assumed energy, leakage and area constants and the always-on clock.

How the numbers are labelled in the report: **arch** (counted from the layer shapes and the mapping programs of
`kwsnpu.mapping`, each program verified to compute every MAC of the frame exactly once), **measured** (counted in
the simulation behind `results/hw/nc_probe`), **model** (a counting model applied to measured numbers), **assumed**
(depends on `configs/memcim.json`; none of its constants is measured).

Checks the script makes itself (a failed check or a local path in an output: exit code 1, nothing written): the MAC
of the hop against the window; every geometry computes the MAC and the outputs of the hop; the single-row schedule
writes every row image once; rows, beats, input bytes and total power agree with `results/cim/hops.csv` on the
three geometries both hold; the descriptor rows add up to the execute phase of the probe; per-call and per-column
cycles give the window back; the per-decision descriptors are the two after the window pool.

What is shown: for one frame per 10 ms, what each kind of layer asks of a PE (reduction, sharing, MAC); how rows,
storage, beats, lane traffic and partial sums move over N in 2..64 and M in 1..32; an order of magnitude of power
and area for three ways to keep the weights; how many cycles the existing data path would spend per frame if its
descriptors were called one column at a time.

What is not shown: that the exported weights give the same decisions when run frame by frame (see
`results/stream/`); the cycles a sequencer needs around the beats of a new PE (nothing of it is designed); a
measured or synthesised power or area (every microwatt and mm2 comes from assumed constants, and a ranking between
neighbouring geometries is not a result); that the baseline's engines can in fact be started on one column (the
per-frame figure is a counting model that keeps their loops as they are).
