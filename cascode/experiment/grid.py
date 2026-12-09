"""The experiment (harness-spec §10, M4): arms × a threshold grid on the same seeds.

A grid point `t` sets the gate threshold of every action risk level (read, write, destructive) to `t`;
`finish`, risk floors, approvals, budgets and audits stay the host policy's. `s2_only` does not use the
gate, so it runs once and is reported at every point.

Layout under `out/`:
    policies/t<t>.yaml           the host policy of each point
    <arm>/t<t>/                  one run_arm output (traces, evaluator/outcomes.jsonl, labels.jsonl, summary.json)
    report.json, report.md, curve.csv

Per (arm, point): success rate with a paired-bootstrap 95% CI over seeds, mean and median cost per
episode (System 1 tokens × price + System 2 billed cost), mean wall time per episode, handoffs and
System 2 calls per episode, escalation rate (episodes where System 1 chose escalate), confident errors
(System 1 steps that ran and were labelled wrong by the oracle), s2_invalid rate. McNemar (exact) on
success, paired by seed, for each pair arm against s1_only and s2_only at the same point.
"""
from __future__ import annotations

import csv
import json
import math
import random
import statistics
from pathlib import Path

import yaml

from ..evaluator.labeler import label_run_dir
from .runner import HOST_POLICY, SEALED, run_arm

ARMS = ("s1_only", "s2_only", "pair_step", "pair_hint")
COLUMNS = ["arm", "threshold", "episodes", "success_rate", "success_ci_lo", "success_ci_hi", "cost_mean_usd",
           "cost_median_usd", "wall_s_mean", "handoffs_per_episode", "s2_calls_per_episode", "escalation_rate",
           "confident_errors", "confident_errors_per_episode", "s2_invalid_rate"]


def _tag(t: float) -> str:
    return f"t{t:.3f}"


def point_policy(base: dict, t: float) -> dict:
    d = json.loads(json.dumps(base))
    th = dict(d.get("thresholds") or {})
    th.update(read=t, write=t, destructive=t)
    th.setdefault("finish", 0.5)
    d["thresholds"] = th
    return d


def run_grid(arms: list[str], seeds: list[int], grid: list[float], out: str | Path, *,
             host_policy: str | Path = HOST_POLICY, calibrate_from: list[str | Path] | None = None,
             min_labels: int = 200, **run_kw) -> dict:
    """`calibrate_from` given: the grid is target errors ε, not thresholds. Each point fits a calibration
    from those labelled dev runs with ε for read, write and destructive (`calibration/eps<ε>.json`) and
    runs the arms under it with the host policy's own thresholds; a risk level with fewer than
    `min_labels` labels keeps the host threshold at every point."""
    if calibrate_from:
        return _run_eps_grid(arms, seeds, grid, Path(out), host_policy, [Path(d) for d in calibrate_from],
                             min_labels, run_kw)
    out = Path(out)
    (out / "policies").mkdir(parents=True, exist_ok=True)
    base = yaml.safe_load(Path(host_policy).read_text()) or {}
    from ..skill.loader import load
    from .runner import DEFAULT_SKILL
    skill = load(run_kw.get("skill_dir", DEFAULT_SKILL))
    risk = {n: a["risk"] for n, a in json.loads(SEALED.read_text())["actions"].items()}
    dirs: dict[tuple[str, float], Path] = {}
    s2_dir = None
    for t in grid:
        hp = out / "policies" / f"{_tag(t)}.yaml"
        hp.write_text(yaml.safe_dump(point_policy(base, t), sort_keys=False))
        for arm in arms:
            if arm == "s2_only":
                if s2_dir is None:
                    s2_dir = out / "s2_only" / "any"
                    run_arm("s2_only", seeds, s2_dir, host_policy=hp, **run_kw)
                    label_run_dir(s2_dir, skill.space, risk)
                dirs[(arm, t)] = s2_dir
                continue
            d = out / arm / _tag(t)
            run_arm(arm, seeds, d, host_policy=hp, **run_kw)
            label_run_dir(d, skill.space, risk)
            dirs[(arm, t)] = d
    return report(dirs, out, arms, grid, seeds, meta={"host_policy": str(host_policy),
                                                      **{k: str(v) for k, v in run_kw.items()}})


def _run_eps_grid(arms, seeds, grid, out: Path, host_policy, dev_dirs, min_labels, run_kw) -> dict:
    from ..calibration import record as calrec
    from ..loop.host import HostPolicy
    from ..skill.loader import load
    from .runner import DEFAULT_SKILL, bound_to
    skill = load(run_kw.get("skill_dir", DEFAULT_SKILL))
    risk = {n: a["risk"] for n, a in json.loads(SEALED.read_text())["actions"].items()}
    space = HostPolicy.load(host_policy).apply(skill.space)
    rows = calrec.labelled_decisions(dev_dirs, space)
    sm = json.loads((dev_dirs[0] / "summary.json").read_text())
    bt = bound_to(skill, sm["binding"], sm.get("s1_model_id") or sm["s1_model"], sm.get("observer_sha256"), (sm.get("cascade") or {}).get("hash"))
    (out / "calibration").mkdir(parents=True, exist_ok=True)
    dirs, s2_dir, cals = {}, None, {}
    for eps in grid:
        cal = calrec.build(rows, bt, targets={"read": eps, "write": eps, "destructive": eps}, min_labels=min_labels)
        cp = calrec.write(cal, out / "calibration" / f"eps{eps:g}.json")
        cals[eps] = {"calibration_id": cal.calibration_id, "score": cal.score,
                     "thresholds": {k: v.model_dump() for k, v in cal.thresholds.items()},
                     "n_labels": {k: v.n_labels for k, v in cal.per_risk.items()}}
        for arm in arms:
            if arm == "s2_only":
                if s2_dir is None:
                    s2_dir = out / "s2_only" / "any"
                    run_arm("s2_only", seeds, s2_dir, host_policy=host_policy, **run_kw)
                    label_run_dir(s2_dir, skill.space, risk)
                dirs[(arm, eps)] = s2_dir
                continue
            d = out / arm / f"eps{eps:g}"
            run_arm(arm, seeds, d, host_policy=host_policy, **{**run_kw, "calibration": cp})
            label_run_dir(d, skill.space, risk)
            dirs[(arm, eps)] = d
    return report(dirs, out, arms, grid, seeds, meta={"sweep": "epsilon", "host_policy": str(host_policy),
                                                      "calibrate_from": [str(d) for d in dev_dirs],
                                                      "calibrations": {f"{k:g}": v for k, v in cals.items()},
                                                      **{k: str(v) for k, v in run_kw.items()}})


# ---------------------------------------------------------------- metrics

def _load(d: Path) -> tuple[dict[int, dict], dict[int, dict], dict]:
    traces = {}
    for p in (d / "traces").glob("*.json"):
        t = json.loads(p.read_text())
        traces[t["episode"]["seed"]] = t
    outcomes = {o["seed"]: o for o in map(json.loads, (d / "evaluator" / "outcomes.jsonl").read_text().splitlines())}
    labels = {}
    lp = d / "evaluator" / "labels.jsonl"
    if lp.is_file():
        for lab in map(json.loads, lp.read_text().splitlines()):
            if lab["source"] == "oracle":
                labels[(lab["run_id"], lab["step"])] = lab["label"]
    return traces, outcomes, labels


def bootstrap_ci(xs: list[float], n: int = 2000, seed: int = 0) -> tuple[float, float]:
    if not xs:
        return (0.0, 0.0)
    rng = random.Random(seed)
    k = len(xs)
    means = sorted(sum(xs[rng.randrange(k)] for _ in range(k)) / k for _ in range(n))
    return means[int(0.025 * n)], means[int(0.975 * n) - 1]


def mcnemar(a: dict[int, bool], b: dict[int, bool]) -> dict:
    """Exact two-sided McNemar on seeds both arms ran: b01 = a only, b10 = b only."""
    seeds = sorted(set(a) & set(b))
    only_a = sum(a[s] and not b[s] for s in seeds)
    only_b = sum(b[s] and not a[s] for s in seeds)
    n = only_a + only_b
    if n == 0:
        p = 1.0
    else:
        k = min(only_a, only_b)
        p = min(1.0, 2 * sum(math.comb(n, i) for i in range(k + 1)) / 2 ** n)
    return {"n": len(seeds), "only_a": only_a, "only_b": only_b, "p": round(p, 6)}


def metrics(d: Path, arm: str, t: float) -> tuple[dict, dict[int, bool]]:
    traces, outcomes, labels = _load(d)
    seeds = sorted(outcomes)
    succ = {s: bool(outcomes[s]["success"]) for s in seeds}
    cost = [traces[s]["cost"]["s1_usd"] + traces[s]["cost"]["s2_usd"] for s in seeds]
    wall = [(traces[s]["finished_at"] or traces[s]["started_at"]) - traces[s]["started_at"] for s in seeds]
    handoffs = [len(traces[s].get("handoffs") or []) for s in seeds]
    s2_calls = [sum(1 for h in traces[s].get("handoffs") or [] if h.get("response_mode") != "none") for s in seeds]
    escal = [any(st.get("actor") == "s1" and st["verdict"] == "escalate" for st in traces[s]["steps"]) for s in seeds]
    conf_err = sum(1 for s in seeds for i, st in enumerate(traces[s]["steps"])
                   if st.get("actor") == "s1" and st["verdict"] == "run"
                   and labels.get((traces[s]["run_id"], i)) == "wrong")
    invalid = [traces[s]["reason"] == "s2_invalid" for s in seeds]
    n = len(seeds)
    lo, hi = bootstrap_ci([float(succ[s]) for s in seeds])
    row = {"arm": arm, "threshold": t, "episodes": n, "success_rate": round(sum(succ.values()) / n, 4) if n else 0.0,
           "success_ci_lo": round(lo, 4), "success_ci_hi": round(hi, 4),
           "cost_mean_usd": round(statistics.fmean(cost), 9) if n else 0.0,
           "cost_median_usd": round(statistics.median(cost), 9) if n else 0.0,
           "wall_s_mean": round(statistics.fmean(wall), 4) if n else 0.0,
           "handoffs_per_episode": round(sum(handoffs) / n, 4) if n else 0.0,
           "s2_calls_per_episode": round(sum(s2_calls) / n, 4) if n else 0.0,
           "escalation_rate": round(sum(escal) / n, 4) if n else 0.0,
           "confident_errors": conf_err, "confident_errors_per_episode": round(conf_err / n, 4) if n else 0.0,
           "s2_invalid_rate": round(sum(invalid) / n, 4) if n else 0.0}
    return row, succ


def report(dirs: dict[tuple[str, float], Path], out: Path, arms: list[str], grid: list[float], seeds: list[int],
           meta: dict | None = None) -> dict:
    rows, succ = [], {}
    for t in grid:
        for arm in arms:
            row, s = metrics(dirs[(arm, t)], arm, t)
            rows.append(row)
            succ[(arm, t)] = s
    tests = []
    for t in grid:
        for arm in arms:
            if arm in ("pair_step", "pair_hint"):
                for other in ("s1_only", "s2_only"):
                    if other in arms:
                        tests.append({"threshold": t, "a": arm, "b": other, **mcnemar(succ[(arm, t)], succ[(other, t)])})
    rep = {"meta": {**(meta or {}), "arms": list(arms), "grid": list(grid), "seeds": [min(seeds), max(seeds), len(seeds)]},
           "rows": rows, "mcnemar": tests}
    (out / "report.json").write_text(json.dumps(rep, indent=1))
    with (out / "curve.csv").open("w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=COLUMNS)
        w.writeheader()
        w.writerows(rows)
    (out / "report.md").write_text(markdown(rep))
    return rep


def markdown(rep: dict) -> str:
    head = ["arm", "ε" if rep["meta"].get("sweep") == "epsilon" else "t", "success (95% CI)", "cost/ep mean (median) $", "wall s/ep", "handoffs/ep", "S2 calls/ep",
            "escalation", "confident errors", "s2_invalid"]
    lines = ["| " + " | ".join(head) + " |", "|" + "---|" * len(head)]
    for r in rep["rows"]:
        lines.append("| " + " | ".join([
            r["arm"], f"{r['threshold']:g}",
            f"{r['success_rate']:.2f} ({r['success_ci_lo']:.2f}-{r['success_ci_hi']:.2f})",
            f"{r['cost_mean_usd']:.6f} ({r['cost_median_usd']:.6f})", f"{r['wall_s_mean']:.2f}",
            f"{r['handoffs_per_episode']:.2f}", f"{r['s2_calls_per_episode']:.2f}", f"{r['escalation_rate']:.2f}",
            str(r["confident_errors"]), f"{r['s2_invalid_rate']:.2f}"]) + " |")
    lines += ["", "McNemar (exact, paired by seed) on success:", "",
              "| " + ("ε" if rep["meta"].get("sweep") == "epsilon" else "t") + " | a | b | a only | b only | p |", "|---|---|---|---|---|---|"]
    for m in rep["mcnemar"]:
        lines.append(f"| {m['threshold']:g} | {m['a']} | {m['b']} | {m['only_a']} | {m['only_b']} | {m['p']:.4f} |")
    m = rep["meta"]
    if m.get("calibrations"):
        lines += ["", "Calibrated thresholds per point (risk levels without one use the host threshold):", ""]
        for eps, c in m["calibrations"].items():
            th = ", ".join(f"{k} {v['value']:g} (coverage {v['coverage']:.2f})" for k, v in c["thresholds"].items()) or "none"
            lines.append(f"- ε {eps}: score `{c['score']}`; {th}; labels {c['n_labels']}")
    return (f"# Experiment: {', '.join(m['arms'])} over {m['seeds'][2]} seeds ({m['seeds'][0]}-{m['seeds'][1]})\n\n"
            + "\n".join(lines) + "\n")
