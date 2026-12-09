#!/usr/bin/env python3
"""Offline replay of the headline curve on PET: System 2 call rate over episodes as the cascade learns (plan §2c, §6a).

    .venv/bin/python scripts/curve_pet.py PET_DIR OUT [--seed N] [--window N]

PET_DIR is graphboard's `bench/data/pet` (recorded decision-model answers in choice.jsonl, the doclabel corpus and gold in
doclabel/). Nothing is live. System 1 is the *recorded* decision model; **System 2 is an ideal teacher that answers the gold
type**, so the curve is the best case of the teaching: it shows how fast the cheap tiers take over, not what a real System 2
would get wrong. Gold reaches only that teacher and the final scoring, never a decision. The same stream runs twice: the model
alone behind its calibrated gate (arm `model`), and a cascade of cache, kNN and model routed by a ledger (arm `cascade`): a
tier is asked only once the ledger shows its own error within `--ledger-target` on `--min-n` graded answers (a `Shadow` scaffold
asks every tier on every span so that evidence can be collected), each arm over a fresh store. The gate is calibrated on the dev documents (their recorded answers graded by gold, as `cascode calibrate` does) and the
curve runs over the test documents' spans in a seeded shuffle.
"""
from __future__ import annotations

import argparse
import json
import os
import random
import sys
import tempfile
from collections import Counter
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO))


def candidates(pet: Path, split: str, kind: str = "headline"):
    out = []
    for name in (f"corpus-{split}-{kind}.jsonl",):
        for line in (pet / "doclabel" / name).read_text().splitlines():
            doc = json.loads(line)
            for c in doc["candidates"]:
                out.append({"id": c["id"], "doc_id": doc["doc_id"], "line_no": c["line"], "line": doc["lines"][c["line"]],
                            "start": c["start"], "end": c["end"], "span": doc["lines"][c["line"]][c["start"]:c["end"]]})
    return out


VECTORS: dict = {}


def marked(it: dict, what: str = "marked") -> str:
    line, span = it["line"], it["span"]
    if what == "span":
        return span
    i = line.find(span)
    return f"{line[:i]}[[{span}]]{line[i + len(span):]}"


def load_vectors(items: list[dict], url: str, model: str, cache: Path, what: str = "marked") -> str:
    """Embed every span with its line (the span marked) through an OpenAI-compatible server; the vectors are cached on disk
    by (model, text). The tier looks them up by the state's span and line: the embedder is a named backend, not imported."""
    from cascode.backends.span_classifier import Embedder
    emb = Embedder(url, model, cache_dir=cache, provider="llamacpp")
    vecs = emb.embed([marked(it, what) for it in items])
    for it, v in zip(items, vecs):
        VECTORS[(it["doc_id"], it["line"], it["span"])] = [float(x) for x in v]
    return emb.name


def embed(state) -> list[float]:
    o = state["observation"]
    return VECTORS[(o["doc_id"], o["line"], o["span"])]


def make_recorded(items, choice):
    by_key = {}
    for it in items:
        by_key.setdefault((it["doc_id"], it["line"], it["span"]), it["id"])

    def recorded(state, questions):
        o = state["observation"]
        probs = choice[by_key[(o["doc_id"], o["line"], o["span"])]]
        out = {}
        for k, q in questions.items():
            crit = list(q["criteria"])
            if k == "next_action":
                out[k] = {"type": "choice", "choice": "set_type", "probabilities": {"set_type": 0.99, "escalate": 0.01},
                          "confidence": 0.96}
                continue
            pr = {c: probs["none" if c == "not_an_entity" else c] for c in crit}
            pick = max(pr, key=pr.get)
            n = len(crit)
            out[k] = {"type": "choice", "choice": pick, "probabilities": pr,
                      "confidence": max(0.0, (pr[pick] - 1 / n) / (1 - 1 / n))}
        return out
    return recorded


MODEL_ID = "recorded/pplx-decider-flash-v1.3"


def fit_calibration(dev: list[dict], choice: dict, work: Path, min_labels: int, target: float) -> Path:
    """System 1 alone over the DEV documents, each answer graded by gold (the fitter's only use of it), then the bound curve."""
    from cascode.calibration import record as calrec
    from cascode.calibration.fit import step_scores
    from cascode.core import RecordedDecider
    from cascode.envs import doclabel
    from cascode.models import bound_to
    from cascode.serve import DecisionService
    svc = DecisionService(REPO / "skills" / "doclabel", work / "fit", provider=RecordedDecider(make_recorded(dev, choice), model=MODEL_ID),
                          arm="s1_only", calibration=None, model_id=MODEL_ID)
    rows = []
    try:
        for i, it in enumerate(dev):
            r = svc.decide({"episode_id": f"d{i}", "span": {k: it[k] for k in ("doc_id", "line_no", "line", "start", "end")}})
            trace = json.loads((work / "fit" / "traces" / f"serve-doclabel-d{i}.json").read_text())
            s = next((s for s in trace["steps"] if s.get("actor") == "s1" and s.get("judgments")), None)
            if s is None or not r["params"]:
                continue
            rows.append({"run_id": f"d{i}", "step": 0, "risk": "write", "wrong": r["params"].get("type") != doclabel.gold_type(it),
                         "scores": step_scores(s), "binding": "B1", "model": MODEL_ID, "group": it["doc_id"]})
        cal = calrec.build(rows, bound_to(svc.skill, "B1", MODEL_ID, svc._observer.sha256), source="oracle", min_labels=min_labels,
                            targets={"write": target})
    finally:
        svc.close()
    return calrec.write(cal, work / "calibration.json")


class Shadow:
    """Scaffolding of the replay, not a harness part: asks every tier on every span and changes nothing (it always passes), so
    the evaluator can grade what each *would* have answered and feed the ledger. A gated tier is never asked until the ledger
    says it may be, so without this it could never collect the evidence that switches it on. In a live run the model's shadow
    answer costs a call; here it is a recording."""
    model = "shadow"

    def __init__(self, tiers: dict):
        self.tiers, self.seen = tiers, {}

    def decide(self, state, questions):
        from cascode.core import Pass
        self.seen = {}
        for name, tier in self.tiers.items():
            try:
                self.seen[name] = tier.decide(state, questions).answers["set_type__type"]["choice"]
            except Pass:
                pass
        raise Pass()


def run_arm(name: str, items: list[dict], choice: dict, window: int, work: Path, calibration: Path | None,
            target: float = 0.10, min_n: int = 40, knn_similarity: float = 0.95) -> dict:
    from cascode.core import Abstain, ExactCache, MemoryStore, NearestCase, RecordedDecider, first
    from cascode.envs import doclabel
    from cascode.s2.client import ScriptedSystem2
    from cascode.serve import DecisionService

    current = {}
    recorded = make_recorded(items, choice)

    def teacher(packet, md):
        return {"mode": "step", "action": "set_type", "params": {"type": current["gold"]}, "why": "ideal teacher"}

    store = MemoryStore()
    model = RecordedDecider(recorded, model=MODEL_ID)
    ledger = None
    if name == "model":
        cascade = model
    else:
        from cascode.core import Ledger, SituationRouter
        cache, knn = ExactCache(store=store), NearestCase(store, embed, min_similarity=knn_similarity)
        shadow = Shadow({"cache": cache, "knn": knn, "model": model})
        ledger = Ledger()
        router = SituationRouter({"situations": [{"name": "span", "when": {"field": "observation.span", "exists": True},
                                                  "tiers": ["shadow", {"name": "cache", "gated": True}, {"name": "knn", "gated": True},
                                                            {"name": "model", "gated": True}, "defer"],
                                                  "target_error": target, "min_n": min_n}]}, ledger)
        cascade = first(router=router, shadow=shadow, cache=cache, knn=knn, model=model, defer=Abstain())
    svc = DecisionService(REPO / "skills" / "doclabel", work / name, provider=cascade, system2=ScriptedSystem2(teacher),
                          arm="pair_step", calibration=calibration if name == "model" else None, model_id=MODEL_ID)
    rows, on = [], {}
    try:
        for i, it in enumerate(items):
            current["gold"] = doclabel.gold_type(it)          # the ideal teacher's only source; never reaches a decision
            r = svc.decide({"episode_id": f"e{i}", "span": {k: it[k] for k in ("doc_id", "line_no", "line", "start", "end")}})
            trace = json.loads((work / name / "traces" / f"serve-doclabel-e{i}.json").read_text())
            s = next((s for s in trace["steps"] if s.get("actor") in ("s1", "s2")), {})
            if ledger is not None:        # the evaluator's side: grade each tier's would-be answer, count it
                for tier_name, said in shadow.seen.items():
                    ledger.add("span", tier_name, said == current["gold"])
                for tier_name in ("cache", "knn", "model"):
                    on.setdefault(tier_name, i) if ledger.eligible("span", tier_name, target, min_n) else None
            rows.append({"i": i, "actor": r["actor"], "tier": s.get("tier") or ("model" if r["actor"] == "s1" else ""),
                         "right": (r["params"] or {}).get("type") == current["gold"], "status": r["status"]})
    finally:
        svc.close()
    curve = []
    for a in range(0, len(rows), window):
        w = rows[a:a + window]
        s1 = [x for x in w if x["actor"] == "s1"]
        curve.append({"episodes": f"{a}-{a + len(w) - 1}", "s2_calls": sum(x["actor"] == "s2" for x in w) / len(w),
                      "s1_error": round(sum(not x["right"] for x in s1) / len(s1), 4) if s1 else None,
                      "tiers": dict(Counter(x["tier"] for x in w if x["actor"] == "s1"))})
    return {"arm": name, "ledger": ledger.counts if ledger else None, "eligible_from_episode": on or None, "episodes": len(rows), "s2_call_rate": sum(x["actor"] == "s2" for x in rows) / len(rows),
            "s1_error_overall": round(sum(not x["right"] for x in rows if x["actor"] == "s1") /
                                      max(1, sum(x["actor"] == "s1" for x in rows)), 4), "curve": curve}


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("pet")
    ap.add_argument("out")
    ap.add_argument("--seed", type=int, default=0)
    ap.add_argument("--window", type=int, default=200)
    ap.add_argument("--min-labels", type=int, default=200)
    ap.add_argument("--target", type=float, default=0.10, help="error target for write-risk answers (the shipped default is 0.03)")
    ap.add_argument("--ledger-target", type=float, default=0.10, help="error a tier must show (Wilson 95%% bound) to be switched on")
    ap.add_argument("--min-n", type=int, default=40, help="graded answers a tier needs before it can be switched on")
    ap.add_argument("--stream", choices=("test", "all"), default="all", help="which spans arrive (default: all headline spans)")
    ap.add_argument("--embed-url", default="http://127.0.0.1:8093", help="an OpenAI-compatible /v1/embeddings server")
    ap.add_argument("--embed-model", default="embeddinggemma-300m")
    ap.add_argument("--embed-text", choices=("marked", "span"), default="marked", help="embed the line with the span marked, or the span alone")
    ap.add_argument("--knn-similarity", type=float, default=0.95, help="cosine a neighbour must reach")
    ap.add_argument("--corpus", choices=("headline", "ceiling"), default="headline", help="ceiling: every candidate span (1786), not only the proposed ones (570)")
    ap.add_argument("--limit", type=int, default=0, help="first N spans only (a quick look)")
    a = ap.parse_args(argv)
    pet, out = Path(a.pet).resolve(), Path(a.out)
    os.environ["CASCODE_DOCLABEL_ONTOLOGY"] = str(pet / "doclabel" / "ontology.json")
    os.environ["CASCODE_DOCLABEL_GOLD"] = str(pet / "doclabel" / "gold.jsonl")
    os.environ.setdefault("CASCODE_DOCLABEL_CORPUS", str(pet / "doclabel" / "corpus-dev-headline.jsonl"))
    items, dev = candidates(pet, "test", a.corpus), candidates(pet, "dev", a.corpus)
    if a.stream == "all":          # the cascade arm uses no calibration, so dev spans may be streamed too
        items = dev + items
    random.Random(a.seed).shuffle(items)
    if a.limit:
        items = items[:a.limit]
    choice = {}
    for line in (pet / "choice.jsonl").read_text().splitlines():
        d = json.loads(line)
        choice[d["id"]] = d["probabilities"]
    missing = [it["id"] for it in items + dev if it["id"] not in choice]
    if missing:
        sys.exit(f"{len(missing)} spans have no recorded answer, e.g. {missing[:3]}")
    out.mkdir(parents=True, exist_ok=True)
    embedder = load_vectors(items + dev, a.embed_url, a.embed_model, REPO / "runs" / "embeddings-cache", a.embed_text)
    cal = fit_calibration(dev, choice, out, a.min_labels, a.target)
    result = {"note": "System 1 recorded; System 2 an ideal teacher (gold); best case of the teaching", "seed": a.seed,
              "embedder": embedder, "target_error": a.target, "calibrated_on": f"{len(dev)} dev spans (gold-graded)", "streamed": f"{len(items)} spans ({a.stream})",
              "arms": [run_arm(n, items, choice, a.window, out, cal, a.ledger_target, a.min_n, a.knn_similarity) for n in ("model", "cascade")]}
    (out / "curve.json").write_text(json.dumps(result, indent=1))
    for arm in result["arms"]:
        print(f"\n{arm['arm']}: {arm['episodes']} episodes, System 2 call rate {arm['s2_call_rate']:.3f}, System 1 error {arm['s1_error_overall']}"
              f"; tiers switched on at episode {arm['eligible_from_episode']}; ledger {arm['ledger']}")
        for w in arm["curve"]:
            print(f"  {w['episodes']:>10}  s2 {w['s2_calls']:.3f}  s1 error {w['s1_error']}  {w['tiers']}")


if __name__ == "__main__":
    main()
