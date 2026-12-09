"""Skill-triggering benchmark on MetaTool (plan §2c "Skill triggering"; the user, 2026-12-08). Tools stand in for skills.

Data (MetaTool @35e81bb, MIT; Huang et al., ICLR 2024), from --metatool (default ../metatool-dl/src):
  Task1.json          1,040 messages, 520 needing a tool ("positive", with its tool) and 520 needing none
  Task2-Subtask1.json 995 messages, each with its right tool (selection among similar tools)
  plugin_des.json     199 tool descriptions: the skill library

Split: Task1 is halved within each label (alternate messages fit and test). Each arm's trigger threshold is fitted on the
fit half so that false triggers (a message that needs no skill, triggered) stay at or below --max-false (0.10), then
reported on the test half. Task2-Subtask1 measures choosing the right skill over the whole library (no threshold).

Arms:
  none     never triggers (the agent relies on skill descriptions alone; nothing measured but zero cost)
  always   lists every skill on every message (stage 1): selection is left to the agent; reported: context size
  bm25     keyword match over the descriptions; triggers when the top score clears the threshold
  decider  the decision model (llama.cpp /v1/systemone) chooses among the bm25 top --k skills plus "none";
           triggers when P(chosen skill) clears the threshold; abstains when it picks "none"
  embed    nearest skill by cosine over a local embedding model (Ollama, --embed-model, default qwen3-embedding:0.6b;
           messages carry Qwen3's retrieval instruction); triggers when the top similarity clears the threshold
  clf      embed's choice of skill, but whether to trigger at all is a logistic-regression classifier on the message
           embedding, trained on the fit half (the narrow head on frozen features, plan §2b; cf. WHEN2TOOL's probes)

  python scripts/trigger_bench.py --arms none always bm25 --out runs/trigger-metatool
  python scripts/trigger_bench.py --arms decider --limit 200 --out runs/trigger-metatool-decider   # needs the decider
"""
from __future__ import annotations

import argparse
import collections
import json
import math
import re
import time
from pathlib import Path

WORD = re.compile(r"[a-z0-9]+")
STOP = set("a an the and or of to in for on with is are be can you me my i it this that what how do does please".split())


def tokens(text: str) -> list[str]:
    return [w for w in WORD.findall(text.lower()) if w not in STOP]


class BM25:
    def __init__(self, docs: dict[str, str], k1: float = 1.5, b: float = 0.75):
        self.names = list(docs)
        self.toks = [tokens(f"{n} {d}") for n, d in docs.items()]
        self.avg = sum(map(len, self.toks)) / len(self.toks)
        df = collections.Counter(t for d in self.toks for t in set(d))
        n = len(self.toks)
        self.idf = {t: math.log(1 + (n - c + 0.5) / (c + 0.5)) for t, c in df.items()}
        self.tf = [collections.Counter(d) for d in self.toks]
        self.k1, self.b = k1, b

    def rank(self, query: str) -> list[tuple[float, str]]:
        q = tokens(query)
        out = []
        for name, tf, d in zip(self.names, self.tf, self.toks):
            s = sum(self.idf.get(t, 0) * tf[t] * (self.k1 + 1) / (tf[t] + self.k1 * (1 - self.b + self.b * len(d) / self.avg))
                    for t in q if t in tf)
            out.append((s, name))
        return sorted(out, reverse=True)


def norm(name: str) -> str:
    return re.sub(r"[^a-z0-9]", "", str(name).lower())


def fit_threshold(scored: list[tuple[float, bool]], max_false: float) -> float:
    """Lowest threshold whose false-trigger rate on needs-none messages is <= max_false (scores of positives unused)."""
    neg = sorted((s for s, pos in scored if not pos), reverse=True)
    if not neg:
        return 0.0
    allowed = int(max_false * len(neg))
    return neg[allowed] + 1e-9 if allowed < len(neg) else float("-inf")


def decider_arm(url: str, k: int, bm: BM25, docs: dict[str, str]):
    import os
    from cascode.models import make_s1
    provider, _ = make_s1("systemone", url)
    if os.environ.get("CASCODE_GRAPH_URL"):
        provider = provider.inner                     # no graph here

    def score(query: str) -> tuple[float, str | None, int]:
        top = [n for _, n in bm.rank(query)[:k]]
        criteria = {n: docs[n][:300] for n in top}
        criteria["none"] = "No skill applies: the message can be answered directly."
        t0 = time.time()
        d = provider.decide({"message": query}, {"skill": {
            "type": "choice", "criteria": criteria,
            "instructions": "Which skill does this message need? Answer none if no skill applies."}})
        a = d.answers.get("skill") or {}
        choice = a.get("choice")
        p = float((a.get("probabilities") or {}).get(choice, a.get("confidence") or 0.0))
        ms = int((time.time() - t0) * 1000)
        return (0.0, None, ms) if choice in (None, "none") else (p, choice, ms)
    return score


class Embedder:
    """Ollama embeddings, cached on disk by (model, text)."""
    INSTRUCT = "Instruct: Given a user message, retrieve the tool that can help with it\nQuery: "

    def __init__(self, model: str, url: str, cache: Path):
        import hashlib
        import httpx
        self.model, self.url, self.cache = model, url.rstrip("/"), cache
        self._h, self._http = hashlib.sha1, httpx.Client(timeout=300)
        self.store: dict = json.loads(cache.read_text()) if cache.exists() else {}

    def __call__(self, texts: list[str]):
        import numpy as np
        keys = [self._h(f"{self.model}\0{t}".encode()).hexdigest() for t in texts]
        todo = [(k, t) for k, t in zip(keys, texts) if k not in self.store]
        for i in range(0, len(todo), 64):
            batch = todo[i:i + 64]
            r = self._http.post(f"{self.url}/api/embed", json={"model": self.model, "input": [t for _, t in batch]})
            r.raise_for_status()
            for (k, _), v in zip(batch, r.json()["embeddings"]):
                self.store[k] = v
        if todo:
            self.cache.write_text(json.dumps(self.store))
        m = np.array([self.store[k] for k in keys], dtype=np.float32)
        return m / np.maximum(np.linalg.norm(m, axis=1, keepdims=True), 1e-9)


def logistic(x, y, steps: int = 2000, lr: float = 0.5, l2: float = 1e-3):
    import numpy as np
    w, b = np.zeros(x.shape[1]), 0.0
    for _ in range(steps):
        p = 1 / (1 + np.exp(-(x @ w + b)))
        g = p - y
        w -= lr * (x.T @ g / len(y) + l2 * w)
        b -= lr * g.mean()
    return lambda z: 1 / (1 + np.exp(-(z @ w + b)))


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--metatool", default="../metatool-dl/src")
    ap.add_argument("--arms", nargs="+", default=["none", "always", "bm25"])
    ap.add_argument("--out", required=True)
    ap.add_argument("--max-false", type=float, default=0.10)
    ap.add_argument("--k", type=int, default=10)
    ap.add_argument("--limit", type=int, default=0, help="at most this many messages per set (0: all)")
    ap.add_argument("--decider", default="http://127.0.0.1:8092")
    ap.add_argument("--embed-model", default="qwen3-embedding:0.6b")
    ap.add_argument("--ollama", default="http://127.0.0.1:11434")
    a = ap.parse_args()
    root = Path(a.metatool) / "dataset"
    docs = json.loads((root / "plugin_des.json").read_text())
    by_norm = {norm(n): n for n in docs}
    t1 = json.loads((root / "tmp_dataset" / "Task1.json").read_text())
    sel = json.loads((root / "tmp_dataset" / "Task2-Subtask1.json").read_text())
    fit, test = [], []
    for label in ("positive", "negative"):             # stratified: Task1 alternates labels, so split within each
        group = [r for r in t1 if r["label"] == label]
        fit += group[0::2]
        test += group[1::2]
    if a.limit:
        fit, test, sel = fit[:a.limit], test[:a.limit], sel[:a.limit]
    bm = BM25(docs)
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    report = {"embed_model": a.embed_model, "data": {"library": len(docs), "fit": len(fit), "test": len(test), "selection": len(sel),
                       "metatool_commit": "35e81bb"}, "max_false": a.max_false, "arms": {}}
    list_chars = sum(len(n) + len(d) + 4 for n, d in docs.items())
    for arm in a.arms:
        if arm == "none":
            report["arms"][arm] = {"trigger_recall": 0.0, "false_trigger_rate": 0.0, "right_skill_on_positives": 0.0,
                                   "selection_top1": None, "added_context_chars": 0, "latency_ms": 0}
            continue
        if arm == "always":
            report["arms"][arm] = {"trigger_recall": None, "false_trigger_rate": None, "selection_top1": None,
                                   "added_context_chars": list_chars, "added_context_tokens_approx": list_chars // 4,
                                   "latency_ms": 0, "note": "selection is the agent's; measured only with an LLM"}
            continue
        if arm == "bm25":
            def score(q):
                t0 = time.time()
                s, n = bm.rank(q)[0]
                return s, n, int((time.time() - t0) * 1000)
        elif arm == "decider":
            score = decider_arm(a.decider, a.k, bm, docs)
        elif arm in ("embed", "clf"):
            emb = Embedder(a.embed_model, a.ollama, out.parent / f".embed-cache-{a.embed_model.replace(':', '_')}.json")
            names = list(docs)
            dmat = emb([f"{n}: {d}" for n, d in docs.items()])
            allq = [r["query"] for r in fit + test + sel]
            qmat = dict(zip(allq, emb([Embedder.INSTRUCT + q for q in allq])))
            need = None
            if arm == "clf":
                import numpy as np
                x = np.array([qmat[r["query"]] for r in fit])
                y = np.array([1.0 if r["label"] == "positive" else 0.0 for r in fit])
                # cross-fitting: a fit message is scored by a classifier that did not train on it, so the threshold
                # fitted on those scores is honest; test messages use the classifier trained on the whole fit half
                folds = np.arange(len(fit)) % 5
                oof = {}
                for k in range(5):
                    f_k = logistic(x[folds != k], y[folds != k])
                    for i in np.where(folds == k)[0]:
                        oof[fit[i]["query"]] = float(f_k(x[i][None, :])[0])
                full = logistic(x, y)
                need = lambda z, q=None: oof[q] if q in oof else float(full(z)[0])

            def score(q, qmat=qmat, dmat=dmat, names=names, need=need):
                t0 = time.time()
                sims = dmat @ qmat[q]
                i = int(sims.argmax())
                s_ = need(qmat[q][None, :], q) if need is not None else float(sims[i])
                return s_, names[i], int((time.time() - t0) * 1000)
        else:
            raise SystemExit(f"unknown arm {arm}")
        rows = []
        for split, data in (("fit", fit), ("test", test)):
            for r in data:
                s, n, ms = score(r["query"])
                rows.append({"split": split, "query": r["query"], "positive": r["label"] == "positive",
                             "gold": by_norm.get(norm(r.get("tool") or "")), "score": s, "pick": n, "ms": ms})
        th = fit_threshold([(x["score"], x["positive"]) for x in rows if x["split"] == "fit"], a.max_false)
        tst = [x for x in rows if x["split"] == "test"]
        pos, neg = [x for x in tst if x["positive"]], [x for x in tst if not x["positive"]]
        trig = lambda x: x["pick"] is not None and x["score"] >= th
        gold_pos = [x for x in pos if x["gold"]]
        srows = []
        for r in sel:
            s, n, ms = score(r["query"])
            srows.append({"query": r["query"], "gold": by_norm.get(norm(r["tool"])), "pick": n, "ms": ms})
        lat = [x["ms"] for x in rows + srows]
        report["arms"][arm] = {
            "threshold": th,
            "trigger_recall": round(sum(map(trig, pos)) / max(len(pos), 1), 3),
            "false_trigger_rate": round(sum(map(trig, neg)) / max(len(neg), 1), 3),
            "right_skill_on_positives": round(sum(trig(x) and x["pick"] == x["gold"] for x in gold_pos)
                                              / max(len(gold_pos), 1), 3),
            "positives_with_known_tool": len(gold_pos),
            "selection_top1": round(sum(x["pick"] == x["gold"] for x in srows) / max(len(srows), 1), 3),
            "added_context_chars": "one skill's text when triggered",
            "latency_ms_median": sorted(lat)[len(lat) // 2] if lat else None}
        with open(out / f"{arm}.jsonl", "w") as f:
            for x in rows + [dict(s, split="selection") for s in srows]:
                f.write(json.dumps(x) + "\n")
        print(arm, json.dumps(report["arms"][arm]), flush=True)
    (out / "summary.json").write_text(json.dumps(report, indent=1))
    print(json.dumps(report, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
