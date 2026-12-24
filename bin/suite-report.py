#!/usr/bin/env python3
"""suite-report.py: per-category report for a suite run (bin/suite.sh), baseline arm vs candidate arm.

  suite-report.py <manifest> --prefix ID --envs BASELINE CANDIDATE [--judges model:tag ...]

Rules (the same ones the 2026-12 model studies pre-registered):
- graded task (has grader/): win if the mean hidden-grader pass rate differs by >= 5 points.
- judged task: win if every judge's mean (over replicates) favours the same arm; tasks with one
  replicate also need |delta| >= 2 in every judge (judge noise is about +/-2). Otherwise unresolved.
- regression: every judge scores the candidate >= 5 points below the baseline.
- category: candidate outperforms if it has more wins than the baseline and no regression there;
  baseline outperforms if it has more wins or the candidate regresses; else no difference.
Treat any single run as a hypothesis; the per-task table is the evidence."""
import argparse, glob, json, os, statistics as st

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ap = argparse.ArgumentParser()
ap.add_argument("manifest"); ap.add_argument("--prefix", required=True)
ap.add_argument("--envs", nargs="+", required=True)
ap.add_argument("--judges", nargs="*", default=["claude-fable-5-2:fable52", "claude-fable-5-1:fable51"])
a = ap.parse_args()
A, B = a.envs[0], a.envs[1]
TAGS = [j.split(":", 1)[1] for j in a.judges]


def jl(p):
    try:
        return json.load(open(p))
    except Exception:
        return None


def judge(rid, tag):
    v, mp = jl(f"{ROOT}/evaluations/{rid}.cap-{tag}.json"), f"{ROOT}/runs/{rid}/blind-map-cap-{tag}.tsv"
    if not v or not os.path.exists(mp):
        return None
    m = dict(l.rstrip("\n").split("\t") for l in open(mp) if l.strip())
    s = {m[x["label"]]: x.get("overall") for x in v.get("arms", []) if x.get("label") in m}
    return s if A in s and B in s else None


rows = []
for line in open(a.manifest):
    p = line.split("#", 1)[0].split()
    if len(p) >= 3:
        rows.append((p[0], int(p[1]), p[2]))

mean = lambda x: st.mean(x) if x else None
out, cat, cost = [], {}, {A: [], B: []}
turns, fails = {A: [], B: []}, {A: 0, B: 0}
out.append(f"# Suite report: {os.path.basename(a.manifest)} (prefix {a.prefix})\n")
out.append(f"Baseline **{A}** vs candidate **{B}**. Delta = candidate minus baseline. Judges: {', '.join(TAGS)}.\n")
out.append("| category | task | n | grader A/B | " + " | ".join(f"{t} A/B (delta)" for t in TAGS) + " | outcome |")
out.append("|---|---|---|---|" + "---|" * len(TAGS) + "---|")
for task, planned, c in rows:
    jsc = {t: {A: [], B: []} for t in TAGS}; gr = {A: [], B: []}; n = 0
    for rd in sorted(glob.glob(f"{ROOT}/runs/{a.prefix}-{task}-r[0-9]*")):
        rid = os.path.basename(rd)
        if "." in rid:
            continue
        sc = {t: judge(rid, t) for t in TAGS}
        if not all(sc.values()):
            continue
        n += 1
        for t in TAGS:
            for x in (A, B):
                jsc[t][x].append(sc[t][x])
        g = jl(f"{ROOT}/evaluations/{rid}.grade.json") or {}
        for x in (A, B):
            if x in g:
                gr[x].append(g[x]["pct"])
            d = jl(f"{ROOT}/runs/{rid}/arms/{x}/output.json") or {}
            cost[x].append(d.get("total_cost_usd") or 0); turns[x].append(d.get("num_turns") or 0)
            fails[x] += os.path.exists(f"{ROOT}/runs/{rid}/arms/{x}/FAILED")
    k = cat.setdefault(c, {"B": 0, "A": 0, "un": 0, "reg": 0, "pend": 0, "tie": 0})
    if n == 0:
        k["pend"] += 1; o = "pending"; deltas = []
    else:
        deltas = [mean(jsc[t][B]) - mean(jsc[t][A]) for t in TAGS]
        if gr[A] and gr[B]:
            dg = mean(gr[B]) - mean(gr[A])
            o = "WIN candidate" if dg >= 5 else "WIN baseline" if dg <= -5 else "tie"
        else:
            thr = 2 if planned == 1 else 0
            if all(d > thr for d in deltas) or (thr == 0 and all(d > 0 for d in deltas)):
                o = "WIN candidate"
            elif all(d < -thr for d in deltas) or (thr == 0 and all(d < 0 for d in deltas)):
                o = "WIN baseline"
            else:
                o = "unresolved"
        if all(d <= -5 for d in deltas):
            o += " + REGRESSION"; k["reg"] += 1
        k["B" if o.startswith("WIN cand") else "A" if o.startswith("WIN base") else "tie" if o.startswith("tie") else "un"] += 1
    f = lambda x: "-" if x is None else f"{x:.0f}"
    gcell = f"{f(mean(gr[A]))}/{f(mean(gr[B]))}" if gr[A] else "-"
    jcells = [f"{f(mean(jsc[t][A]))}/{f(mean(jsc[t][B]))} ({deltas[i]:+.1f})" if deltas else "-" for i, t in enumerate(TAGS)]
    out.append(f"| {c} | {task} | {n}/{planned} | {gcell} | " + " | ".join(jcells) + f" | {o} |")

out.append("\n## Where each arm outperforms\n")
out.append("| category | candidate wins | baseline wins | ties | unresolved | candidate regressions | pending | verdict |")
out.append("|---|---|---|---|---|---|---|---|")
for c, k in cat.items():
    v = ("pending" if k["pend"] and not (k["A"] + k["B"] + k["un"] + k["tie"]) else
         f"{B} outperforms" if k["B"] > k["A"] and k["reg"] == 0 else
         f"{A} outperforms" if k["A"] > k["B"] or k["reg"] else "no difference")
    out.append(f"| {c} | {k['B']} | {k['A']} | {k['tie']} | {k['un']} | {k['reg']} | {k['pend']} | {v} |")
if cost[A] and cost[B]:
    out.append(f"\nCost per run: {A} ${mean(cost[A]):.3f} vs {B} ${mean(cost[B]):.3f} ({mean(cost[B]) / max(mean(cost[A]), 1e-9):.2f}x). "
               f"Turns: {mean(turns[A]):.1f} vs {mean(turns[B]):.1f}. Failed arms: {fails[A]} vs {fails[B]}.")
print("\n".join(out))
