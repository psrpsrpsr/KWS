"""Write the on/off case appendix from frozen software replay CSVs, without inference."""
from __future__ import annotations

import argparse
import csv
import json
import os
from collections import Counter, defaultdict
from pathlib import Path
from urllib.parse import quote


ROOT = Path(__file__).resolve().parents[2]
MODELS = {"vq01": "VQ01", "paired_s97_240": "配对", "unpaired_s97_240": "打散"}
FAMILIES = {"three": "三", "sum": "五"}
POINTS = {"primary": "主", "relaxed": "宽", "reference": "参"}
WORDS = {6: "off", 7: "on"}
BEFORE = "truth_already_top1_before_or_at_wrong_commit"
AFTER = "truth_first_top1_after_wrong_before_deadline"
LATE = "truth_first_top1_only_after_deadline"
NEVER = "truth_never_top1"
SIGNS = {BEFORE: "先有真词", AFTER: "反报后及时出现", LATE: "首次领先已超时", NEVER: "全窗无真词第一"}


def read_csv(path):
    with path.open(encoding="utf-8-sig", newline="") as stream:
        return list(csv.DictReader(stream))


def key(row):
    return row["id"], row["side"]


def settings(row):
    return row["model"], row["family"], int(row["margin"])


def points(row):
    return row["operating_points"].split("+")


def rule_name(row):
    return f"{MODELS[row['model']]}·{FAMILIES[row['family']]}帧({row['margin']})"


def timing(value):
    if value == "":
        return "无"
    ms = float(value)
    return ("+" if ms > 0 else "") + f"{ms:.1f}".removesuffix(".0")


def point_order(row):
    return min(list(POINTS).index(p) for p in points(row))


def read_split(folder):
    diag = read_csv(folder / "on_off_cases.csv")
    targets = read_csv(folder / "target_cases.csv")
    confirmed = [r for r in targets if r["family"] in FAMILIES]
    expected = {(key(r), settings(r)) for r in confirmed if int(r["label"]) in WORDS
                and r["first_label"] and int(r["first_label"]) == 13 - int(r["label"])}
    actual = {(key(r), settings(r)) for r in diag}
    if expected != actual or len(actual) != len(diag):
        raise ValueError(f"Opposite-case inventory mismatch in {folder}")
    cases, controls = defaultdict(list), defaultdict(dict)
    for r in confirmed:
        for p in points(r):
            lookup = p, r["model"], r["family"]
            if lookup in controls[key(r)]:
                raise ValueError(f"Duplicate frozen operating point {lookup}")
            controls[key(r)][lookup] = r
    for r in diag:
        if r["signature"] not in SIGNS or int(r["label"]) + int(r["opposite"]) != 13:
            raise ValueError(f"Unexpected opposite pair/signature {r}")
        cases[r["source"], int(r["label"])].append(r)
    return cases, controls


def format_result(row):
    if row["status"] == "first_correct_ontime":
        return "对"
    if row["status"] == "first_correct_late":
        return "迟"
    if row["status"] == "no_event":
        return "无"
    return "反" if int(row["first_label"]) == 13 - int(row["label"]) else "错"


def combos(rows):
    grouped = []
    for point, title in POINTS.items():
        active = [r for r in rows if point in points(r)]
        if not active:
            continue
        bymodel = []
        for model, title_m in MODELS.items():
            opts = sorted({FAMILIES[r["family"]] for r in active if r["model"] == model},
                          key=lambda x: list(FAMILIES.values()).index(x))
            if opts:
                bymodel.append(title_m + "".join(opts))
        grouped.append(f"{title} {'、'.join(bymodel)}")
    return "<br>".join(grouped)


def advice(witness, controls):
    p = min(points(witness), key=list(POINTS).index)
    model, family = witness["model"], witness["family"]
    ok = [(k,r) for k,r in controls.items() if r["status"] == "first_correct_ontime"]
    ok.sort(key=lambda x: (x[0][1] != model, x[0][0] != p, list(POINTS).index(x[0][0]),
                           x[0][2] != family, list(MODELS).index(x[0][1])))
    s = witness["signature"]
    if s == BEFORE:
        before = witness["raw_truth_at_or_before_wrong_frames"]
        text = f"反报前或当帧有 {before} 帧真词第一。查真词证据为何未先过门限。"
    elif s == AFTER:
        text = f"反报后 {timing(witness['first_raw_truth_minus_wrong_ms'])} ms 真词才居首，先复核等待能否挽回。"
    elif s == LATE:
        text = "真词第一次居首已超过词尾 500 ms，优先查早期证据。"
    else:
        text = f"全窗真词第一 0 帧，语音主体有 {witness['valid_body_frames']} 个有效帧。优先复核输入，用同型独立训练录音微调。"
    if ok:
        (point,other,_), good = ok[0]
        desc = "同一模型" if other == model else "另一个冻结模型"
        text += f"{desc}在{POINTS[point]}点用{rule_name(good)}按时首报正确。"
    else:
        text += "三种模型所测的三帧及五帧组合均未按时首次报对。"
    return text


def relative_link(path, output):
    return quote(Path(os.path.relpath(path.resolve(), output.parent.resolve())).as_posix(), safe="/._-")


def render_split(lines, title, folder, output):
    cases, controls = read_split(folder)
    lines.extend([f"## {title}", "",
                  "| 工作点 | 反向源录音 | 真 on 报 off | 真 off 报 on | 模型×确认规则×目标片段见证数 |",
                  "|---|---:|---:|---:|---:|"])
    pools = {}
    for point, name in POINTS.items():
        pool = {k:[r for r in rows if point in points(r)] for k, rows in cases.items()}
        pool = {k:v for k,v in pool.items() if v}
        pools[point] = pool
        dirs = Counter(label for _, label in pool)
        lines.append(f"| {name} | {len(pool)} | {dirs[7]} | {dirs[6]} | {sum(map(len,pool.values()))} |")
    lines.extend(["", "下表按每个工作点内的不同源录音计数。混合表示同一条录音在不同模型或规则见证中有不同轨迹。", "",
                  "| 工作点 | 仅先有真词 | 仅反报后首次居首且及时 | 仅首次居首已超时 | 仅全窗无真词第一 | 混合 |",
                  "|---|---:|---:|---:|---:|---:|"])
    for point, name in POINTS.items():
        bins = Counter()
        for rows in pools[point].values():
            signatures = {r["signature"] for r in rows}
            bins[next(iter(signatures)) if len(signatures) == 1 else "mixed"] += 1
        counts = " | ".join(str(bins[s]) for s in (BEFORE, AFTER, LATE, NEVER, "mixed"))
        lines.append(f"| {name} | {counts} |")

    context_ids = {key(r) for rows in cases.values() for r in rows}
    lines.extend(["", f"三个工作点合并去重后，共 {len(cases)} 条源录音，出现在 {len(context_ids)} 个目标片段中。每行是一个源文件和真词。"
                  "先列主点或宽点发生过反报的录音，再列仅固定分差 4 参照发生反报的录音。"])
    lines.extend(["", "### 主点下的漏报与正确首报", "",
                  "“全部 on/off”覆盖本留出全部有意 on/off 片段。最右列只看三个工作点中曾出现反向首报的片段。"
                  "漏报栏统计观察窗内一次动作也没有的命令。", "",
                  "| 主点模型与方法 | 全部 on/off | 按时正确 | 无动作 | 错误首报 | 正确但迟报 | 反报片段在主点的结果 |",
                  "|---|---:|---:|---:|---:|---:|---|"])
    for model, model_name in MODELS.items():
        for f,fname in FAMILIES.items():
            all_counts, subset_counts = Counter(), Counter()
            for target_key, arms in controls.items():
                t = arms["primary", model, f]
                if int(t["label"]) not in WORDS:
                    continue
                status = format_result(t)
                all_counts[status] += 1
                if target_key in context_ids:
                    subset_counts[status] += 1
            subset_results = "、".join(f"{k}{subset_counts[k]}" for k in ("对","无","反","错","迟") if subset_counts[k]) or "无样本"
            lines.append(f"| {model_name}·{fname}帧 | {sum(all_counts.values())} | {all_counts['对']} | {all_counts['无']} | "
                         f"{all_counts['反']+all_counts['错']} | {all_counts['迟']} | {subset_results} |")
    # This grouping disambiguates stricter silence from genuine correct responses.
    for strict, subtitle in ((True, "主点或宽点也发生过反向首报"), (False, "仅参照点发生过反向首报")):
        subset = [(k,rr) for k,rr in cases.items()
                  if any(p in ("primary","relaxed") for r in rr for p in points(r)) == strict]
        lines.extend(["", "### " + subtitle, ""])
        if not subset:
            lines.append("此组为 0 条。")
            continue
        lines.extend(["| 会话／位置、源录音和反报方向 | 出错组合 | 一项反报见证 | 同工作点同方法的首报（VQ01／配对／打散） | 逐例解释及可检验方向 |",
                      "|---|---|---|---|---|"])
        for (source,label), rows in sorted(subset, key=lambda item: min(key(r) for r in item[1])):
            witness = min(rows, key=lambda r: (point_order(r), list(MODELS).index(r["model"]),
                                               list(FAMILIES).index(r["family"]), key(r)))
            seg = controls[key(witness)]
            contexts = "、".join(f"{rec}/{side.upper()}" for rec,side in sorted({key(r) for r in rows}))
            p = min(points(witness), key=list(POINTS).index)
            status = "／".join(format_result(seg[p,m,witness["family"]]) for m in MODELS)
            if len({r["signature"] for r in rows}) > 1:
                mix = "其他见证还出现" + "、".join(SIGNS[s] for s in SIGNS if s != witness["signature"] and
                                                    any(r["signature"] == s for r in rows)) + "。"
            else:
                mix = ""
            true_event = witness["first_correct_event_minus_wrong_ms"]
            recovery = f"后续 {timing(true_event)} ms 才正式报对" if true_event else "此后未正式报对"
            lines.append(f"| {contexts}<br>`{source}`<br>{WORDS[label]}→{WORDS[13-label]} | {combos(rows)}"
                         f" | {POINTS[p]} {rule_name(witness)}，词尾 {timing(witness['first_end_ms'])} ms，"
                         f"当帧真/反 {witness['at_commit_true_score']}/{witness['at_commit_opp_score']}，确认"
                         f" {witness['confirmation_lead']}/{witness['confirmation_min_required']}。{recovery}"
                         f" | {status} | {advice(witness, seg)}{mix} |")
    diag_url=relative_link(folder/"on_off_cases.csv",output)
    target_url=relative_link(folder/"target_cases.csv",output)
    lines.extend(["", f"每次反报的源文件、模型、时刻和整数分数见[完整见证]({diag_url})。"
                  f"同条件的无上报、其他错词和正确首报见[目标逐条结果]({target_url})。"])
    return len(cases)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("results", type=Path, help="directory with lock.json and historical/ and fresh/")
    parser.add_argument("--output", type=Path, default=ROOT/"docs/verification/kws_quiet_events_r1_20261129/on_off_cases.md")
    args = parser.parse_args()
    choices = json.loads((args.results/"lock.json").read_text(encoding="utf-8"))["choices"]
    lines = ["# 确认后仍将 on 和 off 报反的逐例复核", "",
             "一次有意命令只看应用收到的第一个事件。先报反、稍后补报正确仍算反向首报。"
             "只列三帧和五帧确认。主点无反向首报的录音可能没有任何上报，文中用“无”标示。", "",
             "主、宽为开发集锁定的严格及宽松误动作预算。参为固定分差 4 的诊断对照。三代表连续三帧，五代表五帧分数累积。"
             "下表格内先给三帧门限、再给五帧按每帧折算的门限。", "",
             "| 模型 | 主点（三／五） | 宽点（三／五） | 参照（三／五） |", "|---|---|---|---|"]
    for m,name in MODELS.items():
        vals = []
        for p in ("primary","relaxed"):
            picks = {r["family"]:r["margin"] for r in choices[p] if r["model"] == m}
            vals.append(f"{picks['three']}／{picks['sum']}")
        lines.append(f"| {name} | {vals[0]} | {vals[1]} | 4／4 |")
    lines.extend(["", "逐例表优先举主点、宽点、参照点中的第一个反报见证。同点优先 VQ01、R5 配对、R5 打散，再依次取三、五帧。"
                  "负时延表示在估计词尾之前已提交。确认栏为实际领先／所需领先，三帧取三次逐帧领先的最小值，五帧取五帧和相对次高五帧和的领先。"
                  "“对、迟、无、反、错”分别表示 500 ms 时限内首报正确、正确但迟到、全窗无动作、首报反词和首报其他词。", "",
                  "逐例建议以可用的有符号 A8 分数和有效帧为依据。真词未排第一仍可能累积分数占优。"
                  "录音说完前已有数据、或首个有效帧出现较晚，都不足以证明 FE 剪掉了发音。"
                  "要确认输入是否缺失，需另对齐原始音频、FE 门控和有效帧，再决定训练或处理前端。"
                  "这批留出录音用来给错误分型，后续训练应从独立训练池寻找同型样本。", ""])
    fresh = render_split(lines,"独立新留出",args.results/"fresh",args.output)
    lines.append("")
    historical = render_split(lines,"R5 历史留出",args.results/"historical",args.output)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text("\n".join(lines)+"\n",encoding="utf-8")
    print(f"{fresh} new and {historical} historical recording cases; {args.output}")


if __name__ == "__main__":
    main()
