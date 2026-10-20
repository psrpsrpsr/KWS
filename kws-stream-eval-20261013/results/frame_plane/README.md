# results/frame_plane — BC-ResNet-1 executed one frame at a time: state, steps, cycles

Generated artifacts only (this README excepted). One command, run from the project root (about a minute), after
`scripts/exec_plane.py`:

```bash
~/miniforge3/envs/py312/bin/python scripts/frame_plane.py
```

| File | Content |
|---|---|
| `frame_plane.md` | The report: timing, state under two policies, the steps of one frame on the candidate geometries, cycles under two assumed builds next to the baseline, the bit-exact comparison, checks, limits |
| `frame_plane.json` | The same numbers as data: facts, every node, every state ring, every candidate, the runs, the checks |
| `frame_plane.html` | The page (Chinese, self-contained, no network access): the two execution planes side by side, one frame played step by step with the pseudocode of the step, the PE with the units behind it and the state rings side by side (a pseudocode line brings out its part of the hardware and back; the lines and their counts are those of `src/kwsnpu/scenario.py`), the state inventory, the decision lag, the candidates. Counts only, no weight, activation or feature value |
| `schedule.csv` | Per node: kind, output shape, lag behind the input, own look-ahead, ring depth under each policy |
| `state.csv` | Per policy and state ring: kind (line / delay / window), the reader that sets its depth, bytes per frame, frames, bytes |
| `steps.csv` | Per geometry, policy and step of a frame: node, operator, weight row, beats, lane bytes, lanes and columns used, sums, partial-sum adds, outputs, lane words (4-byte and N-byte), and for the nodes outside the PE bytes read, re-quantisations, lookups |
| `candidates.csv` | Per geometry, policy, build and weight residency: the counts of a frame, lane words for four memory layouts, cycles by category, lowest clock, the share of cycles in which the PE computes, and the two terms the cycle rule leaves out (`param_cycles`, `psum_cycles`) |
| `builds.csv` | Per geometry, policy and residency, a grid between the builds: bytes per memory access (4 .. 64) x re-quantisation units (1 .. 8) x stages one after the other or overlapped; cycles by category |
| `bit_exact.csv` | Per geometry and policy: frames fed, decisions and pool-input values compared with stream execution and how many differ, state bytes, MAC of a steady frame |

Code: `src/kwsnpu/framemachine.py` (schedule, program, cycle rule, the machine), `scripts/frame_plane.py`
(tables, comparison, checks, report, page), `scripts/templates/frame_plane.html`; tests in
`tests/test_frame_machine.py`.

Inputs:

- `bundle/bcresnet_w8a8_v1` (`--bundle`; read, never modified; not in git): the integer graph, and its golden
  inputs joined in time as the feature stream of the comparison (`--frames`, default 360). Its identity is recorded
  in `results/workload/README.md`.
- `results/exec_plane/exec_plane.json` (`--exec-plane`; `scripts/exec_plane.py`): the counts of the same geometries,
  the work outside the PE, and the measured baseline data path rescheduled per frame.
- `configs/frame_machine.json`: the candidate geometries, the two builds, the grid between them and the two ways to
  hold the weights the cycles are computed for. All of them are assumptions for discussion.

How the numbers are labelled in the report: **arch** (counted from the graph and the mapping programs of
`kwsnpu.mapping`), **checked** (executed frame by frame and compared bit for bit with `kwsnpu.streamexec`),
**measured + model** (the baseline of `results/exec_plane`: measured cycles of the window re-run, rescheduled per
frame by a counting model), **assumed** (depends on a build of `configs/frame_machine.json`).

Checks the script makes itself (a failed check or a local path in an output: exit code 1, nothing written): the
frame machine gives the decisions and the pool-input values of stream execution on every candidate and under both
policies, and the compared values are not trivial; the state of the `hold` policy equals
`bcresnet.streaming_buffers` and the state of `results/exec_plane`; `recompute` saves exactly the rings it drops;
the MAC of a steady frame, counted as the convolutions the machine ran times their MAC, equals the MAC of the hop
(plus the recomputed nodes); rows, beats,
lane bytes, partial sums and outputs of the programs equal `results/exec_plane`; so does the work outside the PE;
the decision lag equals the look-ahead added along the path; the cycle categories add up; the build grid gives
the builds' cycles at their points and no knob turned up adds a cycle; every kernel is symmetric in time; in a
build without overlap the category compute is the PE beats. The page repeats the cycle rule in the
browser on every step and compares the totals with the script's for all 40 combinations.

What is shown: that the exported weights can be executed one frame per 10 ms with 14,752 bytes of state and the
same decisions as stream execution, 58 frames after the end of a window; which tensors that state is (61% waits
for the temporal branch of a residual block) and that recomputing 8 depthwise convolutions removes 3,760 bytes of
it for 9.9% more MAC, bit for bit; what one frame moves on five geometries; and, under two assumed builds, where
the cycles of a frame go (in the lean build the PE computes in about a tenth of them), and what each knob
outside the PE (memory word, re-quantisation units, overlapped stages) removes.

What is not shown: a design. No RTL, netlist or timing closure stands behind a cycle; address generation, the
sequencer's own storage, the parameter fetches and the partial sums that wait between visits cost nothing in the
cycle rule. The report sizes the last two next to the cycles (21,864 parameter bytes per frame: +5,466 accesses
through a 32-bit word, +54% with the partial sums at (16, 4) lean), and with them the frame machine is 2.0, not
3.0, times below the baseline, which itself spends 41% of its cycles on addresses and on programming the macro
row. Under `matched` the categories name the stage that bounds a step, not the time a unit works; lane reads are
counted as programmed,
without a gather that keeps words between beats. Accuracy is not measured here (`results/stream/`), nor power
(`results/exec_plane/` gives orders of magnitude from assumed constants). The baseline per frame is a counting
model: that the existing engines can be started on one column is not verified.
