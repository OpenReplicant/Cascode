"""A System 1 backend for doclabel: a small classifier over parser features, head word, the decision model's scores and an
embedding of the span and its line (plan §2b; built 2026-12-06 at the owner's go-ahead, harness-spec M9 step 3 item 20).

It is admitted like every other tier: it answers alone only where the Wilson bound of its error, measured on held-back
documents, meets the risk's target. Everything else is held (System 2 or a person).

- **The embedding model is a named backend** (`Embedder.name`, e.g. `lmstudio/text-embedding-qwen3-embedding-0.6b`).
  It goes into the fit's `bound_to.model`, so a fit made with one embedder never gates another.
- **The classifier** is softmax regression (numpy only) over the types plus `not_an_entity`. It is fitted on dev gold;
  test gold is read only to report.
- **Honesty:**
  - dev scores are out-of-fold, by document (each document scored by a model fitted without it);
  - thresholds come from those scores through `held_back_bound` (a two-fold cross-fit by document), as in
    `calibration.record`;
  - the final model, fitted on all of dev, is applied once to test.
"""
from __future__ import annotations

import hashlib
import json
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np

NONE = "not_an_entity"


# ---- embeddings: a named, swappable backend ----------------------------------------------------------------------

class Embedder:
    """OpenAI-compatible /v1/embeddings (LM Studio, llama.cpp, bifrost). Vectors are L2-normalised and cached on disk
    by (model, text), so reruns cost nothing and a cache never mixes two models."""

    def __init__(self, base_url: str, model: str, *, cache_dir: str | Path | None = None, batch: int = 64,
                 provider: str = "lmstudio"):
        self.url, self.model, self.batch = base_url.rstrip("/") + "/v1/embeddings", model, batch
        self.name = f"{provider}/{model}"
        self.cache = Path(cache_dir) / self.name.replace("/", "__") if cache_dir else None

    def _key(self, text: str) -> str:
        return hashlib.sha256(text.encode()).hexdigest()

    def _post(self, texts: list[str]) -> list[list[float]]:
        import httpx
        r = httpx.post(self.url, json={"model": self.model, "input": texts}, timeout=120)
        if r.status_code != 200:
            raise RuntimeError(f"embeddings ({self.name}): HTTP {r.status_code}: {r.text[:300]}")
        return [d["embedding"] for d in sorted(r.json()["data"], key=lambda d: d["index"])]

    def embed(self, texts: list[str]) -> np.ndarray:
        out: dict[str, np.ndarray] = {}
        todo = []
        for t in dict.fromkeys(texts):
            p = self.cache / (self._key(t) + ".npy") if self.cache else None
            if p is not None and p.exists():
                out[t] = np.load(p)
            else:
                todo.append(t)
        for i in range(0, len(todo), self.batch):
            chunk = todo[i:i + self.batch]
            for t, v in zip(chunk, self._post(chunk)):
                v = np.asarray(v, dtype=np.float32)
                v /= (np.linalg.norm(v) or 1.0)
                out[t] = v
                if self.cache:
                    self.cache.mkdir(parents=True, exist_ok=True)
                    np.save(self.cache / (self._key(t) + ".npy"), v)
        return np.stack([out[t] for t in texts])


# ---- features -----------------------------------------------------------------------------------------------------

def mark(item: dict) -> str:
    """The line with the span marked: what the embedding sees as context."""
    line, s, e = item["line"], item["start"], item["end"]
    return f"{line[:s]}[[{line[s:e]}]]{line[e:]}"


@dataclass
class Featurizer:
    """One-hot parser fields, a head-word vocabulary from the fitting set (min count 2), the decision model's scores
    (zeros plus a missing flag when absent), the decision model's answers to the skill's own questions (`questions`:
    {id: P(yes)}, plan §2e; none: no columns), and two embeddings (span, marked line)."""
    vocab: dict[str, list[str]] = field(default_factory=dict)
    questions: list[str] = field(default_factory=list)   # ids of skill questions answered by the decision model

    CATS = ("kind", "pos", "dep", "situation", "head")

    @staticmethod
    def _cat(item: dict, k: str) -> str:
        return str(item.get("situation") if k == "situation" else (item.get("features") or {}).get(k, ""))

    def fit(self, items: list[dict]) -> "Featurizer":
        for k in self.CATS:
            counts: dict[str, int] = {}
            for it in items:
                v = self._cat(it, k)
                counts[v] = counts.get(v, 0) + 1
            self.vocab[k] = sorted(v for v, n in counts.items() if n >= (2 if k == "head" else 1))
        self.questions = sorted({q for it in items for q in (it.get("questions") or {})})
        return self

    def transform(self, items: list[dict], emb_span: np.ndarray, emb_line: np.ndarray) -> np.ndarray:
        blocks = []
        for k in self.CATS:
            idx = {v: i for i, v in enumerate(self.vocab[k])}
            m = np.zeros((len(items), len(idx) + 1), dtype=np.float32)      # last column: unseen value
            for r, it in enumerate(items):
                m[r, idx.get(self._cat(it, k), len(idx))] = 1.0
            blocks.append(m)
        sc = np.zeros((len(items), 3), dtype=np.float32)
        for r, it in enumerate(items):
            s = it.get("scores")
            if s:
                sc[r] = (float(s.get("confidence", 0.0)), float(s.get("p_choice", s.get("confidence", 0.0))), 0.0)
            else:
                sc[r, 2] = 1.0
        qa = np.zeros((len(items), 2 * len(self.questions)), dtype=np.float32)   # P(yes), and a missing flag
        for r, it in enumerate(items):
            got = it.get("questions") or {}
            for j, q in enumerate(self.questions):
                if q in got:
                    qa[r, 2 * j] = float(got[q])
                else:
                    qa[r, 2 * j + 1] = 1.0
        return np.hstack(blocks + [sc, qa, emb_span, emb_line]).astype(np.float32)


# ---- softmax regression -------------------------------------------------------------------------------------------

@dataclass
class Softmax:
    l2: float = 1e-3
    steps: int = 400
    lr: float = 0.05
    W: np.ndarray | None = None
    b: np.ndarray | None = None

    def fit(self, X: np.ndarray, y: np.ndarray, n_classes: int, seed: int = 0) -> "Softmax":
        rng = np.random.default_rng(seed)
        n, d = X.shape
        W = rng.normal(0, 0.01, (d, n_classes)).astype(np.float32)
        b = np.zeros(n_classes, dtype=np.float32)
        Y = np.eye(n_classes, dtype=np.float32)[y]
        mW, vW, mb, vb = np.zeros_like(W), np.zeros_like(W), np.zeros_like(b), np.zeros_like(b)
        for t in range(1, self.steps + 1):                                  # Adam, full batch
            P = self._probs(X, W, b)
            gW = X.T @ (P - Y) / n + self.l2 * W
            gb = (P - Y).mean(0)
            for g, m, v, which in ((gW, mW, vW, "W"), (gb, mb, vb, "b")):
                m *= 0.9; m += 0.1 * g
                v *= 0.999; v += 0.001 * g * g
                step = self.lr * (m / (1 - 0.9 ** t)) / (np.sqrt(v / (1 - 0.999 ** t)) + 1e-8)
                if which == "W":
                    W -= step
                else:
                    b -= step
        self.W, self.b = W, b
        return self

    @staticmethod
    def _probs(X, W, b):
        z = X @ W + b
        z -= z.max(1, keepdims=True)
        e = np.exp(z)
        return e / e.sum(1, keepdims=True)

    def predict_proba(self, X: np.ndarray) -> np.ndarray:
        return self._probs(X, self.W, self.b)


def fold_of(group: str, k: int) -> int:
    return hashlib.sha256(group.encode()).digest()[0] % k


def out_of_fold(items: list[dict], y: np.ndarray, embs: tuple[np.ndarray, np.ndarray], n_classes: int,
                k: int = 5, **kw) -> np.ndarray:
    """Probabilities for every item from a model fitted without its document's fold."""
    folds = np.array([fold_of(it["doc_id"], k) for it in items])
    P = np.zeros((len(items), n_classes), dtype=np.float32)
    for f in range(k):
        tr, te = np.where(folds != f)[0], np.where(folds == f)[0]
        if len(te) == 0:
            continue
        fz = Featurizer().fit([items[i] for i in tr])
        Xtr = fz.transform([items[i] for i in tr], embs[0][tr], embs[1][tr])
        Xte = fz.transform([items[i] for i in te], embs[0][te], embs[1][te])
        P[te] = Softmax(**kw).fit(Xtr, y[tr], n_classes).predict_proba(Xte)
    return P


def fit_full(items: list[dict], y: np.ndarray, embs: tuple[np.ndarray, np.ndarray], n_classes: int, **kw):
    fz = Featurizer().fit(items)
    return fz, Softmax(**kw).fit(fz.transform(items, *embs), y, n_classes)


def bound_to(embedder_name: str, corpus_sha: str, classes: list[str]) -> dict:
    """What a fit of this backend is bound to: the embedder is part of the model's identity."""
    return {"binding": "span-classifier", "model": f"softmax+{embedder_name}", "config_version": 1,
            "config_sha256": hashlib.sha256(json.dumps({"classes": classes, "features": Featurizer.CATS},
                                                       sort_keys=True).encode()).hexdigest(),
            "observer_sha256": corpus_sha, "skill_md_sha256": None}
