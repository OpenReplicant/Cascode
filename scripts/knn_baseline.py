"""kNN baseline over System 2's train decisions (plan §2b, 2026-12-07): could the next action be copied from the
most similar past states? Offline, no keys. Leave-one-task-out: a state is predicted only from other tasks' steps.

Features: TF-IDF over word tokens of the tail of the transcript System 1 would see (`--tail` characters). The
prediction is the vote of the k nearest System 2 steps (cosine); confidence = the winning vote share. Reported:
action agreement with System 2 overall, for writes, and coverage/agreement at confidence thresholds (the gate a
cascade would use). Agreement with System 2 is not correctness: System 2 is the teacher here, not a grader.

  python scripts/knn_baseline.py --runs runs/t2-s2nim-train6-v3 runs/t2-pair-train6-v3 runs/t2-pair-train74 \\
      --out runs/knn-baseline-tau2
"""
from __future__ import annotations

import argparse, collections, glob, json, math, re
from pathlib import Path

WRITES = {"exchange_delivered_order_items", "return_delivered_order_items", "cancel_pending_order",
          "modify_pending_order_items", "modify_pending_order_address", "modify_pending_order_payment",
          "modify_user_address", "transfer_to_human_agents"}
TOKEN = re.compile(r"[a-z_]+|#w\d+|\d{3,}")


def steps(run_dirs, tail):
    for d in run_dirs:
        for f in sorted(glob.glob(f"{d}/traces/*.json")):
            t = json.loads(Path(f).read_text())
            seed = (t.get("episode") or {}).get("seed", 0)
            if seed < 1000:
                continue                                   # train only; test stays sealed
            for s in t["steps"]:
                if s.get("actor") == "s2" and s["verdict"] == "run":
                    text = s["state"]["observation"]["summary"][-tail:].lower()
                    yield {"task": (seed - 1000) % 74, "action": s["action"], "tokens": TOKEN.findall(text)}


def vectors(rows):
    df = collections.Counter(t for r in rows for t in set(r["tokens"]))
    n = len(rows)
    for r in rows:
        tf = collections.Counter(r["tokens"])
        v = {t: c * math.log((1 + n) / (1 + df[t])) for t, c in tf.items()}
        norm = math.sqrt(sum(x * x for x in v.values())) or 1.0
        r["v"] = {t: x / norm for t, x in v.items()}


def cos(a, b):
    if len(a) > len(b):
        a, b = b, a
    return sum(x * b.get(t, 0.0) for t, x in a.items())


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--runs", nargs="+", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--k", type=int, default=5)
    ap.add_argument("--tail", type=int, default=3000)
    a = ap.parse_args()
    rows = list(steps(a.runs, a.tail))
    vectors(rows)
    preds = []
    for r in rows:
        near = sorted(((cos(r["v"], o["v"]), o["action"]) for o in rows if o["task"] != r["task"]), reverse=True)[:a.k]
        votes = collections.Counter(act for _, act in near)
        act, n = votes.most_common(1)[0] if votes else (None, 0)
        preds.append({"task": r["task"], "truth": r["action"], "pred": act, "conf": n / max(len(near), 1)})
    acc = lambda ps: round(sum(p["pred"] == p["truth"] for p in ps) / max(len(ps), 1), 3)
    writes = [p for p in preds if p["truth"] in WRITES]
    gates = {}
    for th in (0.6, 0.8, 1.0):
        kept = [p for p in preds if p["conf"] >= th]
        kw = [p for p in kept if p["pred"] in WRITES]
        gates[str(th)] = {"coverage": round(len(kept) / max(len(preds), 1), 3), "agreement": acc(kept),
                          "predicted_writes": len(kw), "write_agreement": acc(kw)}
    s = {"steps": len(preds), "tasks": len({p["task"] for p in preds}), "k": a.k, "tail": a.tail,
         "agreement": acc(preds), "majority_class": round(collections.Counter(p["truth"] for p in preds)
                                                          .most_common(1)[0][1] / max(len(preds), 1), 3),
         "writes": len(writes), "write_agreement": acc(writes), "gates": gates,
         "by_action": {k: {"n": len(v), "agreement": acc(v)} for k, v in
                       sorted(collections.defaultdict(list, {t: [p for p in preds if p["truth"] == t]
                                                             for t in {p["truth"] for p in preds}}).items())},
         "runs": a.runs}
    out = Path(a.out); out.mkdir(parents=True, exist_ok=True)
    (out / "predictions.jsonl").write_text("".join(json.dumps(p) + "\n" for p in preds))
    (out / "summary.json").write_text(json.dumps(s, indent=1))
    print(json.dumps(s, indent=1))


if __name__ == "__main__":
    main()
