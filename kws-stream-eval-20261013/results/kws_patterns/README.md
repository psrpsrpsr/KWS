# results/kws_patterns

Streaming form of several classic keyword-spotting networks (state by kind, traffic, lag, rates), the data-flow
forms they share priced against a ring-based streaming design (G2), and a few candidates as parametric models.
Generated artifacts only (this README excepted):

    ~/miniforge3/envs/py312/bin/python -B scripts/kws_patterns.py

Inputs: configs/kws_patterns.json, configs/memcim.json (layer tables, placeholder constants), configs/dscnn_*.json,
results/frame_plane, results/full_bill, results/scheme, results/hw_decisions, results/explore; for the area of a
flip-flop configs/state_codec.json, configs/requant_gates.json and results/word_layout; optional:
results/quiet_stats, and results/input_scale (one row of it, for the accuracy of the generated condition).

| file | content |
|---|---|
| kws_patterns.json | every table as data with units and marks (networks, prices, part1, first_order, forms, ...) |
| kws_patterns.md | the same as tables, with summary and limits |
| nodes.csv | one row per network x variant x node: shape, reach, lag, MAC, K, traffic, state, first repeat hop |
| rings.csv | one row per network x variant x ring: tensor, reader, kind, frames, bytes |
| patterns.csv | one row per network x form |
| quiet_sweep.csv | 3a: power and saving over q and the mean length of a quiet episode, with the break-even q |
| delta_nodes.csv | 3b: per node, slope and offset of the saving in p, break-even p (and with one more read) |
| quiet_profile.csv | 3a: per network, the share of the uW of G2 no longer spent after n identical input frames |
| quiet_measured.csv | 3a measured (only when carried): per condition, input, setting, price set, structure, level |
| kws_patterns.html | the page (opens offline): this result embedded in scripts/templates/kws_patterns.html |

`touched_share` is taken of the bytes held in the rings: the bytes of the frames that are read or written at least once in a hop in which every ring runs; the rest is `cold_bytes` (touched + cold = held). `traffic_over_held` is the bytes read plus the bytes written per mean hop over the bytes held: a byte that is read and written counts twice, a ring behind a stride counts less, so it can exceed 1 and is not the complement of the cold share.

Stopping on a quiet input (3a).  The condition is a count: n equal input frames, n >= the node's or the ring's
structural count.  Only the input frame of the network is compared with the frame before (one read of the input
ring at pointer - 1 per hop); n counts the comparisons that succeeded in a row, is 0 on the first frame of a run
and saturates at the largest threshold, which gives the bits of the counter.  A node is skipped when n has
reached its count, the write into a ring stops when n has reached the ring's count, and a running sum stops at
its own count (its window ring settled), not when its producer stops.  A node with a stride in time takes its
phase from the hop counter, which runs through a quiet stretch; the saturating n cannot serve as phase.  `All
rings uniform` describes the state that is reached, it is not the test.  Four structures are priced
(`quiet.structures`): `stop_by_count` (the base of `quiet`, `quiet_sweep`, `quiet_profile` and the page; plain
rings: a skipped node's ring is fed by reading the frame before and writing it again until the ring is settled,
and that read is charged), `stop_by_count_gap` (form F8d, the dedicated ring: a ring that does not store repeated
frames, reference model src/kwsnpu/gapring.py, in the gap form (its own write pointer, k and f) or the mask form
(its own write pointer and frames - 1 boundary bits) per ring, instead of that read and write; no flags, no copy,
nothing rewritten at the resume; the metadata bits are priced as always-on flip-flops, the address arithmetic of a
read is not priced; `quiet.gap_ring` gives both forms and the rule that chooses, `quiet.gap_rings` the rings per
network and variant by form, `quiet.gap_toy` the synthetic toy of the page, executed by the reference model;
exact by construction and executed against a plain ring in tests/test_gapring.py and tests/test_streamform.py,
not built; origin: `quiet.dedicated_origin`),
`stop_by_count_flagged` (form F8c, not taken: a flag per slot instead of that read and write, one
copy per run and ring; the redirect of a read is address logic and is not priced) and `stop_by_compare` (every
written frame compared with the one before, the form of this result until 2026-10-12; it may stop a little
earlier than the structure says, which the model does not credit).  The counter is priced with `reg_pj_bit` per
bit and hop and leaks as an always-on flip-flop, `flop_pw_bit` = the flip-flop area that scripts/stream_chain.py
takes x `logic_leak_pw_per_um2` of configs/memcim.json.  Partial stopping is exact by construction and was not
executed; the measurement executed the full stop after the settle count and the resume.  quiet_profile.csv holds
the base structure in `share_i`, `share_ii` and the others in columns named after them.  Level ii of the
dedicated ring is the bound per slot (a dead slot keeps `gated_residual` of its retention from the hop it dies);
`share_ii whole bank stop_by_count_gap` and `net_whole_bank_uw` are the same structure with a bank switched off
whole.  The bound leaves out which rings share a bank, the wake-up energy of a bank (not priced in any structure)
and that the break-even is per bank: leakage saved while off against power-down, wake-up and initialisation
(`quiet.level_ii_gap`).  A quiet hop is never free: `quiet.still_costs` says what goes on (consumers that still
compute still read, a running sum updates until its own count, metadata moves, live storage leaks, the input is
still compared).

`quiet_measured`: when results/quiet_stats is absent it says `not measured` and nothing is estimated in its
place.  When it is there the status is `carried`, over a list of conditions of the input (config
`measured.conditions`; now three: `floor`, a lower limit on the features; `gate`, a frame whose samples stay
within +-a is replaced by the frame of silence; `hold`, a band keeps its value while it moves by at most h): per
condition the run-length histogram of equal feature frames is put through the stopping profile of the public
table, with the path and hash of the CSV read.  The positions, the accuracy counts, the measurement's choice of
settings and, for the gate, the share of gated hops are taken from results/quiet_stats/quiet_stats.json at the
paths in `sources`.  The gate's runs are runs of gated hops only; the hops outside them count as position 0.
A setting equal to `off` is the condition switched off (`off_note` says what it still does for the gate).
`shown_roles` are the settings a reader is shown: the measurement's choice, not a choice made here.  The
circuit that conditions the input is not priced (`not_priced`).
Convention: position 0 is the first frame of a run of equal frames and is not a repeat; a frame at position n
arrives when n comparisons with the frame before have succeeded in a row; a node with reach ke and stride s
skips from the frame that completes ke + s equal frames; a run of length L contributes the profile at positions
0 .. L - 1, and when it ends every node computes again.  The net saving charges the overhead of the structure
all the time, at level ii one rewrite of the rings per run that reaches the settle count, and with flagged rings
one copy per run and ring.  A row holds the base structure in `sets` and the others in `other`.  Inputs
marked `attenuated` are a stand-in for a quieter room, `synthetic` is zero samples; the public test set cannot
say how quiet the room of a product is.  Accuracy enters as the change per setting only, on the same clips and
without retraining: `paired_change_pp`, `paired_se_pp` and `z` are the measurement's `diff_points`,
`diff_se_points` and `z`, and `recomputed` holds the same three from its counts (a self-check compares them);
the standard error of one accuracy is not used.
One condition is generated here instead of read (`generated` in the config and in its block; name `noise_gate`,
label `gate` in the candidate keys): the input `noise_only` is a stream of white Gaussian noise of the rms s0 of
a microphone, drawn with `kwsnpu.inputscale.noise(s0, index, count)` in pieces of `chunk_samples` with index 0,
1, ..., joined, as many hops as the config says; a frame of `frame_samples` is gated when every sample lies
within +-a (the limit included), the frames overlap, and a run is a run of gated frames with its first frame at
position 1 as for the measured gate.  It is marked `illustrative`: it is not a recording and holds no speech or
room sound, so it is the case of a room quieter than the microphone, not a rate of use.  A setting is the
limit as a multiple of the rms (`ratio`, the config gives the limit at the stream's s0), a hangover `hang` in
frames and a `fill`.  With a hangover every run of frames within the limit loses its first `hang` frames (they
are passed on unchanged; the frames before the stream starts count as within), so the runs depend on the ratio
and the hangover only; a setting that differs from another in the fill alone shares its runs (`runs_of`) and has
no row of the dedicated ring of its own.  The price of a setting is a list (`prices`), one entry per row of
results/input_scale with the fields of `accuracy.match`, the same hangover and fill and a gate within
`ratio_within` of the ratio times that row's noise rms, each paired against the row of the same noise without a
gate (existing weights): the row, the noise level, how far the median rms of the keyword clips lies above that
noise (`speech_over_noise_db`, from the measurement's `clip_levels`), the counts, the change with its paired
standard error, the measurement's `by_class` when it has one, and `classes`: keyword clips that turned wrong
(and how many of them left the keyword classes) next to clips of the other groups that ended in a keyword
class, which are counts of clips and not rates of a stream.  `generated.reading` reads the settings of the
largest ratio per noise level: the plain gate and the smallest measured loss, each named by its setting.
The setting's own accuracy fields are the
entry at the stream's s0.  A setting with an empty list says `accuracy not measured at this setting` in its
row, in the candidates and in the text; nothing is interpolated and nothing is averaged over noise levels.
A self-check compares the gated share with the share that measurement found on its own noise
(`check`).  The rows also carry the number of runs with their mean, median and longest length.  The saving
read from such a row presupposes that the gate is part of the front end the weights were trained with; the
compare of the samples is not priced.  Without results/input_scale the condition is left out.
`candidates.dedicated` says what the rows of the dedicated ring (F8d) say together, for the sentence where the
page introduces it: the range of its difference to the plain ring on the inputs as recorded, on how many rows the
per-slot bound is positive and on which kinds of input, the range with a bank switched off whole, and `verdict`
(`not taken at this price list` when it loses on every recorded input and with whole banks on every row; else
`open`).  It is derived from the rows of the same table.  `facts.chain_ip_total_uw` is the total the page of the
streaming chain divides by, read from results/stream_chain when that result is there (optional; null without
it); it is shown next to G2 and the bill's total and enters no number of this result.

`candidates`: one entry per row a reader could decide on, for the public table: `saving_uw` at the base price set
(negative = a loss), its smallest and largest value over the price lists of `sensitivity`, `kind`, `built`,
`bound`, `marks`, `note_key` (the key of the page's text).  No share of a total.  F2b is ranked against F2a, the
built design.

Price sets: every uW is at the base set `scheme` (the bank size and the cell of results/scheme, a bit read at the
bank law of the bill) unless a table says `flat` (every bit at the constant of an 8 KB bank, the state in the HD
cell; the base until 2026-10-12).  `sensitivity` holds the public table under the corners of the prices.

Every uW depends on the placeholder constants of configs/memcim.json `assumed`; the networks are not at equal
accuracy.  Code: src/kwsnpu/streamform.py, scripts/kws_patterns.py; tests in tests/test_streamform.py,
tests/test_kws_patterns.py and tests/test_kws_patterns_page.py.
