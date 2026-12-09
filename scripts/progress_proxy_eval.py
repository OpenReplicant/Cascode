"""Does a cheap distance track progress? Test progress proxies against the search oracle on recorded BabyAI runs
(plan §2d "Reward as a module"; harness-spec M9 step 3 item 23). Offline: no System 1 or System 2 calls, local
embeddings only.

Each recorded episode is replayed from its seed. At every step the oracle gives the true remaining distance d (BFS).
The proxies, each a "distance to the goal" from the state the agent saw:
- `embed_mission`: cosine distance between the embedded state text and the embedded mission text;
- `learned_steps`: steps-to-go regressed from embeddings of state and mission. The target is hindsight steps remaining
  in successful episodes (experience, no oracle). Cross-fit by seed (half the seeds fit, the other half scored, both
  ways);
- `structured`: the grid distance |right| + |forward| to the mission's object when it is in view, else a constant
  (a stand-in for reasoning on a map);
- `oracle`: the oracle distance itself, the ceiling.

Measures:
- Spearman correlation with d, pooled over steps, and the mean within episodes;
- AUROC of the change in the proxy (a decrease = progress) for the oracle's optimal against wrong step labels;
- a stall monitor: no decrease in the proxy over the last k steps, scored against the oracle's own stall (d not
  decreased over k steps). Precision, recall and F1, on all runs and on Flash alone.
"""
from __future__ import annotations

import argparse
import glob
import json
import re
import sys
from collections import defaultdict
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from cascode.backends.span_classifier import Embedder     # noqa: E402
from cascode.envs.babyai import BabyAIEnv                  # noqa: E402
from cascode.evaluator import babyai_oracle as bo           # noqa: E402

COLOURS = ("red", "green", "blue", "purple", "yellow", "grey")
TYPES = ("key", "ball", "box", "door")


def state_text(obs: dict) -> str:
    """What the agent saw, without the mission line (else every state shares the mission's words)."""
    summary = obs.get("summary") or ""
    return "\n".join(line for line in summary.splitlines() if not line.startswith("Mission:")) or "nothing in view"


def structured(obs: dict, mission: str, far: float = 20.0) -> float:
    want_c = [c for c in COLOURS if c in mission]
    want_t = [t for t in TYPES if t in mission]
    best = far
    for o in obs.get("objects") or []:
        if (not want_c or o.get("colour") in want_c) and (not want_t or o.get("type") in want_t):
            best = min(best, abs(int(o.get("right", 0))) + abs(int(o.get("forward", 0))))
    return best


def replay(trace: dict) -> list[dict]:
    """One row per recorded step: the state seen, the oracle distance before the step, and whether it executed."""
    env = BabyAIEnv(trace["episode"]["seed"])
    rows = []
    for i, st in enumerate(trace["steps"]):
        obs = (st.get("state") or {}).get("observation")
        obs = json.loads(obs) if isinstance(obs, str) else (obs or {})
        rows.append({"seed": trace["episode"]["seed"], "run": trace["run_id"], "i": i, "obs": obs,
                     "mission": obs.get("mission") or (st.get("state") or {}).get("goal") or "",
                     "d": bo.distance(env), "executed": st["verdict"] == "run" and st.get("result") is not None,
                     "action": st["action"]})
        if rows[-1]["executed"]:
            env.execute(st["action"], {})
    return rows


def spearman(a, b) -> float:
    ra, rb = np.argsort(np.argsort(a)), np.argsort(np.argsort(b))
    return float(np.corrcoef(ra, rb)[0, 1]) if len(a) > 2 and np.std(ra) and np.std(rb) else float("nan")


def auroc(pos, neg) -> float:
    pos, neg = np.asarray(pos, float), np.asarray(neg, float)
    if not len(pos) or not len(neg):
        return float("nan")
    allv = np.concatenate([pos, neg])
    ranks = np.argsort(np.argsort(allv, kind="mergesort"), kind="mergesort") + 1.0
    for v in np.unique(allv):                          # average ranks for ties
        m = allv == v
        ranks[m] = ranks[m].mean()
    return float((ranks[:len(pos)].sum() - len(pos) * (len(pos) + 1) / 2) / (len(pos) * len(neg)))


def ridge(X, y, lam=1.0):
    Xb = np.hstack([X, np.ones((len(X), 1))])
    return np.linalg.solve(Xb.T @ Xb + lam * np.eye(Xb.shape[1]), Xb.T @ y)


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--runs", nargs="+", default=sorted(glob.glob("runs/m9-babyai-*-test")))
    ap.add_argument("--embed-url", default="http://127.0.0.1:1234")
    ap.add_argument("--embed-model", default="text-embedding-embeddinggemma-300m")
    ap.add_argument("--k", type=int, default=4)
    ap.add_argument("--out", default="runs/progress-proxy-babyai")
    a = ap.parse_args(argv)
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)

    episodes = []                                      # (run dir, labels, rows)
    for rd in a.runs:
        labels = {}
        lp = Path(rd) / "evaluator" / "labels.jsonl"
        if lp.exists():
            for line in open(lp):
                x = json.loads(line)
                labels[(x["run_id"], x["step"])] = x["label"]
        success = {}
        op = Path(rd) / "evaluator" / "outcomes.jsonl"
        if op.exists():
            for line in open(op):
                x = json.loads(line)
                success[x["run_id"]] = bool(x.get("success", x.get("goal_met")))
        for tp in sorted(glob.glob(f"{rd}/traces/*.json")):
            t = json.load(open(tp))
            rows = replay(t)
            for r in rows:
                r["label"] = labels.get((r["run"], r["i"]))
            episodes.append({"dir": Path(rd).name, "run": t["run_id"], "success": success.get(t["run_id"]), "rows": rows})
    allrows = [r for e in episodes for r in e["rows"]]
    print(f"{len(episodes)} episodes, {len(allrows)} steps from {len(a.runs)} runs", file=sys.stderr)

    emb = Embedder(a.embed_url, a.embed_model, cache_dir="runs/embeddings-cache")
    S = emb.embed([state_text(r["obs"]) for r in allrows])
    M = emb.embed([r["mission"] for r in allrows])
    for r, s, m in zip(allrows, S, M):
        r["p_embed_mission"] = float(1.0 - s @ m)
        r["p_structured"] = structured(r["obs"], r["mission"])
        r["p_oracle"] = float(r["d"]) if r["d"] is not None else np.nan

    # learned steps-to-go from experience: hindsight targets in successful episodes, cross-fit by seed parity
    X = np.hstack([S, M, S * M]).astype(np.float64)
    idx = {id(r): i for i, r in enumerate(allrows)}
    for half in (0, 1):
        fit_rows, fit_y = [], []
        for e in episodes:
            if e["success"] and e["rows"][0]["seed"] % 2 != half:
                ex = [r for r in e["rows"] if r["executed"]]
                for j, r in enumerate(ex):
                    fit_rows.append(idx[id(r)])
                    fit_y.append(len(ex) - j)
        w = ridge(X[fit_rows], np.asarray(fit_y, float), lam=10.0)
        for r in allrows:
            if r["seed"] % 2 == half:
                r["p_learned_steps"] = float(np.hstack([X[idx[id(r)]], 1.0]) @ w)

    proxies = ["embed_mission", "learned_steps", "structured", "oracle"]
    report = {"embedder": emb.name, "episodes": len(episodes), "steps": len(allrows), "k": a.k, "proxies": {}}
    for p in proxies:
        key = f"p_{p}"
        ok = [r for r in allrows if r["d"] is not None and not np.isnan(r[key])]
        rho = spearman([r[key] for r in ok], [r["d"] for r in ok])
        per_ep = []
        for e in episodes:
            er = [r for r in e["rows"] if r["d"] is not None]
            if len(er) >= 5 and len({r["d"] for r in er}) > 1:
                v = spearman([r[key] for r in er], [r["d"] for r in er])
                if not np.isnan(v):
                    per_ep.append(v)
        # progress of an executed step: proxy before minus proxy at the next recorded step
        pos, neg = [], []
        for e in episodes:
            rows = e["rows"]
            for r, nxt in zip(rows, rows[1:]):
                if r["executed"] and r["label"] in ("optimal", "wrong"):
                    (pos if r["label"] == "optimal" else neg).append(r[key] - nxt[key])
        # stall monitor against the oracle's own stall, per run dir group
        def stall(rows_by_ep):
            tp = fp = fn = 0
            for rows in rows_by_ep:
                ex = [r for r in rows if r["executed"] and r["d"] is not None]
                for t in range(a.k, len(ex)):
                    win = ex[t - a.k:t]
                    true = ex[t]["d"] >= min(r["d"] for r in win)
                    flag = ex[t][key] >= min(r[key] for r in win) - 1e-6
                    tp += true and flag
                    fp += flag and not true
                    fn += true and not flag
            pr = tp / (tp + fp) if tp + fp else float("nan")
            rc = tp / (tp + fn) if tp + fn else float("nan")
            return {"precision": round(pr, 3), "recall": round(rc, 3),
                    "f1": round(2 * pr * rc / (pr + rc), 3) if pr + rc else float("nan"), "true_stalls": tp + fn}
        report["proxies"][p] = {
            "spearman_pooled": round(rho, 3), "spearman_within_episode_mean": round(float(np.mean(per_ep)), 3),
            "auroc_progress_optimal_vs_wrong": round(auroc(pos, neg), 3), "n_optimal": len(pos), "n_wrong": len(neg),
            "stall_all_runs": stall([e["rows"] for e in episodes]),
            "stall_flash_alone": stall([e["rows"] for e in episodes if e["dir"] == "m9-babyai-flash-test"]),
        }
    (out / "report.json").write_text(json.dumps(report, indent=1) + "\n")
    print(json.dumps(report, indent=1))
    return 0


if __name__ == "__main__":
    sys.exit(main())
