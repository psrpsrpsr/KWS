# results/window_stream

Whole-window recomputation against per-frame streaming for BC-ResNet-1: what one decision costs in either form
(MAC, memory traffic, storage, cycles), how the comparison moves with the interval between decisions, what the two
forms recognise, and what a cold start costs. Generated artifacts only (this README excepted):

    ~/miniforge3/envs/py312/bin/python -B scripts/window_stream.py

Inputs: configs/window_stream.json, configs/kws_patterns.json (the public table of the network), results/exec_plane,
results/hw/nc_probe, results/access_trace, results/stream, results/kws_patterns (price list), results/stream_chain.

| file | content |
|---|---|
| window_stream.json | every table as data with units and marks |
| window_stream.md | the same as tables, with limits |
| per_decision.csv | one row per quantity: whole window, streamed frame, decision nodes, ratio |
| interval.csv | one row per decision interval: ratios, reach, clock of the window form, first-order uW |
| window_stream.html | the page (opens offline): this result embedded in scripts/templates/window_stream.html |

Marks: `counted` from the graph; `RTL` from the simulation of the existing whole-window data path; `measured` on
the public test set with the existing weights; `model` = first-order uW on the placeholder constants of
configs/memcim.json. No process data enters.
