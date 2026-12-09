"""Fit the span classifier on dev and judge it once on test (harness-spec M9 step 3 item 20).

    .venv/bin/python scripts/span_classifier_eval.py --data ../graphboard/bench/data/pet-spacy \
        --embed-url http://127.0.0.1:1234 --embed-model text-embedding-embeddinggemma-300m --out runs/span-classifier-pet

Inputs, in the doclabel format (s1-specs/doclabel-format.md):
- `<data>/doclabel/corpus-{dev,test}.jsonl` and `ontology.json`;
- `gold.jsonl`, read by the evaluator only: dev gold to fit, test gold to report;
- optionally `<data>/decisions/decisions.jsonl`, the decision model's scores joined by id, used as features and as
  the comparison (the decision model alone, judged the same way).

Reports, for each error target (3% and 10% by default):
- the threshold chosen on out-of-fold dev scores, pooled and per situation, each through the same held-back test;
- on test: the held share, the wrong rate among the answers that ran, non-items caught, and typing accuracy on real
  items.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys
from collections import defaultdict
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from cascode.backends import span_classifier as sc          # noqa: E402
from cascode.calibration.fit import choose_threshold, isotonic, wilson_upper   # noqa: E402
from cascode.calibration.record import NEVER, held_back_bound   # noqa: E402


def load_split(data: Path, split: str) -> list[dict]:
    os.environ.update(CASCODE_DOCLABEL_CORPUS=str(data / "doclabel" / f"corpus-{split}.jsonl"),
                      CASCODE_DOCLABEL_ONTOLOGY=str(data / "doclabel" / "ontology.json"),
                      CASCODE_DOCLABEL_GOLD=str(data / "doclabel" / "gold.jsonl"))
    from cascode.envs import doclabel
    items = [dict(it) for it in doclabel.corpus_items()]
    raw = {}
    for line in open(data / "doclabel" / f"corpus-{split}.jsonl"):
        d = json.loads(line)
        for c in d["candidates"]:
            raw[(d["doc_id"], str(c["id"]))] = c
    for it in items:
        c = raw[(it["doc_id"], it["cand_id"])]
        it["features"], it["situation"] = c.get("features") or {}, c.get("situation") or ""
        it["gold"] = doclabel.gold_type(it)          # evaluator side: fit labels (dev) and report labels (test)
    return items


def gate(name: str, dev_scores, dev_wrong, dev_items, test_scores, test_wrong, test_items, target: float,
         per_situation: bool) -> dict:
    """Choose a threshold on dev the way calibration.record does (isotonic, scan, held-back bound by document) and
    apply it to test. Per situation: one gate per situation with enough labels, else the pooled gate."""
    def fit(rows_s, rows_w, rows_g):
        rows = [{"scores": {"s": s}, "wrong": w, "group": g} for s, w, g in zip(rows_s, rows_w, rows_g)]
        curve = isotonic(list(rows_s), [0.0 if w else 1.0 for w in rows_w])
        th = choose_threshold([curve(s) for s in rows_s], list(rows_w), target)
        hb = held_back_bound(rows, "s", target)
        ok = th.value < NEVER and hb["upper95"] <= target
        return curve, (th.value if ok else NEVER), hb
    pooled = fit(dev_scores, dev_wrong, [it["doc_id"] for it in dev_items])
    gates = {}
    if per_situation:
        by = defaultdict(list)
        for i, it in enumerate(dev_items):
            by[it["situation"]].append(i)
        for s, idx in by.items():
            if len(idx) >= 100:
                gates[s] = fit([dev_scores[i] for i in idx], [dev_wrong[i] for i in idx],
                               [dev_items[i]["doc_id"] for i in idx])
    ran = wrong = 0
    by_sit = defaultdict(lambda: [0, 0, 0])
    for s, w, it in zip(test_scores, test_wrong, test_items):
        curve, th, _ = gates.get(it["situation"], pooled)
        go = curve(s) >= th
        ran += go
        wrong += go and w
        b = by_sit[it["situation"]]
        b[0] += 1; b[1] += go; b[2] += go and w
    n = len(test_items)
    return {"name": name, "target": target, "per_situation": per_situation,
            "dev_threshold_pooled": None if pooled[1] >= NEVER else round(pooled[1], 4),
            "dev_held_back": {"upper95": round(pooled[2]["upper95"], 4), "n": pooled[2]["n"]},
            "situations_with_own_gate": {s: {"threshold": None if g[1] >= NEVER else round(g[1], 4),
                                             "held_back_upper95": round(g[2]["upper95"], 4), "held_back_n": g[2]["n"]}
                                         for s, g in sorted(gates.items())},
            "test_held_share": round(1 - ran / n, 4), "test_ran": ran, "test_wrong_among_ran": wrong,
            "test_wrong_rate_among_ran": round(wrong / ran, 4) if ran else None,
            "test_wrong_upper95": round(wilson_upper(wrong, ran), 4) if ran else None,
            "test_by_situation": {s: {"n": v[0], "ran": v[1], "wrong": v[2]} for s, v in sorted(by_sit.items())}}


def quality(pred: list[str], items: list[dict]) -> dict:
    nones = [i for i, it in enumerate(items) if it["gold"] == sc.NONE]
    real = [i for i, it in enumerate(items) if it["gold"] != sc.NONE]
    return {"accuracy": round(sum(pred[i] == items[i]["gold"] for i in range(len(items))) / len(items), 4),
            "non_items_caught": f"{sum(pred[i] == sc.NONE for i in nones)}/{len(nones)}",
            "non_items_caught_rate": round(sum(pred[i] == sc.NONE for i in nones) / max(len(nones), 1), 4),
            "typing_on_real_items": round(sum(pred[i] == items[i]["gold"] for i in real) / max(len(real), 1), 4)}


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", required=True)
    ap.add_argument("--embed-url", default="http://127.0.0.1:1234")
    ap.add_argument("--embed-model", default="text-embedding-embeddinggemma-300m")
    ap.add_argument("--embed-provider", default="lmstudio")
    ap.add_argument("--no-decider-scores", action="store_true", help="leave the decision model's scores out")
    ap.add_argument("--targets", default="0.03,0.10")
    ap.add_argument("--out", required=True)
    a = ap.parse_args(argv)
    data, out = Path(a.data), Path(a.out)
    out.mkdir(parents=True, exist_ok=True)

    dev, test = load_split(data, "dev"), load_split(data, "test")
    ont = json.loads((data / "doclabel" / "ontology.json").read_text())["types"]
    classes = list(ont) + [sc.NONE]
    cix = {c: i for i, c in enumerate(classes)}

    dec = {}
    dpath = data / "decisions" / "decisions.jsonl"
    if dpath.exists():
        for line in open(dpath):
            d = json.loads(line)
            dec[d["id"]] = d
    for it in dev + test:
        d = dec.get(f"{it['doc_id']}#{it['cand_id']}")
        it["decision"] = d
        it["scores"] = None if (a.no_decider_scores or d is None) else d["scores"]
    joined = sum(it["decision"] is not None for it in dev + test)

    emb = sc.Embedder(a.embed_url, a.embed_model, cache_dir="runs/embeddings-cache", provider=a.embed_provider)
    E = {}
    for name, items in (("dev", dev), ("test", test)):
        E[name] = (emb.embed([it["span"] for it in items]), emb.embed([sc.mark(it) for it in items]))

    y_dev = np.array([cix[it["gold"]] for it in dev])
    P_oof = sc.out_of_fold(dev, y_dev, E["dev"], len(classes))
    fz, model = sc.fit_full(dev, y_dev, E["dev"], len(classes))
    P_test = model.predict_proba(fz.transform(test, *E["test"]))

    def answers(P, items):
        pred = [classes[i] for i in P.argmax(1)]
        return pred, [float(p) for p in P.max(1)], [p != it["gold"] for p, it in zip(pred, items)]
    oof_pred, oof_s, oof_w = answers(P_oof, dev)
    t_pred, t_s, t_w = answers(P_test, test)

    corpus_sha = hashlib.sha256(b"".join((data / "doclabel" / f"corpus-{s}.jsonl").read_bytes()
                                         for s in ("dev", "test"))).hexdigest()
    report = {"bound_to": sc.bound_to(emb.name, corpus_sha, classes), "embedder": emb.name,
              "decider_scores_used": not a.no_decider_scores, "decisions_joined": joined,
              "n": {"dev": len(dev), "test": len(test)},
              "classifier": {"dev_out_of_fold": quality(oof_pred, dev), "test": quality(t_pred, test)},
              "gates": []}

    # the decision model alone, judged the same way (its own labels; score = best type's yes/no probability)
    have = [it for it in test if it["decision"]] and all(it["decision"] for it in dev + test)
    for target in [float(x) for x in a.targets.split(",")]:
        for per in (False, True):
            report["gates"].append(gate("span-classifier", oof_s, oof_w, dev, t_s, t_w, test, target, per))
            if have:
                ds = [it["decision"]["scores"]["confidence"] for it in dev]
                dw = [it["decision"]["label"] == "wrong" for it in dev]
                ts = [it["decision"]["scores"]["confidence"] for it in test]
                tw = [it["decision"]["label"] == "wrong" for it in test]
                report["gates"].append(gate("decision-model-alone", ds, dw, dev, ts, tw, test, target, per))
    if have:
        tw = [it["decision"]["label"] != "wrong" for it in test]
        report["decision_model_alone_test_accuracy_at_0.5"] = round(sum(tw) / len(tw), 4)
    (out / "report.json").write_text(json.dumps(report, indent=1) + "\n")
    with open(out / "test_predictions.jsonl", "w") as f:
        for it, p, s in zip(test, t_pred, t_s):
            f.write(json.dumps({"id": f"{it['doc_id']}#{it['cand_id']}", "situation": it["situation"],
                                "type": p, "score": round(s, 6), "embedder": emb.name}) + "\n")
    with open(out / "dev_oof_predictions.jsonl", "w") as f:      # evidence for a generator (plan §2e); out of fold
        for it, p, s in zip(dev, oof_pred, oof_s):
            f.write(json.dumps({"id": f"{it['doc_id']}#{it['cand_id']}", "situation": it["situation"],
                                "type": p, "score": round(s, 6), "embedder": emb.name}) + "\n")
    print(json.dumps({k: report[k] for k in ("embedder", "n", "classifier")}, indent=1))
    for g in report["gates"]:
        print(f"{g['name']:22s} target {g['target']:.2f} per_situation={g['per_situation']!s:5s} "
              f"held {g['test_held_share']:.3f}  wrong among ran {g['test_wrong_among_ran']}/{g['test_ran']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
