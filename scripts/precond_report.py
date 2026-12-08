"""Preconditions report (tau2-retail Changes 17): who answered each `<action>__requires__<name>` question (graph or
decider), how often a likely "no" refused the step, and how refusals relate to task success. Offline, no keys.

Reads a run's traces (the agent side) and, separately, its sealed `evaluator/outcomes.jsonl` for success. This is
analysis after the run: nothing here reaches a decision state, packet or prompt.

  python scripts/precond_report.py runs/t2-pair-flash-precond-train74 [--json out.json]
"""
from __future__ import annotations

import argparse, collections, glob, json
from pathlib import Path

REQ = "__requires__"


def report(run: Path, threshold_default: float = 0.9) -> dict:
    outcomes = {}
    op = run / "evaluator" / "outcomes.jsonl"
    if op.exists():
        for line in op.read_text().splitlines():
            if line.strip():
                o = json.loads(line)
                outcomes[o["run_id"]] = bool(o.get("success"))

    per_q = collections.defaultdict(lambda: collections.Counter())   # requires name -> counters
    per_ep = {}
    for f in sorted(glob.glob(str(run / "traces" / "*.json"))):
        d = json.loads(Path(f).read_text())
        rid = d.get("run_id") or Path(f).stem
        ep = collections.Counter()
        for s in d.get("steps") or []:
            req = {k: a for k, a in (s.get("answers") or {}).items() if REQ in k and isinstance(a, dict)}
            if not req:
                continue
            ep["asked_steps"] += 1
            thr = s.get("threshold") or threshold_default
            refused = s.get("verdict") == "refused"
            blocked_by = []
            for k, a in req.items():
                name = k.split(REQ, 1)[1]
                c = per_q[name]
                src = a.get("source") or "decider"
                p = a.get("noul")
                c[f"asked_{src}"] += 1
                if p is not None and p < thr:
                    c[f"no_{src}"] += 1
                    blocked_by.append(name)
            if refused:
                ep["refused"] += 1
                if blocked_by:
                    ep["refused_by_requires"] += 1
                    for name in blocked_by:
                        per_q[name]["refused_steps"] += 1
            elif s.get("result") is not None:
                ep["ran"] += 1
        per_ep[rid] = {**ep, "success": outcomes.get(rid)}

    def rate(eps):
        known = [e for e in eps if e["success"] is not None]
        return f"{sum(e['success'] for e in known)}/{len(known)}" if known else "-"

    with_ref = [e for e in per_ep.values() if e.get("refused_by_requires")]
    without = [e for e in per_ep.values() if e.get("asked_steps") and not e.get("refused_by_requires")]
    never = [e for e in per_ep.values() if not e.get("asked_steps")]
    return {
        "run": str(run), "episodes": len(per_ep),
        "per_requires": {k: dict(v) for k, v in sorted(per_q.items())},
        "graph_answers": sum(v["asked_graph"] for v in per_q.values()),
        "decider_answers": sum(v["asked_decider"] for v in per_q.values()),
        "steps_refused_by_requires": sum(e.get("refused_by_requires", 0) for e in per_ep.values()),
        "success": {"episodes_with_a_requires_refusal": rate(with_ref),
                    "asked_but_never_refused": rate(without),
                    "never_asked": rate(never)},
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("run", type=Path)
    ap.add_argument("--json", type=Path)
    a = ap.parse_args()
    r = report(a.run)
    print(f"{r['run']}: {r['episodes']} episodes; graph answers {r['graph_answers']}, decider {r['decider_answers']}; "
          f"steps refused by a precondition {r['steps_refused_by_requires']}")
    print(f"{'requires':<14}{'graph':>7}{'g:no':>6}{'decider':>9}{'d:no':>6}{'refused':>9}")
    for name, c in r["per_requires"].items():
        print(f"{name:<14}{c.get('asked_graph', 0):>7}{c.get('no_graph', 0):>6}{c.get('asked_decider', 0):>9}"
              f"{c.get('no_decider', 0):>6}{c.get('refused_steps', 0):>9}")
    print("success:", ", ".join(f"{k} {v}" for k, v in r["success"].items()))
    if a.json:
        a.json.write_text(json.dumps(r, indent=1))


if __name__ == "__main__":
    main()
