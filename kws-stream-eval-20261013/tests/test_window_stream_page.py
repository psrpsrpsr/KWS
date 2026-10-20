"""The page of the comparison of whole-window recomputation with streaming: scripts/templates/window_stream.html
and window_stream_zh.json.

What is checked comes from the page rules (one data slot, offline, no typed result number, every control with its
scope caption, no `//` comment in the script, no unfilled placeholder) and from the result file: what the first
screen, the read-outs and the figures show is recomputed here from results/window_stream/window_stream.json and
looked up in what the page renders.  The page's script is run in node against a small DOM stub (skipped where node
is missing); nothing the page computes is used as an expected value."""
import importlib.util
import json
import math
import re
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
TEMPLATE = (ROOT / "scripts/templates/window_stream.html").read_text(encoding="utf-8")
ZH_TEXT = (ROOT / "scripts/templates/window_stream_zh.json").read_text(encoding="utf-8")
ZH = json.loads(ZH_TEXT)
RESULT = ROOT / "results/window_stream/window_stream.json"
BUILT = ROOT / "results/window_stream/window_stream.html"
SCRIPT = TEMPLATE[TEMPLATE.index("<script>") + len("<script>"):TEMPLATE.rindex("</script>")]
SVG_NS = "'http://www.w3.org/2000/svg'"  # the namespace name of createElementNS, not a request
needs_result = pytest.mark.skipif(not (RESULT.exists() and BUILT.exists()), reason="needs results/window_stream")
needs_node = pytest.mark.skipif(shutil.which("node") is None, reason="needs node to run the page's script")
PAGE_CHECKS = 14            # the checks the page adds to those of the script

# both ends of the decision interval, a middle step of the animation, the toggle, one click on every button
STATES = {
    "default": "",
    "dark": "?theme=dark",
    "k_short": "?k=1&t=3",
    "k_long": "?k=300&t=600&common=1",
    "middle": "?k=25&t=137",
    "clicks": "?click=kNext,kPrev,kPrev,anNext,anNext,anPrev,anPlay,anPlay,pwCommon,theme,theme",
}
STUB = r"""
const fs = require('fs');
const page = fs.readFileSync(process.argv[2], 'utf8');
const src = page.slice(page.indexOf('<script>') + 8, page.lastIndexOf('</script>'));
function El(tag) {
  this.tag = tag; this.children = []; this.attrs = {}; this.dataset = {}; this.style = {}; this.listeners = {};
  this.t = ''; this.h = ''; this.className = ''; this.value = '0'; this.max = '0'; this.min = '0';
}
El.prototype = {
  appendChild(c) { this.children.push(c); return c; },
  removeChild(c) { this.children.splice(this.children.indexOf(c), 1); return c; },
  get firstChild() { return this.children[0] || null; },
  setAttribute(k, v) { this.attrs[k] = String(v); },
  getAttribute(k) { return this.attrs[k]; },
  addEventListener(k, f) { (this.listeners[k] = this.listeners[k] || []).push(f); },
  click() { (this.listeners.click || []).forEach(function (f) { f({}); }); },
  getBoundingClientRect() { return {top: 0}; },
  set textContent(v) { this.t = String(v); this.h = ''; this.children = []; },
  get textContent() { return this.t; },
  set innerHTML(v) { this.h = String(v); this.t = ''; this.children = []; },
  get innerHTML() { return this.h; }
};
const byId = {};
const document = {
  getElementById(id) {
    if (!byId[id]) {
      byId[id] = new El('#' + id);
      byId[id].id = id;
    }
    return byId[id];
  },
  createElement(t) { return new El(t); },
  createElementNS(ns, t) { return new El(t); },
  createTextNode(t) { const e = new El('#text'); e.t = String(t); return e; },
  documentElement: new El('html'), body: new El('body'), title: ''
};
const window = {addEventListener() {}};
const run = new Function('document', 'window', 'location', 'innerWidth', 'innerHeight', 'scrollY', 'setInterval',
  'clearInterval', src);
let thrown = '';
try {
  run(document, window, {search: process.argv[3] || ''}, 1280, 800, 0, function () { return 1; }, function () {});
} catch (e) {
  thrown = String(e && e.stack || e);
}
const texts = [], attrs = [];
function walk(e) {
  if (e.t) texts.push(e.t);
  if (e.h) texts.push(e.h);
  Object.keys(e.attrs).forEach(function (k) { attrs.push(e.attrs[k]); });
  e.children.forEach(walk);
}
Object.keys(byId).forEach(function (k) { walk(byId[k]); });
const full = function (e) { return (e.h || e.t || '') + e.children.map(full).join(''); };
const text = {}, marks = {}, kids = {};
Object.keys(byId).forEach(function (k) {
  text[k] = full(byId[k]);
  kids[k] = byId[k].children.map(full);
  marks[k] = byId[k].children.map(function (c) {
    return [c.tag, c.t, c.attrs.fill || '', c.attrs.stroke || '', c.attrs.r || '', c.attrs['stroke-dasharray'] || ''];
  });
});
process.stdout.write(JSON.stringify({
  thrown: thrown, err: byId.err ? byId.err.t : '', badge: byId.badge ? byId.badge.t : '',
  ready: document.body.dataset.ready || '', theme: document.documentElement.dataset.theme || '',
  title: document.title, texts: texts, attrs: attrs, text: text, kids: kids, marks: marks, ids: Object.keys(byId),
  k: byId.kRange ? [byId.kRange.min, byId.kRange.max, byId.kRange.value].map(Number) : [],
  t: byId.anRange ? [byId.anRange.min, byId.anRange.max, byId.anRange.value].map(Number) : [],
  on: byId.pwCommon ? byId.pwCommon.className : ''
}));
"""


def load_script():
    spec = importlib.util.spec_from_file_location("window_stream_script", ROOT / "scripts/window_stream.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def result():
    return json.loads(RESULT.read_text(encoding="utf-8"))


def num(x, sig=3):
    """A number as the page prints it: `sig` significant digits, no trailing zeros, grouped from 1,000."""
    v = float(f"{x:.{sig}g}")
    if abs(v) >= 1000:
        return f"{v:,.0f}"
    return str(int(v)) if v == int(v) else repr(v)


def whole(x):
    return f"{round(x):,}"


def one(x):
    """At most one decimal, grouped, as the page prints the per-frame counts."""
    s = f"{x:,.1f}"
    return s[:-2] if s.endswith(".0") else s


def pct(x):
    return f"{x * 100:.2f}%"


def bare(html):
    return re.sub(r"<[^>]*>", "", html)


def strings(node):
    if isinstance(node, str):
        yield node
    elif isinstance(node, dict):
        for v in node.values():
            yield from strings(v)
    elif isinstance(node, list):
        for v in node:
            yield from strings(v)


@pytest.fixture(scope="module")
def rendered(tmp_path_factory):
    stub = tmp_path_factory.mktemp("page") / "stub.js"
    stub.write_text(STUB, encoding="utf-8")
    out = {}
    for name, query in STATES.items():
        run = subprocess.run(["node", str(stub), str(BUILT), query], capture_output=True, text=True, timeout=120)
        assert run.returncode == 0, run.stderr[-2000:]
        out[name] = json.loads(run.stdout)
    return out


def test_one_data_slot_and_the_page_builds():
    mod = load_script()
    assert TEMPLATE.count("/*DATA*/null") == 1
    page = mod.build_page(TEMPLATE, {"zh": ZH, "note": "a </script> in a text"})
    assert "/*DATA*/null" not in page and "a <\\/script> in a text" in page
    assert page.count("</script>") == TEMPLATE.count("</script>")
    with pytest.raises(ValueError):
        mod.build_page("<html></html>", {})


def test_the_template_is_self_contained_and_small():
    assert TEMPLATE.count(SVG_NS) == 1
    for word in ("http://", "https://", "<link", "@import", " src=", "url(http", "fetch(", "XMLHttpRequest"):
        assert word not in TEMPLATE.replace(SVG_NS, ""), word
    assert not re.search(r"/home/|/Users/|[A-Za-z]:\\\\", TEMPLATE + ZH_TEXT)
    assert len(TEMPLATE.splitlines()) < 1050          # a small page: below about 1,050 template lines


def test_no_line_comment_in_the_script():
    assert not re.search(r"(?<![:'\"])//", SCRIPT)


def test_every_placeholder_has_a_key_in_the_script():
    names = set(re.findall(r"\{(\w+)\}", ZH_TEXT))
    marks = {n[3:] for n in names if n.startswith("ev_")}
    assert marks <= set(ZH["ev"]), marks - set(ZH["ev"])
    keys = set(re.findall(r"[{,]\s*(\w+):", SCRIPT))
    missing = {n for n in names if not n.startswith("ev_")} - keys
    assert not missing, missing


def test_no_result_number_is_typed_into_the_texts():
    # digits allowed in the texts: the numbers of the six figures (and the 1 of "1 + (read + write) / retention")
    allowed = {"1", "2", "3", "4", "5", "6"}
    for text in strings(ZH):
        plain = re.sub(r"\{\w+\}", " ", text)
        for token in re.findall(r"[A-Za-z']*\d[A-Za-z0-9.']*", plain):
            assert token.strip(".") in allowed, (token, text[:60])
    assert "configs/memcim.json" in ZH["pwConsts"] and "results/kws_patterns" in ZH["pwConsts"]


@needs_result
def test_no_result_number_is_typed_into_the_script():
    d = result()
    mac = d["per_decision"][0]
    c, p, s, cs = d["cycles"], d["power"], d["storage"], d["cold_start"]
    values = [mac["window"], mac["frame"], mac["ratio_every_hop"], c["window"]["cycles"], c["clock_hz"],
              c["clock_hz"] / 1e6, c["stream_same_path"]["cycles"], c["stream_same_path"]["call"],
              s["window"]["total"], s["stream"]["total"], p["window_every_hop"]["total"],
              p["stream_every_hop"]["total"], p["common"]["frontend_uw"], p["crossover_hops"]["all_same"],
              p["crossover_hops"]["input_same"], d["recognition"]["clips"], d["recognition"]["rows"][0]["stream"],
              cs["window_pj"], cs["stream_pj"], d["interval"]["rows"][0]["reach_clips"], cs["full"]["stream_pj"],
              p["retention_limit_pw_bit"], p["running_sum_saving_uw"], d["state"]["breakeven"]["reads_per_s"],
              d["state"]["rows"][-1]["bytes"], d["state"]["rows"][-1]["leak_ceiling"]]
    for v in values:
        for form in {num(v), num(v, 4), f"{v:g}", str(int(v)) if v == int(v) else f"{v:.2f}"}:
            if len(form.replace(".", "").replace(",", "").lstrip("0")) >= 4:
                assert not re.search(r"(?<![\d.])" + re.escape(form) + r"(?![\d.])", SCRIPT), form
    # short ones that would be easy to type: the window, the smallest interval at the clock, the lag, the ends of k
    intervals = [r["interval_hops"] for r in d["interval"]["rows"]]
    for v in (d["network"]["window_frames"], c["window"]["min_interval_hops"], cs["lag_hops"], cs["stream_frames"],
              cs["clean_from"], max(intervals), mac["decision"], cs["full"]["stream_frames"], cs["full_from"],
              p["crossover_first_hops"]["all_same"]):
        assert not re.search(r"(?<![\d.#\w])" + str(v) + r"(?![\d.\w])", SCRIPT), v


def test_every_control_states_what_it_drives():
    controls = re.findall(r'<div class="ctl">.*?</div>', TEMPLATE, flags=re.S)
    assert len(controls) == 3
    for block in controls:
        scope = re.search(r'class="scope" id="(\w+)"', block)
        assert scope, block[:80]
        assert ZH[scope.group(1)].startswith("驱动：") and f"put('{scope.group(1)}'" in SCRIPT
    assert "图 1" in ZH["kScope"] and "图 3" in ZH["kScope"] and "图 4" in ZH["kScope"]
    for button in re.findall(r'<button id="(\w+)">', TEMPLATE):
        assert f"$('{button}')" in SCRIPT, button


def test_wording_rules():
    for text in strings(ZH):
        for word in ("最优", "显著", "大幅", "更好", "更优", "优于", "劣于", "？", "?"):
            assert word not in text, (word, text[:60])
    assert "示意" in ZH["s1Lead"] and ZH["anCap"].startswith("{ev_i}") and "示意" in ZH["anLegend"]["sKeep"]
    # every uW is a model, on placeholder constants that are named where the first curve of them is drawn
    assert ZH["pwConsts"].startswith("{ev_m}{ev_s}") and "占位" in ZH["pwConsts"] and "没有工艺数据" in ZH["pwConsts"]
    for name in ("mac_pj", "requant_pj", "read_pj", "write_pj", "ret_pw", "param_pj", "weight_pj"):
        assert "{" + name + "}" in ZH["pwConsts"], name
    for left_out in ("时钟树", "控制", "逻辑的漏电", "关掉再打开"):
        assert left_out in ZH["pwConsts"], left_out
    assert "占位" in ZH["constsNote"]
    for key in ("pwRead", "pwCap"):
        assert ZH[key].startswith("{ev_m}"), key
    assert ZH["findings"][0].startswith("{ev_c}") and ZH["findings"][1].startswith("{ev_t}")
    assert ZH["findings"][2].startswith("{ev_m}") and ZH["findings"][3].startswith("{ev_r}")
    assert ZH["ev"]["t"] == "RTL 仿真实测" and ZH["ev"]["c"] == "计数" and ZH["ev"]["m"] == "模型"
    assert "没有量" in ZH["coldCap"] and "没有量" in ZH["s3Cap"] and "不是一个流式设计" in ZH["s2Cap"]
    # the per-frame side of the existing data path is a column of its window run: a model, and no ratio of it is
    # called measured
    assert ZH["colModel"] == "按列折算（模型）" and ZH["ratioMixed"] == "仿真 + 按列折算"
    assert ZH["s2Cap"].startswith("{ev_t}{ev_m}") and "不是量出来的倍数" in ZH["s2Cap"]
    assert "从单独一列启动没有仿真过" in ZH["s2Cap"] and "从单独一列启动没有仿真过" in ZH["findings"][1]
    for text in strings(ZH):
        for sentence in re.split(r"[。；]", text):
            if "倍" in sentence and ("{cyc_ratio}" in sentence or "{col_ratio}" in sentence):
                assert "实测" not in sentence, sentence
    assert ZH["s6Cap"].startswith("{ev_m}{ev_s}") and "偏乐观的上限" in ZH["s6Cap"]
    for left_out in ("外围电路", "译码", "预充"):
        assert left_out in ZH["s6Cap"] and left_out in ZH["notYet"][-1], left_out
    assert "没有模型" in ZH["notYet"][-1] and "同等条件" in ZH["findings"][3]


@needs_result
def test_every_key_the_page_shows_has_a_text():
    d = result()
    assert set(ZH["barRow"]) - {"storage"} <= {r["key"] for r in d["per_decision"]}
    assert list(ZH["barRow"]) == ["mac", "rtl_read", "rtl_written", "rtl_cycles", "storage"]       # the five rows of the figure
    assert set(ZH["pwSeries"]) == {"window_uw", "window_input_only_uw", "stream_uw"} <= set(d["interval"]["rows"][0])
    marks = {r["mark"] for r in d["per_decision"]} | {d["storage"]["mark"]}
    assert marks <= {"counted", "RTL"}
    assert {r["frame_mark"].split(" ")[0] for r in d["per_decision"] if r.get("frame_mark")} == {"model"}
    state = d["state"]
    assert [r["kind"] for r in state["rows"]] == [r["kind"] for r in state["rows_running"]] == list(ZH["stKind"])
    assert set(ZH["stPart"]) == {"retention_uw", "read_uw", "write_uw"} <= set(state["rows"][0])
    assert set(ZH["coldLegend"]) == {"w", "s", "full", "clean"}
    assert set(d["cold_start"]["conditions"]) == {"full", "clean"}
    assert {d["network"]["mark"], d["network"]["window_mark"]} <= set(ZH["markZh"])
    assert set(ZH["nav"]) == set(re.findall(r'<section id="(\w+)">', TEMPLATE))
    assert len(ZH["findings"]) == 4 and len(ZH["open"]) == 3 and len(ZH["notYet"]) == 6
    assert len(ZH["anim"]["rows"]) == 6


@needs_result
def test_the_built_page_holds_the_result_and_the_texts():
    page = BUILT.read_text(encoding="utf-8")
    assert "/*DATA*/null" not in page
    assert "http://" not in page.replace(SVG_NS, "") and "https://" not in page
    assert not re.search(r"/home/|/Users/", page)
    start = page.index("const D = ") + len("const D = ")
    data = json.loads(page[start:page.index(";\nwindow.addEventListener", start)].replace("<\\/", "</"))
    assert data.pop("zh") == ZH, "the page was built from other texts: run the script again"
    assert data == result()
    assert page.replace(page[start:page.index(";\nwindow.addEventListener", start)], "/*DATA*/null") == TEMPLATE


@needs_result
@needs_node
@pytest.mark.parametrize("state", list(STATES))
def test_no_unfilled_placeholder_in_the_built_page(rendered, state):
    r, d = rendered[state], result()
    assert r["thrown"] == "" and r["err"] == "" and r["ready"] == "1"
    count = re.fullmatch(re.escape(ZH["badge"]["ok"]).replace(r"\{n\}", r"(\d+)"), r["badge"])
    assert count and int(count.group(1)) == len(d["checks"]) + PAGE_CHECKS, r["badge"]
    assert len(r["texts"]) > 150 and len(r["attrs"]) > 1500
    for text in r["texts"]:
        assert not re.search(r"\{\w+\}|undefined|NaN|\[object|Infinity|\bnull\b", bare(text)), bare(text)[:120]
    for value in r["attrs"]:
        assert not re.search(r"undefined|NaN|Infinity|null", value), value[:120]
    body = TEMPLATE[:TEMPLATE.index("<script>")]
    assert set(re.findall(r'\bid="(\w+)"', body)) - {"err", "hatch"} <= set(r["ids"])
    assert r["theme"] == ("dark" if state == "dark" else "light")
    assert r["title"] == ZH["title"]


@needs_result
@needs_node
def test_the_first_screen(rendered):
    d, r = result(), rendered["default"]
    mac, c, p, s, cs = d["per_decision"][0], d["cycles"], d["power"], d["storage"], d["cold_start"]
    find = [bare(t) for t in r["kids"]["findings"]]
    assert len(find) == 4 and len(r["kids"]["openList"]) == 3 and len(r["kids"]["notYet"]) == 6
    assert mac["key"] == "mac" and mac["window"] == 101 * mac["frame"] + mac["decision"]
    per_hop = mac["frame"] + mac["decision"]
    for part in (f"{whole(mac['window'])} MAC", f"{whole(per_hop)} MAC", f"{num(mac['window'] / per_hop)} 倍",
                 f"判决间隔为 {num((mac['window'] - mac['decision']) / mac['frame'])} 个 hop",
                 f"{whole(s['window']['total'])} byte 对 {whole(s['stream']['total'])} byte",
                 f"（{num(s['window']['total'] / s['stream']['total'])} 倍）"):
        assert part in find[0], part
    cyc = c["window"]["cycles"]
    hop_cycles = c["clock_hz"] * c["hop_s"]
    least = next(k for k in range(1, 1000) if k * hop_cycles >= cyc)         # the smallest interval that fits
    rtl = next(x for x in d["per_decision"] if x["key"] == "rtl_cycles")
    for part in (f"{whole(cyc)} 周期", f"在 {num(c['clock_hz'] / 1e6, 4)} MHz 下要 {num(cyc / c['clock_hz'])} s",
                 f"最短每 {least} 个 hop 判决一次", f"需要 {num(cyc / c['hop_s'] / 1e6)} MHz",
                 f"{one(rtl['frame'] + rtl['decision'])} 周期",
                 f"需要 {num((rtl['frame'] + rtl['decision']) / c['hop_s'] / 1e6)} MHz", "不是一个流式设计"):
        assert part in find[1], part
    rows = d["interval"]["rows"]
    x = p["crossover_hops"]
    # the window form is the lower one from the first whole interval beyond the point where the two are equal
    first = {key: math.floor(v) + 1 for key, v in x.items()}
    assert first == p["crossover_first_hops"] and all(first[key] > x[key] > first[key] - 1 for key in x)
    for key, field in (("all_same", "window_uw"), ("input_same", "window_input_only_uw")):
        before = [q for q in rows if q["interval_hops"] < first[key]]
        after = [q for q in rows if q["interval_hops"] >= first[key]]
        assert before and after and all(q[field] > q["stream_uw"] for q in before)
        assert all(q[field] < q["stream_uw"] for q in after)
    for part in (f"整窗重算是 {num(rows[0]['window_uw'])} µW", f"流式是 {num(rows[0]['stream_uw'])} µW",
                 f"从 k = {first['all_same']} 个 hop 起低于流式", f"从 {first['input_same']} 个 hop 起", "占位价格"):
        assert part in find[2], part
    assert "相等" not in find[2] and num(x["input_same"]) not in find[2]
    assert rows[0]["interval_hops"] == 1
    a, b = d["recognition"]["rows"]
    assert a["offset_hops"] == 0
    for part in (f"整窗重算判对 {whole(a['window_rerun'])} 个", f"流式判对 {whole(a['stream'])} 个",
                 f"共 {whole(a['windows'])} 个 window", f"后移 {b['offset_hops']} 个 hop",
                 f"{whole(b['window_rerun'])} 个和 {whole(b['stream'])} 个（共 {whole(b['windows'])} 个）",
                 f"整窗重算收到 {cs['window_frames']} 帧输入后有第一个判决",
                 f"要 {cs['lag_hops'] + cs['window_frames']} 帧，要求不依赖启动前任何内容时要 "
                 f"{2 * cs['lag_hops'] + cs['window_frames']} 帧"):
        assert part in find[3], part
    assert find[3].index("同等条件") < find[3].index("不依赖启动前任何内容")
    marks = [re.findall(r'class="ev (\w)"', t) for t in r["kids"]["findings"]]
    assert marks == [["c"], ["t", "m"], ["m"], ["r", "c"]]
    assert find[1].index("模型") < find[1].index("按列折算") < find[1].index(one(rtl["frame"] + rtl["decision"]))
    measured = max(q["interval_hops"] for q in rows if q["reach_clips"] is not None)
    assert f"只量到 {measured} 个 hop" in r["kids"]["openList"][0]
    assert f"{measured} 个 hop 以上" in r["kids"]["notYet"][1]
    scope = bare(r["text"]["scopeLine"])
    assert d["network"]["name"] in scope and f"window {d['network']['window_frames']} 帧（未对照原文）" in scope
    assert d["command"] in bare(r["text"]["cmd"]) and all(x in r["text"]["cmd"] for x in d["depends"])


@needs_result
@needs_node
@pytest.mark.parametrize("state,k,t", [("default", 20, 120), ("k_short", 1, 3), ("k_long", 300, 600),
                                       ("middle", 25, 137)])
def test_the_interval_drives_the_animation_and_the_two_markers(rendered, state, k, t):
    d, r = result(), rendered[state]
    rows = d["interval"]["rows"]
    row = next(q for q in rows if q["interval_hops"] == k)
    mac, c, p = d["per_decision"][0], d["cycles"], d["power"]
    ks = [q["interval_hops"] for q in rows]
    assert r["k"] == [0, len(rows) - 1, ks.index(k)] and r["t"] == [0, 2 * max(ks), t]
    if state == "default":                  # the middle one of the measured intervals, at a step with a decision
        measured = [q["interval_hops"] for q in rows if q["reach_clips"] is not None]
        assert k == measured[len(measured) // 2] and t % k == 0 and t >= d["network"]["window_frames"] > t - k
    assert f"k = {k} 个 hop" in r["text"]["kVal"] and f"每秒 {num(100 / k)} 次" in r["text"]["kVal"]
    assert d["power"]["hop_s"] == 0.01
    # the running counters of the animation
    decisions = t // k
    window, stream = decisions * mac["window"], t * mac["frame"] + decisions * mac["decision"]
    assert f"已过 {whole(t)} 个 hop，判决 {whole(decisions)} 次（k = {k}）" in r["text"]["anT"]
    assert r["text"]["anMw"] == f"{whole(window)} MAC" and r["text"]["anMs"] == f"{whole(stream)} MAC"
    assert f"是流式的 {num(window / stream)} 倍" in bare(r["text"]["anRatio"])
    drawn = [m[1] for m in r["marks"]["anSvg"] if m[0] == "text"]
    assert f"现在：第 {whole(t)} 个 hop" in drawn and drawn.count("整窗重算") == 1 and drawn.count("流式") == 1
    assert (ZH["anim"]["wNow"].replace("{n}", str(d["network"]["window_frames"])) in drawn) == (t % k == 0)
    # the read-out of figure 3
    read = bare(r["text"]["ivRead"])
    ratio = mac["window"] / (k * mac["frame"] + mac["decision"])
    clock = c["window"]["cycles"] / (k * c["hop_s"])
    assert f"k = {k} 个 hop：整窗重算的 MAC 是流式的 {num(ratio)} 倍" in read
    assert f"整窗重算需要 {num(clock / 1e6)} MHz" in read
    assert ("来得及" in read) == (clock <= c["clock_hz"]) and ("来不及" in read) == (clock > c["clock_hz"])
    if row["reach_clips"] is None:
        assert ZH["reachNone"] in read and "%" not in read
    else:
        assert f"{pct(row['reach_clips'] / row['reach_of'])}（{whole(row['reach_clips'])} / " \
               f"{whole(row['reach_of'])} 个关键词 clip）" in read
    # the read-out of figure 4, with and without what both forms share
    add = p["common"]["frontend_uw"] + p["common"]["controller_uw"] if "common=1" in STATES[state] else 0.0
    power = bare(r["text"]["pwRead"])
    assert f"整窗重算 {num(row['window_uw'] + add)} µW（中间张量一直保留）或 " \
           f"{num(row['window_input_only_uw'] + add)} µW（只保留输入 window），流式 {num(row['stream_uw'] + add)} µW" \
           in power
    assert (f"已加上前端和控制器的 {num(add)} µW" in power) == bool(add) and (r["on"] == "on") == bool(add)
    for svg in ("ivSvg", "pwSvg"):
        assert [m[1] for m in r["marks"][svg]].count(f"k = {k}") == 1


@needs_result
@needs_node
def test_the_figures(rendered):
    d, r = result(), rendered["default"]
    p, c, s = d["power"], d["cycles"], d["storage"]
    rows = d["interval"]["rows"]
    # figure 2: five rows, each with its ratio and the kind of its numbers
    bar = [m[1] for m in r["marks"]["barSvg"] if m[0] == "text"]
    by = {x["key"]: x for x in d["per_decision"]}
    for key in ("mac", "rtl_read", "rtl_written", "rtl_cycles"):
        x = by[key]
        rtl = key.startswith("rtl_")
        assert (x["mark"], bool(x.get("frame_mark"))) == (("RTL", True) if rtl else ("counted", False))
        assert f"{num(x['window'] / (x['frame'] + x['decision']))} 倍" in bar, key
        assert f"{one(x['window'])} · {'RTL 仿真实测' if rtl else '计数'}" in bar
        assert f"{one(x['frame'] + x['decision'])}（{one(x['frame'])} + {one(x['decision'])}） · " \
               f"{'按列折算（模型）' if rtl else '计数'}" in bar, key
    assert f"{num(s['window']['total'] / s['stream']['total'])} 倍" in bar
    assert f"{whole(s['window']['total'])}（{whole(s['window']['input'])} + {whole(s['window']['peak_live'])}） · 计数" \
           in bar
    # the kind under each ratio: three rows are simulation over a column model, none of them is called measured
    assert bar.count("仿真 + 按列折算") == 3 and bar.count("计数") == 2 and bar.count("现有整窗 datapath") == 3
    assert not [t for t in bar if "实测" in t and "RTL 仿真实测" not in t]
    assert not [t for t in bar if "按列折算" in t and "RTL 仿真实测" in t]
    assert len([m for m in r["marks"]["barSvg"] if m[0] == "rect"]) == 10
    cap = bare(r["text"]["s2Cap"])
    call = c["stream_same_path"]["call"]
    column = by["rtl_cycles"]["frame"] + by["rtl_cycles"]["decision"] - call
    assert f"中有 {whole(call)} 周期" in cap and f"去掉这部分是 {num(c['window']['cycles'] / column)} 倍" in cap
    assert "不是量出来的倍数" in cap
    # figure 3: a point of the reach only where it was measured
    measured = [q for q in rows if q["reach_clips"] is not None]
    dots = [m for m in r["marks"]["ivSvg"] if m[0] == "circle" and m[2] == "var(--s1)"]
    assert len(dots) == len(measured) == 7 and len(rows) == 14
    assert len([m for m in r["marks"]["ivSvg"] if m[0] == "circle" and m[2] == "var(--s2)"]) == len(rows)
    iv = [m[1] for m in r["marks"]["ivSvg"] if m[0] == "text"]
    assert f"没有量（只量到 {max(q['interval_hops'] for q in measured)} 个 hop）" in iv
    assert f"最短 {c['window']['min_interval_hops']} 个 hop" in iv and f"{num(c['clock_hz'] / 1e6, 4)} MHz" in iv
    assert "只量到" in r["text"]["s3Cap"] and "流式的 reach" in r["text"]["s3Cap"]
    # figure 4: three curves, the four crossings, the shade, the notice with the constants
    pw = r["marks"]["pwSvg"]
    assert len([m for m in pw if m[0] == "path" and m[2] == "none"]) == 3 + 2      # curves, two hollow markers
    assert len([m for m in pw if m[0] == "path" and m[5] == "7 5"]) == 1           # the input-only curve is dashed
    assert len([m for m in pw if m[0] == "circle" and m[4] == "3.5"]) == 3 * len(rows)
    for v in p["crossover_hops"].values():
        assert num(v) in [m[1] for m in pw], v
    assert len([m for m in pw if m[2] == "url(#hatch)"]) == 1
    notice = bare(r["text"]["pwConsts"])
    for key in ("mac_pj", "requant_pj", "read_pj_bit", "write_pj_bit", "ret_pw_bit", "param_pj", "weight_pj_byte"):
        assert f" {num(p['prices'][key])} p" in notice, key
    assert d["placeholder"] in notice
    first = {key: math.floor(v) + 1 for key, v in p["crossover_hops"].items()}
    cap = bare(r["text"]["pwCap"])
    inside = [v for v in first.values() if v < c["window"]["min_interval_hops"]]
    assert f"这 {len(first)} 个起点里有 {len(inside)} 个短于" in cap and inside
    for part in (f"从 k = {first['all_same']} 个 hop 起更低（中间张量一直保留，相等在 {num(p['crossover_hops']['all_same'])}）",
                 f"从 {first['input_same']} 个 hop 起更低（只保留输入 window，相等在 {num(p['crossover_hops']['input_same'])}）",
                 f"从 {first['all_stream_every_hop']} 和 {first['input_stream_every_hop']} 个 hop 起"):
        assert part in cap, part
    # the retention price at which the crossing with everything retained is gone, and the running sum
    cap = bare(r["text"]["pwCap2"])
    w1, s1, dec = p["window_every_hop"], p["stream_every_hop"], p["decision_nodes"]
    # both forms pay retention on what they hold; the window form holds more, so at a price per bit of
    # (what the stream form spends every hop besides retention) / (the extra bits held) the two never meet
    more_bits = (p["held"]["window_all"] - p["held"]["stream"]) * 8
    limit = (s1["total"] - s1["state_retention"] - dec["total"]) / more_bits * 1e6          # uW per bit, in pW
    assert p["prices"]["ret_pw_bit"] < limit and limit == pytest.approx(p["retention_limit_pw_bit"], rel=1e-5)
    assert w1["state_retention"] == pytest.approx(p["held"]["window_all"] * 8e-6 * p["prices"]["ret_pw_bit"])
    assert f"每 bit {num(limit)} pW 或更高就不再有交点（这里用的是 {num(p['prices']['ret_pw_bit'])} pW）" in cap
    assert f"少 {num(p['running_sum_saving_uw'])} µW" in cap and f"分类器（{num(p['nodes_after_mean']['total'])} µW）" in cap
    assert "没有 running sum 的参考设计" in cap and "偏低" in cap
    # figure 5: the two window positions and the cold start
    rec = [m[1] for m in r["marks"]["recSvg"] if m[0] == "text"]
    for x in d["recognition"]["rows"]:
        diff = x["stream"] - x["window_rerun"]
        assert f"流式 − 整窗重算：{'−' if diff < 0 else '+'}{whole(abs(diff))}" in rec
        assert f"{whole(x['window_rerun'])} / {whole(x['windows'])}" in rec
        assert f"{whole(x['stream'])} / {whole(x['windows'])}" in rec
    assert ZH["recCap"].startswith("{ev_r}") and whole(d["recognition"]["decisions"]) in r["text"]["recCap"]
    cs = d["cold_start"]
    cold = [m[1] for m in r["marks"]["coldSvg"] if m[0] == "text"]
    full, clean = cs["lag_hops"] + cs["window_frames"], 2 * cs["lag_hops"] + cs["window_frames"]
    assert (full, clean) == (cs["full"]["stream_frames"], cs["stream_frames"]) and cs["window_frames"] == 101
    assert cold.count(f"lag {cs['lag_hops']}") == 2 and f"window {cs['window_frames']}" in cold
    assert [t for t in cold if re.fullmatch(r"[\d,]+", t)] == ["0", "101", str(full), str(clean)]
    assert f"{cs['window_frames']} 帧输入，一次整窗计算，{num(cs['window_pj'] / 1e3, 4)} nJ" in cold
    energy = {n: n * cs["hop_pj"] + cs["decision_pj"] for n in (full, clean)}        # every hop, then one decision
    assert f"同等条件：{full} 个 hop 和一次判决，{num(energy[full] / 1e3, 4)} nJ" in cold
    assert f"更严的条件：{clean} 个 hop 和一次判决，{num(energy[clean] / 1e3, 4)} nJ" in cold
    assert len([m for m in r["marks"]["coldSvg"] if m[0] == "path"]) == 3
    cap = bare(r["text"]["coldCap"])
    per = cs["hop_pj"] + cs["decision_pj"]
    for n, name, at in ((full, "同等条件", cs["full_from"]), (clean, "更严的条件", cs["clean_from"])):
        even = 1 + (energy[n] - cs["window_pj"]) / (cs["window_pj"] - per)      # N windows = the start + (N - 1) hops
        assert at == n - 1 and f"在第 {at} 帧" in cap
        assert f"{num(energy[n] / cs['window_pj'])} 倍" in cap
        assert f"从第 {math.floor(even) + 1} 次判决起" in cap and f"（{num(even)} 次时相等）" in cap, name
    assert cap.index("同等条件") < cap.index("更严的条件") and "有多少是错的没有量" in cap
    # figure 6: per kind of ring two stacked bars, the leak ceiling and the reads of a held byte
    st = d["state"]
    marks = r["marks"]["stSvg"]
    texts = [m[1] for m in marks if m[0] == "text"]
    parts = ("retention_uw", "read_uw", "write_uw")
    assert len([m for m in marks if m[0] == "rect"]) == 2 * 4 * 3 and len([m for m in marks if m[0] == "circle"]) == 8
    assert {m[2] for m in marks if m[0] == "rect"} == {"var(--s3)", "var(--s4)", "var(--s5)"}
    for rows in (st["rows"], st["rows_running"]):
        whole_row = rows[-1]
        assert whole_row["kind"] == "all" and len(rows) == 4
        for field in ("bytes",) + parts:
            assert sum(x[field] for x in rows[:-1]) == pytest.approx(whole_row[field], rel=1e-5), field
        for x in rows:
            ceiling = 1 + (x["read_uw"] + x["write_uw"]) / x["retention_uw"]
            assert f"{num(ceiling)} 倍" in texts and f"{num(sum(x[k] for k in parts))} µW" in texts
            assert num(x["reads_per_byte_s"]) in texts
    for x in st["rows"]:
        assert f"{whole(x['bytes'])} byte" in texts and ZH["stKind"][x["kind"]] in texts
    assert texts.count("参考设计") == texts.count("带 running sum") == 4
    even = st["breakeven"]["extra_pw_bit"] / st["breakeven"]["saved_pj_bit"]    # pW over pJ: deliveries per second
    assert num(even) in texts and st["breakeven"]["reads_per_s"] == pytest.approx(even, rel=1e-5)
    cap = bare(r["text"]["s6Cap"])
    over = {name: [x["kind"] for x in rows[:-1] if x["reads_per_byte_s"] > even]
            for name, rows in (("ref", st["rows"]), ("run", st["rows_running"]))}
    assert over == {"ref": ["window"], "run": []} and st["built_has_running_sum"] is True
    assert "带 running sum 时没有哪一类 ring buffer 读得这样频繁" in cap and "参考设计里超过的是 window buffer" in cap
    assert f"要每秒读 {num(even)} 次以上" in cap and "逐帧执行模型带 running sum" in cap
    assert "访存在 bit 之外的开销（外围电路、译码、预充）" in cap and "偏乐观的上限" in cap
    assert "固定部分（外围电路、译码、预充）没有价格" in r["kids"]["notYet"][-1]
