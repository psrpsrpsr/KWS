"""Scenario: one algorithm in one execution mode on one hardware under one mapping, in the one form that every
view and every analysis reads. A new network, hardware or mapping becomes a new scenario through an adapter; the
viewer (scripts/scenario_view.py) and the analyses below do not change.

The atom is the pseudocode line. A hardware is described by its `units` (the boxes of a block diagram) and by
`blocks` of pseudocode; every line names the unit that executes it, the cost category it belongs to and, when it
moves data, the units it moves data between. An execution is a list of `steps`; a step runs one block for one
network node and says, per line, how often the line ran and how many cycles it took. Cycles by unit, by category
and by node are sums over lines, so the pseudocode, the block diagram and the time axis show the same numbers.

    scenario = dict(
      schema, id, hardware (the family the units and blocks belong to), per ("frame" | "window": what one pass
      over the steps computes), frames (input frames one pass consumes), frame_ms, evidence (EVIDENCE), params,
      timing ("serial" | "stages": how the lines of a step add up to its time, see below),
      units    [dict(id, name, kind (KINDS), col, row)]            col, row: place in the block diagram
      blocks   {block: [dict(id, text, indent, unit, cat, src, dst, charged, note, stage, port)]}
      roofs    {roof: dict(peak (MAC per cycle), bw (bytes per cycle of one port of the activation memory, or
                None), ports (1 | 2: a read and a write share the port, or have one each))}
      nodes    [dict(name, kind)]                                   in execution order
      steps    [dict(node, block, roof, label, macs, outputs, lines {line id: [n, cyc, busy, bytes]})])

    n      times the line ran (memory requests, beats, elements: what the line counts)
    cyc    cycles charged to the line; a step takes the sum of its lines' cyc
    busy   cycles the line's unit works for it; busy > cyc where work overlaps with another line's
    bytes  bytes the line moves; for a line with a `port` the bytes that pass the memory port, whole words

A line with charged = False is work the hardware does (or would have to do) that the cycle count of the scenario
does not include: it always has cyc = 0, and the views mark it.

Timing. A line may name a `stage` of the datapath (read, compute, ...). `step_time` gives the time of a step from
the busy cycles of its charged lines: with timing "serial" their sum; with timing "stages" the lines without a
stage add up and, of the stages, only the longest counts (a pipeline whose stages overlap). `check` requires
step_time to equal the sum of cyc, so the cycles a scenario charges and the rule it states cannot drift apart; the
same rule answers what the pass would take if one unit were faster (`retime`, `amdahl`).

Adapters: `from_frame` (the frame machine of framemachine.py on a PE datapath under an assumed build),
`from_probe` (per-descriptor cycle attribution of an NPU simulation, cycleprobe.py; as measured, or rescheduled
to one column per call by the rule of execplane.streamed), `from_layers` (the mapping programs of any list of
mapping.Conv on a macro of the family, compute plane only). No weight or activation value enters a scenario.
"""
import math

from . import mapping as mp
from .utils import ceil_div

SCHEMA = 1
KINDS = ("memory", "register", "compute", "logic", "control")
EVIDENCE = ("measured", "counted", "model", "assumed")
PER = ("frame", "window")


class ScenarioError(ValueError):
    pass


TIMING = ("serial", "stages")
PORTS = (None, "r", "w")


def _line(id, text, unit, cat, indent=0, src=None, dst=None, charged=True, note="", stage=None, port=None, **extra):
    return dict(id=id, text=text, indent=indent, unit=unit, cat=cat, src=src, dst=dst, charged=charged, note=note,
                stage=stage, port=port, **extra)


def _unit(id, name, kind, col, row):
    return dict(id=id, name=name, kind=kind, col=col, row=row)


# ---------------------------------------------------------------- checks and analyses

def check(sc):
    """Raise ScenarioError unless the scenario is well formed: ids unique and resolvable, counts not negative,
    busy >= cyc, uncharged lines without cycles, and every step as long as the timing rule makes it. Returns the
    scenario."""
    def need(ok, text):
        if not ok:
            raise ScenarioError(f"{sc.get('id', '?')}: {text}")

    need(sc.get("schema") == SCHEMA, f"schema {sc.get('schema')!r}")
    need(sc["per"] in PER and sc["evidence"] in EVIDENCE, "per / evidence")
    need(sc.get("timing") in TIMING, f"timing {sc.get('timing')!r}")
    need(all(r.get("ports", 1) in (1, 2) for r in sc["roofs"].values()), "roof ports")
    need(sc["frames"] >= 1 and sc["frame_ms"] > 0, "frames / frame_ms")
    units = [u["id"] for u in sc["units"]]
    need(len(set(units)) == len(units), "unit ids repeat")
    need(all(u["kind"] in KINDS for u in sc["units"]), "unit kind")
    need(len({(u["col"], u["row"]) for u in sc["units"]}) == len(units), "two units in one place")
    lines = {}
    for block, rows in sc["blocks"].items():
        ids = [r["id"] for r in rows]
        need(len(set(ids)) == len(ids), f"block {block}: line ids repeat")
        for r in rows:
            need(r["unit"] in units, f"line {r['id']}: unit {r['unit']!r}")
            need(all(r[k] is None or r[k] in units for k in ("src", "dst")), f"line {r['id']}: src / dst")
            need((r["src"] is None) == (r["dst"] is None), f"line {r['id']}: src without dst")
            need(r.get("port") in PORTS, f"line {r['id']}: port {r.get('port')!r}")
        lines[block] = {r["id"]: r for r in rows}
    names = [n["name"] for n in sc["nodes"]]
    need(len(set(names)) == len(names), "node names repeat")
    for i, s in enumerate(sc["steps"]):
        need(s["node"] in names, f"step {i}: node {s['node']!r}")
        need(s["block"] in lines, f"step {i}: block {s['block']!r}")
        need(s["roof"] in sc["roofs"], f"step {i}: roof {s['roof']!r}")
        need(s["macs"] >= 0 and s["outputs"] >= 0, f"step {i}: macs / outputs")
        for k, (n, cyc, busy, nbytes) in s["lines"].items():
            need(k in lines[s["block"]], f"step {i}: line {k!r} is not in block {s['block']}")
            need(min(n, cyc, busy, nbytes) >= 0, f"step {i}: line {k} has a negative count")
            need(busy >= cyc, f"step {i}: line {k} busy {busy} < cyc {cyc}")
            need(lines[s["block"]][k]["charged"] or cyc == 0, f"step {i}: uncharged line {k} has cycles")
        took, rule = step_cycles(s), step_time(sc, s)
        need(abs(took - rule) <= 1e-9 * max(1, took), f"step {i}: charged {took}, the timing rule gives {rule}")
    return sc


def step_cycles(step):
    return sum(v[1] for v in step["lines"].values())


def _lines(sc):
    return {(b, r["id"]): r for b, rows in sc["blocks"].items() for r in rows}


def _staged(rows, block, lines, scale, staged):
    """Over the charged lines: sum of busy x scale[unit] of the lines without a stage, plus the largest such sum
    of one stage (plus all of them when staged is False)."""
    flat, stages = 0, {}
    for k, v in lines.items():
        r = rows[block, k]
        if not r["charged"]:
            continue
        t = v[2] * scale.get(r["unit"], 1)
        if r.get("stage") is None:
            flat += t
        else:
            stages[r["stage"]] = stages.get(r["stage"], 0) + t
    return flat + (max(stages.values(), default=0) if staged else sum(stages.values()))


def step_time(sc, step, scale=None, rows=None):
    """Cycles of one step by the scenario's timing rule, from the busy cycles of its charged lines; scale: {unit:
    factor on the busy cycles of that unit} (0.5 = twice as fast, 0 = takes no time)."""
    return _staged(rows or _lines(sc), step["block"], step["lines"], scale or {}, sc["timing"] == "stages")


def retime(sc, scale=None):
    """Cycles of one pass by the timing rule with the busy cycles of some units scaled."""
    rows = _lines(sc)
    return sum(step_time(sc, s, scale, rows) for s in sc["steps"])


def totals(sc):
    """Sums over the steps: cycles, macs, outputs, bytes, and cycles / busy by unit, by category, by node and by
    (block, line). by_unit: {unit: [cyc, busy]}; by_line: {(block, line): [n, cyc, busy, bytes]}. by_cat lists
    every category a line of the hardware has, also those no step ran."""
    line = _lines(sc)
    out = dict(steps=len(sc["steps"]), cycles=0, macs=0, outputs=0, bytes=0,
               by_unit={u["id"]: [0, 0] for u in sc["units"]}, by_cat={r["cat"]: 0 for r in line.values()},
               by_node={n["name"]: 0 for n in sc["nodes"]},
               by_line={k: [0, 0, 0, 0] for k in line})
    for s in sc["steps"]:
        out["macs"] += s["macs"]
        out["outputs"] += s["outputs"]
        for k, v in s["lines"].items():
            r = line[s["block"], k]
            n, cyc, busy, nbytes = v
            out["cycles"] += cyc
            out["bytes"] += nbytes
            out["by_unit"][r["unit"]][0] += cyc
            out["by_unit"][r["unit"]][1] += busy
            out["by_cat"][r["cat"]] += cyc
            out["by_node"][s["node"]] += cyc
            for j in range(4):
                out["by_line"][s["block"], k][j] += v[j]
    return out


def matrix(sc, by="unit"):
    """Cycles of every node in every unit (by = "unit") or category (by = "cat"): (node names, column ids,
    rows of cycles). The heat map of the scenario."""
    line = _lines(sc)
    cols = [u["id"] for u in sc["units"]] if by == "unit" else list(dict.fromkeys(r["cat"] for r in line.values()))
    at = {c: j for j, c in enumerate(cols)}
    rows = {n["name"]: [0] * len(cols) for n in sc["nodes"]}
    for s in sc["steps"]:
        for k, v in s["lines"].items():
            rows[s["node"]][at[line[s["block"], k][by]]] += v[1]
    return list(rows), cols, list(rows.values())


def bounds(sc):
    """Four cycle counts of one pass, compute <= overlap <= charged <= serial for a well-formed scenario:
      charged   what the scenario charges (sum of cyc)
      serial    if no two lines overlapped (sum of busy, also of the lines that are not charged)
      overlap   if the stages of every step overlapped completely, as in a pipeline: a step takes its lines
                without a stage plus its longest stage (busy of the charged lines; the lines that are not charged
                overlap already). Steps still follow each other, and no unit gets faster. Equal to charged for a
                scenario whose timing is "stages"
      compute   the cycles of the lines of category `compute` alone (busy): everything else free"""
    line = _lines(sc)
    charged = serial = overlap = compute = 0
    for s in sc["steps"]:
        for k, (_, cyc, busy, _) in s["lines"].items():
            charged += cyc
            serial += busy
            compute += busy if line[s["block"], k]["cat"] == "compute" else 0
        overlap += _staged(line, s["block"], s["lines"], {}, True)
    return dict(charged=charged, serial=serial, overlap=overlap, compute=compute)


def amdahl(sc):
    """Per unit, what making that unit alone faster can give: [dict(unit, cycles (charged), busy, share, limit)],
    limit = T / retime(unit takes no time), None when nothing else takes time. With timing "serial" this is
    T / (T - c); with timing "stages" a unit whose stage is not the longest of a step gives nothing there, and a
    unit whose stage is the longest gives only down to the next longest. On a measured hardware the limit is an
    upper bound: it assumes the cycles of the unit's lines can go away without the rest changing."""
    t = totals(sc)
    total = t["cycles"]
    out = []
    for u in sc["units"]:
        c, busy = t["by_unit"][u["id"]]
        rest = retime(sc, {u["id"]: 0})
        out.append(dict(unit=u["id"], cycles=c, busy=busy, share=c / total if total else 0.0,
                        limit=None if rest <= 0 else total / rest))
    return out


def speedup(sc, unit, k):
    """Speed-up of the pass when one unit becomes k times faster, by the scenario's timing rule."""
    return retime(sc) / retime(sc, {unit: 1 / k})


def roofline(sc):
    """One point per node that does MAC: dict(node, roof, macs, cycles, read, write (bytes through the lines with
    port "r" / "w"), bytes (what the port has to carry: read + write when they share one port, the larger of the
    two when each has its own), intensity (MAC per such byte), rate (MAC per cycle), ceiling (min(peak, bw x
    intensity); peak alone when the roof has no memory model or the node moves no byte))."""
    line = _lines(sc)
    acc = {}
    for s in sc["steps"]:
        a = acc.setdefault(s["node"], dict(node=s["node"], roof=s["roof"], macs=0, cycles=0, read=0, write=0))
        a["macs"] += s["macs"]
        for k, (_, cyc, _, nbytes) in s["lines"].items():
            a["cycles"] += cyc
            port = line[s["block"], k].get("port")
            if port:
                a["read" if port == "r" else "write"] += nbytes
    out = []
    for a in acc.values():
        if a["macs"] <= 0 or a["cycles"] <= 0:
            continue
        roof = sc["roofs"][a["roof"]]
        nbytes = max(a["read"], a["write"]) if roof.get("ports", 1) == 2 else a["read"] + a["write"]
        x = a["macs"] / nbytes if nbytes else None
        top = roof["peak"] if roof["bw"] is None or x is None else min(roof["peak"], roof["bw"] * x)
        out.append(dict(a, bytes=nbytes, intensity=x, rate=a["macs"] / a["cycles"], ceiling=top))
    return out


def rate_hz(sc, interval_ms):
    """Cycles per second for one decision every `interval_ms`: the lowest clock. A `window` scenario computes the
    whole window once per decision; a `frame` scenario runs its pass every frame, whatever the interval."""
    return totals(sc)["cycles"] / ((interval_ms if sc["per"] == "window" else sc["frame_ms"]) * 1e-3)


def clock_hz(sc, interval):
    """rate_hz with the decision interval in frames of the scenario."""
    return rate_hz(sc, interval * sc["frame_ms"])


def compare(a, b):
    """Two scenarios side by side: dict(nodes [(name, cycles in a or None, cycles in b or None)] in the order of a
    then the nodes only b has, cats [(category, a, b)], None where the hardware has no line of that category)."""
    ta, tb = totals(a), totals(b)
    names = list(ta["by_node"]) + [k for k in tb["by_node"] if k not in ta["by_node"]]
    cats = list(ta["by_cat"]) + [k for k in tb["by_cat"] if k not in ta["by_cat"]]
    return dict(nodes=[(k, ta["by_node"].get(k), tb["by_node"].get(k)) for k in names],
                cats=[(k, ta["by_cat"].get(k), tb["by_cat"].get(k)) for k in cats])


# ---------------------------------------------------------------- hardware: a PE datapath under an assumed build

PE_UNITS = [
    _unit("seq", "sequencer", "control", 0, 0), _unit("wst", "weight store", "memory", 2, 0),
    _unit("par", "parameter store", "memory", 4, 0),
    _unit("amem", "activation memory", "memory", 0, 1), _unit("lane", "lane registers", "register", 1, 1),
    _unit("pe", "PE", "compute", 2, 1), _unit("acc", "accumulators", "register", 3, 1),
    _unit("rq", "requant units", "logic", 4, 1), _unit("lut", "LUT", "memory", 2, 2),
]
PE_BLOCKS = {
    "pe": [
        _line("visit", "for visit in node.row_visits:", "seq", "control"),
        _line("wload", "W[N][M] <- weight_store[visit.row]", "wst", "weights", 1, "wst", "pe"),
        _line("read", "for beat in visit.beats:  lanes[0:N] <- act_mem[beat.addr]", "amem", "read", 1, "amem", "lane",
              stage="read", port="r"),
        _line("reload", "RELOAD  (first beat of an epoch)", "pe", "compute", 2, stage="compute"),
        _line("reuse", "sums[0:M] <- sum_n lanes[n] * W[n][0:M]   (REUSE)", "pe", "compute", 2, "lane", "pe",
              stage="compute"),
        _line("psum", "acc[y] <- acc[y] + sums[m]", "acc", "psum", 2, "pe", "acc", charged=False),
        _line("param", "for y in visit.finished:  bias, mult, shift <- params[y]", "par", "param", 1, "par",
              "rq", charged=False),
        _line("requant", "q <- sat8((((acc[y] + bias) * mult) >> shift) + offset)", "rq", "requant", 2, "acc", "rq",
              stage="requant"),
        _line("write", "act_mem[y.addr] <- q", "amem", "write", 2, "rq", "amem", stage="write", port="w"),
    ],
    "pool": [
        _line("ctl", "node: average over frequency", "seq", "control"),
        _line("read", "x[c][0:F] <- act_mem[...]", "amem", "read", 1, "amem", "rq", stage="read", port="r"),
        _line("requant", "q[c] <- requant(sum_f x[c][f])", "rq", "requant", 1, stage="requant"),
        _line("write", "act_mem[...] <- q[c]", "amem", "write", 1, "rq", "amem", stage="write", port="w"),
    ],
    "add": [
        _line("ctl", "node: residual add", "seq", "control"),
        _line("read", "a[c][f], b[c][f or 0] <- act_mem[...]", "amem", "read", 1, "amem", "rq", stage="read",
              port="r"),
        _line("requant", "q <- sat8(((a * mult_a + b * mult_b) >> shift) + offset)", "rq", "requant", 1,
              stage="requant"),
        _line("write", "act_mem[...] <- q", "amem", "write", 1, "rq", "amem", stage="write", port="w"),
    ],
    "lut": [
        _line("ctl", "node: activation function", "seq", "control"),
        _line("read", "x <- act_mem[...]", "amem", "read", 1, "amem", "lut", stage="read", port="r"),
        _line("requant", "q <- LUT[x]", "lut", "requant", 1, stage="requant"),
        _line("write", "act_mem[...] <- q", "amem", "write", 1, "lut", "amem", stage="write", port="w"),
    ],
    "wsum": [
        _line("ctl", "node: average over the window (running sum)", "seq", "control"),
        _line("read", "new, old <- act_mem[newest frame], act_mem[oldest frame]", "amem", "read", 1, "amem", "rq",
              stage="read", port="r"),
        _line("requant", "s[c] <- s[c] + new[c] - old[c];  q[c] <- requant(s[c])", "rq", "requant", 1,
              stage="requant"),
        _line("write", "act_mem[...] <- q[c]", "amem", "write", 1, "rq", "amem", stage="write", port="w"),
    ],
}


def from_frame(sid, steps, geo, build, frame_ms, kinds, params=None):
    """A program of framemachine.program under a build of framemachine.cost. steps: the program; kinds: {node:
    kind} for the node list. `cyc` is what cost charges under the build; `busy` what it charges when the four
    stages follow each other (they are equal for a build that is not pipelined). The partial-sum adds and the
    parameter fetches of the outputs are in the pseudocode with their counts and no cycles: cost does not charge
    them. The bytes of the read and write lines are the words the memory port carries times the word size (a word
    that is partly used takes the port for a cycle all the same). A pipelined build lets the read of a step
    overlap its write, so its activation memory serves a read and a write in the same cycle: timing "stages",
    params amem_ports = 2, and a roof of one word per cycle on each of two ports."""
    from . import framemachine as fm
    word = geo.N if build["word"] == "N" else int(build["word"])
    units = geo.M if build["units"] == "M" else int(build["units"])
    ports = 2 if build["pipelined"] else 1
    charged = fm.cost(steps, geo, build)
    serial = fm.cost(steps, geo, dict(build, pipelined=False))
    key = f"{build['layout']}{word}"
    out, nodes = [], {}
    for s, c, b in zip(steps, charged, serial):
        nodes.setdefault(s["node"], dict(name=s["node"], kind=kinds.get(s["node"], s["op"])))
        if s["op"] == "pe":
            beats, trig = s["beats"], s["triggers"]
            # compute = triggers + beats: both lines are kept or dropped together by a pipelined build
            keep = 1 if c["compute"] else 0
            lines = dict(visit=[1, c["control"], b["control"], 0],
                         wload=[s["cells"] if b["weights"] else 0, c["weights"], b["weights"], 0],
                         read=[s["words"][key], c["read"], b["read"], s["words"][key] * word],
                         reload=[trig, trig * keep, trig, 0], reuse=[beats, beats * keep, beats, 0],
                         psum=[s["psum_adds"], 0, 0, 0], param=[s["outputs"], 0, 0, 0],
                         requant=[s["outputs"], c["requant"], b["requant"], 0],
                         write=[ceil_div(s["outputs"], word), c["write"], b["write"],
                                ceil_div(s["outputs"], word) * word])
            label = f"row {s['row']}" + (" (recomputed)" if s["again"] else "")
            macs = s["macs"]
        else:
            lines = dict(ctl=[1, c["control"], b["control"], 0],
                         read=[ceil_div(s["in_bytes"], word), c["read"], b["read"],
                               ceil_div(s["in_bytes"], word) * word],
                         requant=[max(s["requants"], s["lookups"]), c["requant"], b["requant"], 0],
                         write=[ceil_div(s["outputs"], word), c["write"], b["write"],
                                ceil_div(s["outputs"], word) * word])
            label, macs = s["op"], 0
        out.append(dict(node=s["node"], block=s["op"], roof="pe", label=label, macs=macs, outputs=s["outputs"],
                        lines=lines))
    return check(dict(
        schema=SCHEMA, id=sid, hardware="pe_datapath", per="frame", frames=1, frame_ms=frame_ms, evidence="assumed",
        timing="stages" if build["pipelined"] else "serial",
        params=dict(params or {}, N=geo.N, M=geo.M, word=word, requant_units=units, pipelined=bool(build["pipelined"]),
                    amem_ports=ports, row_load=build["row_load"], layout=build["layout"]),
        units=PE_UNITS, blocks=PE_BLOCKS, roofs={"pe": dict(peak=geo.N * geo.M, bw=word, ports=ports)},
        nodes=list(nodes.values()), steps=out))


# ---------------------------------------------------------------- hardware: an NPU seen through the cycle probe

NC_UNITS = [
    _unit("ctl", "descriptor control", "control", 0, 0), _unit("wmem", "weight memory", "memory", 2, 0),
    _unit("hs", "engine / post-op handshake", "control", 3, 0), _unit("pmem", "parameter memory", "memory", 4, 0),
    _unit("amem", "activation memory", "memory", 0, 1), _unit("dagen", "dense engine: address", "logic", 1, 1),
    _unit("xreg", "lane register", "register", 2, 1), _unit("macro", "CIM macro", "compute", 3, 1),
    _unit("post", "post-op", "logic", 4, 1),
    _unit("nagen", "NFU: address", "logic", 1, 2), _unit("nacc", "NFU: multiply-accumulate", "compute", 3, 2),
    _unit("lutm", "LUT memory", "memory", 4, 2),
]
_IDLE = ("none.IDLE",)
# Lines of the post-op: it works beside the engine. Its cycles are not charged to the descriptor a second time;
# the cycles the engine waits for it are the engine's `emit` and `hand` lines.
_HAND = _line("hand", "engine in an emit state, post-op not working on a packet", "hs", "emit", 1, stage="hand")
_POST = [
    _line("p_work", "post-op, beside the engine:  for each output byte:", "post", "post", 0, charged=False,
          busy="overlap", count="out_bytes"),
    _line("p_param", "bias, mult, shift <- param_mem[...]", "pmem", "post", 1, "pmem", "post", charged=False,
          count="p_req"),
    _line("p_lut", "q <- lut_mem[q]   (fused activation)", "lutm", "post", 1, "lutm", "post", charged=False,
          count="lut_req"),
    _line("p_write", "act_mem[...] <- 4 bytes packed in a word", "amem", "post", 1, "post", "amem", charged=False,
          count="wr_req", nbytes="wr_bytes"),
]
NC_BLOCKS = {
    "dense": [
        _line("ctl", "decode and validate the descriptor;  complete", "ctl", "control",
              states=("dense.VALIDATE", "dense.GROUP_SETUP", "dense.COMPLETE") + _IDLE),
        _line("wfetch", "for group in weight_groups:  w <- weight_mem[...]", "wmem", "weights", 0,
              "wmem", "macro", states=("dense.WEIGHT_REQ", "dense.WEIGHT_RSP"), count="w_req"),
        _line("wprog", "macro.global_write(row word)", "macro", "weights", 1,
              states=("dense.PROG_READY", "dense.PROG_PULSE", "dense.PROG_DONE"), count="gwrite"),
        _line("clear", "for each output position:  clear the lane register", "xreg", "address", 1, stage="address",
              states=("dense.X_CLEAR",)),
        _line("next", "for tap in kernel x cin:  addr <- next tap", "dagen", "address", 2, stage="address",
              states=("dense.X_NEXT",)),
        _line("read", "lane[tap] <- act_mem[addr]   (1 byte per request)", "amem", "read", 3, "amem", "xreg",
              stage="read", port="r", states=("dense.X_REQ", "dense.X_RSP"), count="rd_req", nbytes="rd_bytes"),
        _line("compute", "sums[0:M] <- macro(row 0, lanes)   (RELOAD + 1 beat)", "macro", "compute", 2, "xreg",
              "macro", stage="compute", states=("dense.COMPUTE_READY", "dense.COMPUTE_RESULT"), count="cim_en"),
        _line("emit", "hand sums[0:M] to the post-op;  wait while it works", "post", "emit", 2, "macro",
              "post", stage="post", states=("dense.EMIT_LO", "dense.EMIT_HI"), count="acc_valid", rest="hand"),
        dict(_HAND, indent=2),
    ] + _POST,
    "nfu_dw": [
        _line("ctl", "decode and validate the descriptor;  complete", "ctl", "control",
              states=("nfu.CMD_GEOMETRY", "nfu.CMD_COUNTS", "nfu.VALIDATE", "nfu.COMPLETE") + _IDLE),
        _line("wfetch", "w_word <- weight_mem[...]   (128-bit word)", "wmem", "weights", 0,
              states=("nfu.WEIGHT_REQ", "nfu.WEIGHT_RSP"), count="w_req"),
        _line("elem", "for each output word (4 bytes):  coordinates, base address", "nagen", "address", 0,
              stage="address", states=("nfu.ELEMENT_BEGIN", "nfu.ADDR_COORD", "nfu.ADDR_PRODUCT")),
        _line("tap", "for tap in kernel:  addr <- base + tap offset", "nagen", "address", 1, stage="address",
              states=("nfu.DW_NEXT", "nfu.ADDR_SUM")),
        _line("read", "x[0:4] <- act_mem[addr]   (4-byte word per request)", "amem", "read", 2, "amem", "nacc",
              stage="read", port="r", states=("nfu.DW_REQ", "nfu.DW_RSP"), count="rd_req", nbytes="rd_bytes"),
        _line("wsel", "w[0:4] <- the weights of this tap", "wmem", "weights", 2, "wmem", "nacc", stage="wsel",
              states=("nfu.DW_WEIGHT_RSP", "nfu.DW_WEIGHT_NEXT_RSP")),
        _line("acc", "acc[0:4] <- acc[0:4] + x[0:4] * w[0:4]   (one word per cycle)", "nacc", "compute", 2,
              stage="compute", states=("nfu.ACC_COMMIT",)),
        _line("emit", "hand acc[0:4] to the post-op;  wait while it works", "post", "emit", 1, "nacc", "post",
              stage="post", states=("nfu.EMIT",), rest="hand"),
        _HAND,
    ] + _POST,
    "nfu_reduce": [
        _line("ctl", "decode and validate the descriptor;  complete", "ctl", "control",
              states=("nfu.CMD_GEOMETRY", "nfu.CMD_COUNTS", "nfu.VALIDATE", "nfu.COMPLETE") + _IDLE),
        _line("elem", "for each output word (4 bytes):  coordinates, base address", "nagen", "address", 0,
              stage="address", states=("nfu.ELEMENT_BEGIN", "nfu.ADDR_COORD", "nfu.ADDR_PRODUCT", "nfu.ADDR_SUM")),
        _line("read", "for each averaged input:  x[0:4] <- act_mem[addr]   (4-byte word)",
              "amem", "read", 1, "amem", "nacc", stage="read", port="r", states=("nfu.REDUCE_REQ", "nfu.REDUCE_RSP"),
              count="rd_req", nbytes="rd_bytes"),
        _line("acc", "acc[0:4] <- acc[0:4] + x[0:4]", "nacc", "compute", 2, stage="compute",
              states=("nfu.ACC_COMMIT",)),
        _line("emit", "hand acc[0:4] to the post-op;  wait while it works", "post", "emit", 1, "nacc", "post",
              stage="post", states=("nfu.EMIT",), rest="hand"),
        _HAND,
    ] + _POST,
    "nfu_add": [
        _line("ctl", "decode and validate the descriptor;  complete", "ctl", "control",
              states=("nfu.CMD_GEOMETRY", "nfu.CMD_COUNTS", "nfu.VALIDATE", "nfu.COMPLETE") + _IDLE),
        _line("elem", "for each output word (4 bytes):  coordinates, base address", "nagen", "address", 0,
              stage="address", states=("nfu.ELEMENT_BEGIN", "nfu.ADDR_COORD", "nfu.ADDR_PRODUCT", "nfu.ADDR_SUM")),
        _line("read", "a[0:4], b[0:4] <- act_mem[addr_a], act_mem[addr_b]   (4-byte words)", "amem", "read", 1,
              "amem", "post", stage="read", port="r", states=("nfu.RESADD_REQ", "nfu.RESADD_RSP"), count="rd_req",
              nbytes="rd_bytes"),
        _line("emit", "hand a, b to the post-op;  wait while it works", "post", "emit", 1, stage="post",
              states=("nfu.EMIT",), rest="hand"),
        _HAND,
    ] + _POST,
}
NC_BLOCK_OF = {"CONV2D": "dense", "PWCONV": "dense", "FC": "dense", "DWCONV": "nfu_dw", "AVGPOOL_H": "nfu_reduce",
               "GAP_W": "nfu_reduce", "RESADD": "nfu_add"}
_NC_PER_CALL = ("control",)          # categories that do not grow with the columns a descriptor computes


def from_probe(sid, rows, macro, frame_ms, per_frame=None, dense_engine="CIM", params=None):
    """Descriptor rows of the cycle probe (the `descriptors` of scripts/ncp_probe.py: kind, engine, node, width,
    by_state, the event counts, postop_busy, overlap, macs, out_bytes) as one step per descriptor.
    macro: (N, M) of the macro behind the dense engine, for the roofs.
    per_frame None: the window as measured (evidence measured). per_frame = the descriptors that run once per
    frame: the same data path rescheduled to one column per call by the rule of execplane.streamed (evidence
    model): of a per-frame descriptor the cycles of category control, and of category weights on the dense
    engine, are paid in full and every other count is divided by the columns the descriptor computed; the other
    descriptors are unchanged. A state that no line lists raises ScenarioError.
    The cycles of the emit states are split by what the post-op does in them: it works on a packet in postop_busy
    - overlap of them (line `emit`, unit post) and in the others it does not (line `hand`), so the busy cycles of
    the unit post add up to the measured postop_busy.
    Roofs, from the counts of the rows: the dense engine does at most N x M MAC per macro compute and a compute
    takes compute cycles / computes; the NFU's accumulate stage takes the bytes of one read per cycle of it; the
    port delivers read bytes / read cycles. Only the engine's reads go through the roofline: the post-op writes
    beside the engine."""
    window = per_frame is None
    steps, nodes = [], {}
    for r in rows:
        block = NC_BLOCK_OF.get(r["kind"])
        if block is None:
            raise ScenarioError(f"{sid}: descriptor {r['desc']} has kind {r['kind']!r}")
        split = not window and r["desc"] in per_frame
        width = r["width"] if split else 1
        if width < 1:
            raise ScenarioError(f"{sid}: descriptor {r['desc']}: width {width}")
        full = _NC_PER_CALL + (("weights",) if r["engine"] == dense_engine else ())
        left = dict(r["by_state"])
        lines, spill = {}, {}
        for ln in NC_BLOCKS[block]:
            div = 1 if ln["cat"] in full else width
            cyc = sum(left.pop(k, 0) for k in ln.get("states", ())) + spill.pop(ln["id"], 0)
            if ln.get("rest"):
                mine = r["postop_busy"] - r["overlap"]
                if not 0 <= mine <= cyc:
                    raise ScenarioError(f"{sid}: descriptor {r['desc']}: the post-op works {mine} cycles while "
                                        f"the engine waits, the emit states have {cyc}")
                spill[ln["rest"]], cyc = cyc - mine, mine
            cyc /= div
            n = r[ln["count"]] / div if ln.get("count") else cyc
            busy = r[ln["busy"]] / width if ln.get("busy") else cyc
            nbytes = r[ln["nbytes"]] / div if ln.get("nbytes") else 0
            if not ln["charged"]:
                n, nbytes = n * div / width, nbytes * div / width       # the post-op follows the outputs
            lines[ln["id"]] = [n, cyc, busy, nbytes]
        if left:
            raise ScenarioError(f"{sid}: descriptor {r['desc']} ({r['kind']}): states without a line: {sorted(left)}")
        if window:
            lines = {k: [int(x) for x in v] for k, v in lines.items()}
        nodes.setdefault(r["node"], dict(name=r["node"], kind=r["kind"]))
        steps.append(dict(node=r["node"], block=block, roof="dense" if r["engine"] == dense_engine else "nfu",
                          label=f"descriptor {r['desc']} {r['kind']}", macs=r["macs"] / width if split else r["macs"],
                          outputs=r["out_bytes"] / width if split else r["out_bytes"], lines=lines))
    n, m = macro

    def over(roof, top, bottom):          # a ratio of two line counts over the steps of a roof that do MAC
        mine = [s["lines"] for s in steps if s["roof"] == roof and s["macs"] > 0]
        a, b = sum(v[top[0]][top[1]] for v in mine), sum(v[bottom[0]][bottom[1]] for v in mine)
        return a / b if b else None

    per_compute = over("dense", ("compute", 1), ("compute", 0))
    word = over("nfu", ("read", 3), ("acc", 1))
    roofs = {"dense": dict(peak=n * m / per_compute if per_compute else None,
                           bw=over("dense", ("read", 3), ("read", 1)), ports=1),
             "nfu": dict(peak=word, bw=over("nfu", ("read", 3), ("read", 1)), ports=1)}
    return check(dict(
        schema=SCHEMA, id=sid, hardware="nc_npu", per="window" if window else "frame",
        frames=max(r["width"] for r in rows) if window else 1, frame_ms=frame_ms,
        evidence="measured" if window else "model", timing="serial", params=dict(params or {}, N=n, M=m),
        units=NC_UNITS, blocks=NC_BLOCKS, roofs={k: v for k, v in roofs.items() if any(s["roof"] == k for s in steps)},
        nodes=list(nodes.values()), steps=steps))


# ---------------------------------------------------------------- hardware: a macro of the family, compute plane

MACRO_UNITS = [
    _unit("seq", "sequencer", "control", 0, 0), _unit("src", "input source", "memory", 0, 1),
    _unit("lane", "lanes (xin)", "register", 1, 1), _unit("macro", "CIM macro", "compute", 2, 1),
    _unit("acc", "accumulators", "register", 3, 1),
]
MACRO_BLOCKS = {
    "layer": [
        _line("visit", "for visit in layer.row_visits:", "seq", "control", charged=False),
        _line("reload", "RELOAD: operation registers <- weight row   (once per epoch)", "macro", "compute", 1),
        _line("drive", "for beat in visit.beats:  xin[0:N] <- inputs of this beat", "lane", "read", 1, "src", "lane",
              charged=False),
        _line("reuse", "sums[0:M] <- sum_n xin[n] * W[n][0:M]   (REUSE)", "macro", "compute", 2, "lane", "macro"),
        _line("psum", "acc[y] <- acc[y] + sums[m]", "acc", "psum", 2, "macro", "acc", charged=False),
    ],
}


def from_layers(sid, convs, geo, frame_ms, window_frames, dw="packed", objective="beats", params=None):
    """The mapping programs of a list of mapping.Conv on a macro of geometry `geo`, one step per layer, the whole
    window per pass. Only the macro's own beats are charged (RELOAD and REUSE): how the inputs reach the lanes,
    what happens to the sums and the writing of rows are outside this scenario. `rows` in params is the number of
    row images the network needs; geo.R of them stay in the macro."""
    steps, nodes, rows = [], [], 0
    for conv in convs:
        plan = mp.map_layer(conv, geo, dw=dw, objective=objective)
        c = mp.count(plan)
        rows += c["rows"]
        kind = "depthwise" if conv.groups > 1 else "pointwise" if conv.kernel == (1, 1) else "conv"
        nodes.append(dict(name=conv.name, kind=kind))
        steps.append(dict(node=conv.name, block="layer", roof="macro", label=f"{c['rows']} rows", macs=c["macs"],
                          outputs=c["outputs"],
                          lines=dict(visit=[c["runs"], 0, 0, 0], reload=[c["triggers"]] * 3 + [0],
                                     drive=[c["reuse_beats"], 0, 0, c["xin_bytes"]],
                                     reuse=[c["reuse_beats"], c["reuse_beats"], c["reuse_beats"], 0],
                                     psum=[c["psum_adds"], 0, 0, 0])))
    return check(dict(
        schema=SCHEMA, id=sid, hardware="macro", per="window", frames=window_frames, frame_ms=frame_ms,
        evidence="counted", timing="serial",
        params=dict(params or {}, N=geo.N, M=geo.M, R=geo.R, rows=rows, dw=dw, objective=objective),
        units=MACRO_UNITS, blocks=MACRO_BLOCKS, roofs={"macro": dict(peak=geo.N * geo.M, bw=None, ports=1)},
        nodes=nodes, steps=steps))


def round_counts(sc, digits=4):
    """The scenario with fractional counts rounded for output (a model that divides by columns has them)."""
    def fix(v):
        return v if isinstance(v, int) else round(v, digits)
    steps = [dict(s, macs=fix(s["macs"]), outputs=fix(s["outputs"]),
                  lines={k: [fix(x) for x in v] for k, v in s["lines"].items()}) for s in sc["steps"]]
    return dict(sc, steps=steps)


def unused_units(sc):
    """Units no executed line names, moves data from or moves data to."""
    line, used = _lines(sc), set()
    for s in sc["steps"]:
        for k, v in s["lines"].items():
            r = line[s["block"], k]
            if max(v) > 0:
                used |= {r["unit"], r["src"], r["dst"]}
    return [u["id"] for u in sc["units"] if u["id"] not in used]


def summary(sc):
    """One row of headline numbers: id, per, timing, cycles, macs, MAC per cycle, the bounds, the unit with most
    cycles and its share, the lowest clock for a decision every frame (Hz)."""
    t, b = totals(sc), bounds(sc)
    top = max(sc["units"], key=lambda u: t["by_unit"][u["id"]][0])["id"] if t["cycles"] else ""
    return dict(id=sc["id"], hardware=sc["hardware"], per=sc["per"], evidence=sc["evidence"], timing=sc["timing"],
                steps=t["steps"],
                cycles=t["cycles"], macs=t["macs"], macs_per_cycle=t["macs"] / t["cycles"] if t["cycles"] else 0.0,
                serial=b["serial"], overlap=b["overlap"], compute=b["compute"], top_unit=top,
                top_share=t["by_unit"][top][0] / t["cycles"] if t["cycles"] else 0.0,
                clock_hz_every_frame=math.ceil(clock_hz(sc, 1)))
