# Whole-window recomputation against per-frame streaming

BC-ResNet-1 (public table), window 101 frames (literature unverified), hop 10 ms. every uW is a first-order model on the placeholder constants of configs/memcim.json as results/kws_patterns prices them (memory price set `scheme`); no process data.

## 1. One decision

`window`: one evaluation of the whole window. `frame`: one streamed hop without the nodes only a decision needs. `decision`: those nodes. Ratio = window / (frame + decision); `even` = the interval in hops at which one window evaluation equals the streamed hops in between.

| quantity | unit | window | frame | decision | ratio at 1 hop | even (hops) | mark of the window | mark of frame and decision |
|---|---|---|---|---|---|---|---|---|
| mac | MAC | 2,482,156 | 24,572.0 | 384 | 99.5 | 101.0 | counted | counted |
| rtl_read | activation bytes | 1,192,826 | 11,777.5 | 3,296 | 79.1 | 101.0 | RTL | model |
| rtl_written | activation bytes | 418,588 | 4,144.0 | 44 | 99.9 | 101.0 | RTL | model |
| rtl_cycles | cycles | 2,634,409 | 33,796.6 | 3,052 | 71.5 | 77.9 | RTL | model |
| ref_read | activation bytes | 736,120 | 9,280.0 | 3,264 | 58.7 | 79.0 | counted | counted |
| ref_written | activation bytes | 524,032 | 5,188.0 | 44 | 100.2 | 101.0 | counted | counted |

`rtl_*`: the existing whole-window data path in simulation; its streamed frame is a column of the same run (a model, not simulated), not a streaming design. `ref_*`: the reference designs of the graph (the window form reads a tensor once per reader, the stream form once per tap in time, so that read ratio is on the low side).

## 2. Storage

- Window form: 53,328 B = input window 4,040 + peak of live tensors 49,288 (counted, graph order, nothing in place).
- Stream form: 17,888 B = state 14,752 + newest frames 2,456 + scratch 680 (results/access_trace).
- Ratio 2.98 (3.61 against the state alone). The input window alone is 0.23 of the stream form's storage.

## 3. Cycles and clock

- Whole window on the existing data path: 2,634,409 cycles (RTL) = 0.858 s at 3.072 MHz, so at that clock a decision at most every 86 hops; one decision per hop needs 263.4 MHz.
- A streamed frame on the same data path (model: a column of the window run): 36,848.6 cycles, 10,873 of them per call: 71.5 times fewer than the window (101.4 without the per-call part), clock 3.68 MHz.
- The scheme's design: 1,601.6 cycles per hop (model), 5.2% of the 30,720 cycles of a hop at 3.072 MHz.

## 4. Against the decision interval

| interval (hops) | decisions / s | MAC ratio | reach of the stream form (keyword clips) | window clock (MHz) | fits 3.072 MHz | window uW | window uW, input only | stream uW | stream uW, running sum |
|---|---|---|---|---|---|---|---|---|---|
| 1 | 100.00 | 99.46 | 3,988 / 4,072 (97.94%) | 263.44 | no | 43.466 | 43.072 | 0.654 | 0.614 |
| 2 | 50.00 | 50.12 | not measured | 131.72 | no | 21.946 | 21.552 | 0.628 | 0.612 |
| 5 | 20.00 | 20.14 | 3,970 / 4,072 (97.50%) | 52.69 | no | 9.034 | 8.640 | 0.613 | 0.610 |
| 10 | 10.00 | 10.09 | 3,966 / 4,072 (97.40%) | 26.34 | no | 4.731 | 4.336 | 0.608 | 0.610 |
| 20 | 5.00 | 5.05 | 3,956 / 4,072 (97.15%) | 13.17 | no | 2.579 | 2.184 | 0.605 | 0.610 |
| 25 | 4.00 | 4.04 | 3,953 / 4,072 (97.08%) | 10.54 | no | 2.148 | 1.754 | 0.605 | 0.610 |
| 32 | 3.12 | 3.16 | 3,951 / 4,072 (97.03%) | 8.23 | no | 1.772 | 1.377 | 0.604 | 0.610 |
| 50 | 2.00 | 2.02 | 3,920 / 4,072 (96.27%) | 5.27 | no | 1.287 | 0.893 | 0.604 | 0.610 |
| 75 | 1.33 | 1.35 | not measured | 3.51 | no | 1.000 | 0.606 | 0.603 | 0.610 |
| 86 | 1.16 | 1.17 | not measured | 3.06 | yes | 0.927 | 0.533 | 0.603 | 0.610 |
| 101 | 0.99 | 1.00 | not measured | 2.61 | yes | 0.853 | 0.458 | 0.603 | 0.610 |
| 150 | 0.67 | 0.67 | not measured | 1.76 | yes | 0.714 | 0.319 | 0.603 | 0.610 |
| 200 | 0.50 | 0.51 | not measured | 1.32 | yes | 0.642 | 0.248 | 0.603 | 0.610 |
| 300 | 0.33 | 0.34 | not measured | 0.88 | yes | 0.570 | 0.176 | 0.603 | 0.610 |

`window uW`: the input window and the peak of the live tensors retained all the time (53,328 B); `input only`: only the input window (4,040 B) is retained between decisions, switching the rest off and on is not priced. `stream uW`: the nodes cls, pool run once per decision, every other node every hop. The front end (0.498 uW) and the controller (0.0158 uW) run every hop in both forms and are not in these columns.

- At one decision per hop: window 43.47 uW, stream 0.654 uW (the decision nodes are 0.0511 uW of it).
- Both deciding every k hops, the window form is the cheaper one from k = 245 hops (everything retained) or 76 hops (input only); against a stream form that keeps deciding every hop, from 190 or 70 hops. With everything retained there is no such interval once retention costs 1.57 pW per bit or more (the price list has 1).
- G0 (window) reads a tensor once per reader, G2 (stream) once per tap in time: on one convention the window form would read more, so its uW are on the low side. G2 has no running sum: the mean over time reads its whole window at every decision; running_sum_saving_uw is what the running sum of the built design saves at one decision per hop (form F7 of results/kws_patterns), after which only nodes_after_mean follow the decision interval: 0.0398 and 0.0043 uW.
- The reach is that of the stream form (a keyword clip is reached at every phase when its run of correct stream decisions is at least the interval) and is measured up to 50 hops; what the window form reaches at an interval is not measured, section 5 has its two window positions.

## 5. Recognition

4,890 clips, 488,901 stream decisions; isolated clips: 4,716 correct (measured, results/stream stream_eval.json (public test set, existing weights, clips joined in time)).

| window offset (hops) | windows | window re-run correct | stream correct | stream - window | identical logits |
|---|---|---|---|---|---|
| 0 | 4,890 | 4,713 | 4,689 | -24 | 3 |
| 25 | 4,889 | 4,133 | 4,429 | +296 | 7 |

## 6. Cold start

- Window form: 101 input frames and one evaluation, 430.4 nJ. Its first frames read the zero padding of the left edge.
- Stream form, like for like: the first decision that pools a whole window of computed frames is at input frame 158 (lag 58 + window - 1), 159 hops, 771.0 nJ: 1.79 times the window form; one decision per hop from there, the stream form has spent less from decision 2 on (equal at 1.80).
- Stream form, stricter: the first decision that depends on nothing before the start is at input frame 216 (2 x lag + window - 1), 217 hops, 1,052.1 nJ: 2.44 times; less from decision 3 on (equal at 2.46).
- Retention is left out on both sides; how many of the stream decisions before either point are wrong is not measured.

## 7. What the stream form pays for its state

| ring kind | bytes | retention uW | read uW | write uW | reads of a held byte / s | leak ceiling |
|---|---|---|---|---|---|---|
| line | 2,480 | 0.0198 | 0.0131 | 0.0055 | 37.4 | 1.94 |
| delay | 9,040 | 0.0723 | 0.0297 | 0.0356 | 23.2 | 1.90 |
| window | 3,232 | 0.0259 | 0.0453 | 0.0005 | 99.0 | 2.77 |
| all | 14,752 | 0.1180 | 0.0881 | 0.0417 | 42.2 | 2.10 |
| window, running sum | 3,232 | 0.0259 | 0.0005 | 0.0005 | 1.0 | 1.04 |
| all, running sum | 14,752 | 0.1180 | 0.0433 | 0.0417 | 20.7 | 1.72 |

`leak ceiling` = 1 + (read + write) / retention: how many times more a cell of that store may leak per bit and still break even if it removed all of the store's access energy and changed nothing else (model, placeholder prices). The first four rows are G2: the window ring is read whole by the mean over time at every decision, one decision per hop here. The last two are with the running sum the built design has: only the oldest frame of the window ring is read per hop (the sum is a register outside the ring).
- Per bit: a cell that leaks 1 pW more and saves one read (0.0177 pJ) at every delivery spends less above 56.6 deliveries per second.

## Limits

- The uW are first-order counts times placeholder prices: no clock tree, no control, no leakage of the logic, no cost of switching storage off and on. They order the two forms; they are not a power figure.
- The window form's cycles are those of one existing data path; another whole-window design would differ. The per-frame bytes and cycles of that data path are a column of its window run (a model): a start on one column is not simulated.
- Recognition is measured on isolated one-second clips joined in time, with the existing weights.
