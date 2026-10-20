# results/stream — frontend check, isolated-clip and spliced-stream accuracy of BC-ResNet-1 W8A8

Generated artifacts only (this README excepted). One command, run from the project root (roughly an hour of CPU
with 2 workers on the full test set; a re-run with a warm cache takes seconds):

```bash
~/miniforge3/envs/py312/bin/python -B scripts/stream_eval.py
```

| File | Content |
|---|---|
| `stream_eval.md` | The report: the three parts with their counts, and what they do and do not show |
| `stream_eval.json` | The same numbers as data, plus the sha256 of every input |
| `frontend_golden.csv` | Values compared and differing per frontend stage |
| `isolated_per_class.csv`, `isolated_confusion.csv`, `isolated_categories.csv` | Isolated clips: recall per class, 12 x 12 and silence / unknown / keyword confusion counts |
| `aligned_accuracy.csv` | Correct predictions at window start = 100 x clip (offset 0) and at offset +25: isolated clip, window re-run on the stream, stream execution |
| `accuracy_by_offset.csv` | Accuracy of the stream decision by offset -50 .. +50 hops of the window start from the clip start |
| `run_width_counts.csv`, `reach_by_interval.csv` | Run of consecutive correct decisions per keyword clip; fraction of keyword clips reached at every phase by one decision every H hops |

Code: `src/kwsnpu/frontend.py` (fixed-point log-mel frontend), `src/kwsnpu/streamexec.py` (stream execution and window
re-run), `scripts/stream_eval.py` (this report); tests in `tests/test_frontend.py`, `tests/test_streamexec.py`.

Inputs:

- `bundle/frontend_alternate/{frontend,network,golden20}`
  (`--frontend`, `--network`, `--golden`; read, never modified; not in git): the frontend spec bundle (all
  constants are read from it at run time), the integer network bundle, and 20 golden clips with the eight captured
  frontend stages. They appear in the outputs as manifest sha256 only.
- The public Speech Commands v0.02 test set, unpacked in `.scratch/datasets/sc_test_v002/` (`--dataset`; 12 class
  folders, 4,890 clips). Archive: http://download.tensorflow.org/data/speech_commands_test_set_v0.02.tar.gz, sha256
  `cc2a00c1147c2254e9be3fa0f779d8c17421dc349b86366567a8edfa9acd51df` (the unpacked directory is identified in the
  outputs by a hash over its file list and the sha256 of each file; the archive itself is not re-checked). Without
  the directory the script prints the URL and the sha256 and exits with code 2; it never downloads.
- Fixed random order of the clips: seed 20261007. `--limit N` takes the first N clips of it (smoke runs; do not
  commit those outputs). `--workers` is 1 or 2 (about 2 GB each).
- Work files (features, projections, logits) go to `.scratch/stream_eval/`, keyed by the sha256 of the inputs and of
  the three source files they depend on.

Checks the script makes itself: the frontend differs from the golden captures in no value (otherwise exit code 1,
after writing the outputs); chunking the stream execution does not change the interior frames (otherwise it stops).

What is shown: the fixed-point frontend, written from the bundle's manifest, reproduces the golden captures at all
eight stages; the accuracy of the exported integer network on isolated 1 s test clips; how much accuracy changes
when the same clips are spliced into one stream and the network is either re-run on a 101-frame window cut from it
(zero padding in time at the window edges) or executed as a stream (frame-level tensors over the whole stream, the
classifier pool as a running sum, one decision per 10 ms hop).

What is not shown: behaviour on real continuous audio (the stream is isolated clips joined without gaps; at a nonzero
offset a window mixes two clips and is scored against the clip the offset is measured from); any hardware result
(latency, energy, area); a field false-accept rate. The network was exported for the frontend of the same bundle; no
other frontend is evaluated here.
