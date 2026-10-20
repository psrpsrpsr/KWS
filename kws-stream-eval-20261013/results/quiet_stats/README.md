# results/quiet_stats — exactly repeated frames, floors, settle and resume

Generated artifacts only (this README included). One command, run from the project root:

```bash
~/miniforge3/envs/py312/bin/python -B scripts/quiet_stats.py
```

| File | Content |
|---|---|
| `quiet_stats.md` | The report: floors, Q1 to Q4 tables, what is and is not shown |
| `quiet_stats.json` | The same numbers as data, the checks, the sha256 of every input |
| `repeats.csv` | Q1: per scope (clip / stream), input and floor: frames, equal to the frame before, entirely at the floor, frames in runs of at least N, first repeat |
| `run_hist.csv` | Q1, spliced-stream inputs: per input and floor, the runs of equal frames by length (`runs` that begin in the input's frames, `frames` of the input lying in runs of that length) |
| `pos_ge.csv` | Q1, spliced-stream inputs: per input, floor and n, the frames whose position in their run is at least n, and their share of the frames |
| `zero_onset.csv` | Q1: frames until the features repeat after real audio turns into zero samples |
| `floor_accuracy.csv` | Q2: floor, percentile, accuracy with standard error overall and per group, changed decisions, and the shares of frames entirely at the floor / equal to the frame before per input |
| `inside_nodes.csv` | Q3: per floor and node (index in the graph, kind of the ring it feeds): hops, 32-byte words and elements equal to the hop before |
| `inside_kinds.csv` | Q3: the same summed per ring kind |
| `settle_nodes.csv` | Q4: per run and node: constant-input hops until its output repeats and until its ring holds identical frames |
| `settle_skip.csv` | Q4: per run and variant: values compared after the skipped hops, equal or not, first difference |
| `gate_stream.csv` | Q5a: per spliced-stream input and a: hops, hops gated, longest run of gated hops, gated hops whose features already equal the frame of zero samples |
| `gate_run_hist.csv` | Q5a: the runs of gated hops by length (`runs` that begin in the input's frames, `frames` of the input lying in runs of that length) |
| `gate_pos_ge.csv` | Q5a: per input, a and n, the gated hops at position n or later in their run, and their share of the hops |
| `gate_accuracy.csv` | Q5b: per a, isolated-clip accuracy of the gated function with standard error, change against no gate, clips touched, changed decisions, paired difference |
| `peak_bits.csv` | Q5d: per spliced-stream input and bit length 0 .. 16 of the peak of a frame: hops, share, cumulative share |
| `hold_stream.csv` | Q6a: per spliced-stream input and dead zone h: frames equal to the frame before, frames in runs of at least N, longest run, elements held |
| `hold_run_hist.csv` | Q6a: the runs of equal output frames by length, as `run_hist.csv` with h for the floor |
| `hold_pos_ge.csv` | Q6a: per input, h and n, the frames at position n or later in their run |
| `hold_accuracy.csv` | Q6b: per h, isolated-clip accuracy behind the hold, changed decisions, paired difference |

Code: `src/kwsnpu/quietstat.py` (pure functions), `scripts/quiet_stats.py` (this measurement); tests in `tests/test_quietstat.py`, `tests/test_quiet_stats.py`.

Inputs (identified by sha256; read, never modified):

- Frontend bundle manifest `562bc322f24a3442118d4c8981efa7f925ee7d87ea8a0254fef2a325ecac4e2d` and network bundle manifest `a60e1ee83ba78960508d5afdd78558e553fb472c89de54bcbc8047f132818410` (`--frontend`, `--network`; under `ref/`, not in git).
- Speech Commands v0.02 test set unpacked in `.scratch/datasets/sc_test_v002/` (`--dataset`): 4,890 clips, file list sha256 `e4fa293ac75fa31a53e2543d331420b8659739b981fa0bb0578eb0887ace778e`; archive http://download.tensorflow.org/data/speech_commands_test_set_v0.02.tar.gz, sha256 `cc2a00c1147c2254e9be3fa0f779d8c17421dc349b86366567a8edfa9acd51df` (not re-checked here).
- `results/stream/stream_eval.json` (sha256 `d921b16093694eb343263fcb622e093aa20f3eace7ae9d5fb0c9f3095f41cff0`): the isolated-clip counts the no-floor row has to reproduce.
- Source files the results depend on (the modules under `src/kwsnpu/` this script imports, and the script): sha256 over their sha256 `6f35b1177f7022f7202fdec9c26d20182645f97c02ceebe9f66b5ca694f0c75d`.
- Clip order seed 20261007; `--limit` None; work files in `.scratch/quiet_stats/`.

Evidence mark: measured on public audio with the bundle's fixed-point model, not on silicon. Attenuated (samples divided by 10 / 100) and synthetic (zero samples) inputs are marked in every table.

Checks the script makes itself (all passed, otherwise nothing is written and the exit code is 1):

- stream features equal clip features: the 97 frames of every clip that lie entirely inside it are equal in the spliced stream and in the clip alone; clips differing: 0 of 4,890
- floor grid: 8 floors, ascending, percentiles ascending from 7.94 % to 78.45 %
- run-length histograms: 72 stream rows, 3,985 lines: the frames of the runs add up to the frames of the row; the frames beyond the first of their run are the frames equal to the one before; the frames in runs of at least N are the counts above for N = 2, 8, 16, 58, 100, 200; the three groups add up to the whole stream
- position in the run: 1,152 counts: position >= 1 is every frame, >= 2 the frames equal to the one before; never more than the frames in runs of that length; equal to the sum of max(L - n + 1, 0) over the runs where the input is a whole stream; the three groups add up to the whole stream
- Q1 counts consistent: 135 rows: every frame equal to the one before lies in a run of at least 2 (inside a clip at most twice as many frames do); counts do not grow with the run length
- Q1 monotone in the floor: 15 inputs: a higher floor never gives fewer equal frames or fewer frames entirely at the floor
- zero samples repeat: all-zero samples: every frame equals the frame before in 18 rows; first repeat at frame 1
- no floor reproduces results/stream: correct 4,716 of 4,890, keyword 3,950, unknown 360, silence 406; equal to results/stream/stream_eval.json on the same inputs
- Q2 counts consistent: 9 rows: correct = correct without a floor - right to wrong + wrong to right, and the sum of the groups
- Q3 chunking: the frames of the 35 ring-feeding tensors do not depend on how the stream is cut into chunks (300 frames compared, tensors differing: 0)
- Q3 counts consistent: 3 floors x 35 nodes: the three classes of words and of elements add up, 20,000 hops each; the hops with every output equal are among the hops with an equal input frame
- frame machine equals stream execution: 3 runs, 2,526 decisions of the frame-by-frame model, differing from stream execution: 0
- Q4 settles inside the constant stretch: 3 of 3 runs settle within 400 hops of constant input
- zero samples give one frame: the 101 frames of an all-zero clip and the 1,001 frames of the all-zero stream are one and the same feature frame Z
- peak of a frame in bits: 8 inputs: the 17 counts add up to the hops; the hops with 0 bits are the hops gated at a = 0, those with at most 1 bit the hops gated at a = 1; zero samples have every hop at 0 bits
- gate: zeros and a = 0: zero samples are gated at every a (share 100 %); at a = 0 every gated hop has all-zero samples and its unchanged features are Z
- gate: monotone in a: 96 rows: a larger a never gates fewer hops and never lowers the count of gated hops at position n or later, for the 16 values of n
- gate: runs consistent: the frames of the runs add up to the gated hops; position >= 1 is every gated hop; whole streams follow from their runs; the three groups add up to the whole stream
- Q5 counts consistent: 10 values of a: correct = correct without a gate - right to wrong + wrong to right; a decision changes only where the features changed; no grid point is left between the last a inside and the first outside, for one standard error and for paired |z| <= 2 and <= 1
- hold: h = 0 is the unchanged input: 8 stream inputs: the runs by length and the frames by position at h = 0 are those of Q1 without a floor; no clip's features change, correct 4,716 as without a floor
- hold: output within h of the input: 48 stream rows and 6 clip passes: no element of the output differs from its input by more than h
- hold: runs and counts consistent: 6 dead zones: the runs add up to the frames, position >= 2 is the frames equal to the one before, the three groups add up to the whole stream; constant input (zero samples) repeats at every h; correct = correct without a hold - right to wrong + wrong to right

## Fields for readers

Three families of settings make frames repeat; each has the same four parts in `quiet_stats.json`. "No setting" is `floor: null`, and for the hold `h: 0`; the gate has no such row (its base is `q5.base`).

| | Floor (max(x, v) per band) | Gate (every sample of the frame within +-a) | Hold (dead zone h per band) |
|---|---|---|---|
| Key of the setting | `floor` (8-bit feature value; `null` = none) | `a` (16-bit sample units) | `h` (8-bit feature units; 0 = none) |
| Settings | `floors[].floor` (+ `percentile`) | `q5.grid` (stream statistics), `q5.chosen.evaluated` (accuracy) | `q6.grid` |
| Accuracy rows | `q2.rows[]` | `q5.accuracy[]` | `q6.accuracy[]` |
| Choice | `q2.chosen` | `q5.chosen` | `q6.chosen` |
| Stream rows per input | `q1.rows[]` with `scope` = `stream` | `q5.stream[]` | `q6.stream[]` |
| Runs by length per input | `run_hist.csv` | `gate_run_hist.csv` | `hold_run_hist.csv` |
| Position counts per input | `q1.pos_ge[]`, `pos_ge.csv` | `q5.pos_ge[]`, `gate_pos_ge.csv` | `q6.pos_ge[]`, `hold_pos_ge.csv` |

- Accuracy rows (all three): `clips`, `correct`, `accuracy`, `se` (binomial, of that accuracy alone), `groups.{keyword,unknown,silence}.{clips,correct,accuracy,se}`, `changed`, `right_to_wrong`, `wrong_to_right`, `wrong_to_wrong`, and the paired fields `diff_points` = 100 (wrong_to_right - right_to_wrong) / clips, `diff_se_points` = 100 sqrt(a + b - (a - b)^2 / n) / n, `z` = (b - a) / sqrt(a + b) (`null` when no decision moved between right and wrong). Gate and hold rows also carry `clips_changed_features` and `within_one_se`; the gate `delta_points` (= `diff_points`).
- Choice (all three): `within_one_se` (largest setting within one standard error of a single accuracy), `next_higher` (the next evaluated setting above it), `paired_within_1`, `paired_within_2` (largest setting with paired |z| <= 1, <= 2; `null` when none). Use the paired ones to compare settings; `within_one_se` is kept because Q3 and Q4 were run at those floors.
- Stream rows, `input` one of keyword, unknown, silence, all, silence_only, silence_only_div10, silence_only_div100, zeros, with `mark`. Floor and hold: `frames`, `pairs`, `equal_prev`, `run_ge` {N: frames in runs of at least N}, `longest_run` (floor also `all_floor`; hold also `elements`, `elements_held`). Gate: `hops`, `gated`, `already_z`, `longest_run`.
- Position counts: rows `input`, `mark`, the setting key, `n`, `count`, and the denominator (`frames` for floor and hold, `hops` for the gate), `share`. `count` = frames that are the n-th or later identical frame in a row: for floor and hold, position in the run of equal frames (n = 1 is every frame, n = 2 the frames equal to the one before); for the gate, position in the run of gated hops (n = 1 is every gated hop). The 16 values of n are in `q1.positions`.
- Runs by length (CSV): `run_length`, `runs` (runs that begin in the input's frames), `frames` (frames of the input in runs of that length); for the five whole streams frames = run_length x runs.
- `q5.peak_bits[input]`: 17 counts, index b = bit length (0 .. 16) of the largest |sample| of the frame of a hop; they add up to the hops of the input. Also `peak_bits.csv`.
- Settle counts (`q4.runs[].settle_outputs`, `.settle_rings_uniform`, per node in `.nodes[]`): hops of constant input. "All rings uniform" is the state observed after the input has been constant for the count; it is not the test for stopping (rings can each be uniform while holding different generations of data). The test is the count on the input.

Exact paths in `quiet_stats.json` for another script (every row is a flat object; select rows by the keys named, do not rely on their order):

| Quantity | Path | Select by | Value |
|---|---|---|---|
| Gated share of hops per input and gate value | `q5.stream[]` | `input`, `a` | `gated` / `hops` |
| Share of hops at run position >= n, floors | `q1.pos_ge[]` | `input`, `floor` (`null` = no floor), `n` | `share` (= `count` / `frames`) |
| Share of hops at run position >= n, gate | `q5.pos_ge[]` | `input`, `a`, `n` | `share` (= `count` / `hops`; gated hops at position >= n of their run of gated hops) |
| Share of hops at run position >= n, hold | `q6.pos_ge[]` | `input`, `h`, `n` | `share` (= `count` / `frames`) |
| Paired accuracy change per floor | `q2.rows[]` | `floor` (`null` = the base row) | `diff_points`, `diff_se_points`, `z` |
| Paired accuracy change per gate value | `q5.accuracy[]` | `a` (only the values in `q5.chosen.evaluated`) | `diff_points`, `diff_se_points`, `z` |
| Paired accuracy change per hold setting | `q6.accuracy[]` | `h` (0 = the base row) | `diff_points`, `diff_se_points`, `z` |
| Largest setting inside paired |z| <= 1, <= 2 | `q2.chosen`, `q5.chosen`, `q6.chosen` | | `paired_within_1`, `paired_within_2` (`null` = none) |
| Peak-bits counts | `q5.peak_bits[input]` | `input`; list index = bits 0 .. 16 | hops with that bit length |
