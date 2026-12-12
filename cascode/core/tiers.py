"""Cheap tiers for a cascade (core/cascade.py). Each is a Decider that answers or raises `Pass`.

`ExactCache`: an exact match on the goal, the observation and the questions asked, fed only by the sources it is told to
trust (default System 2 and a person, never System 1's own answers). Its answers carry `max_confidence`, below the
irreversible threshold, so a cached answer can never auto-run an irreversible action. Its decisions say
`decider_scores=False`, so a calibrated gate judges them on the host's thresholds, not on a curve fitted to the decision
model's scores (the same for `NearestCase` and `Abstain`). Whether it may answer at all is
the router's call, from the ledger (core/situation.py), not the cache's.
"""
from __future__ import annotations

import copy
import hashlib
import json
from collections import OrderedDict

from .cascade import Pass
from .decider import Decision


def _key(state, questions: dict) -> str:
    body = {"goal": state.get("goal"), "observation": state.get("observation"),
            "questions": {k: [v.get("type"), sorted((v.get("criteria") or {}))] for k, v in questions.items()}}
    return hashlib.sha256(json.dumps(body, sort_keys=True, default=str).encode()).hexdigest()


class ExactCache:
    model = "cache/exact"

    def __init__(self, sources: tuple[str, ...] = ("s2", "person"), max_confidence: float = 0.85, store=None,
                 max_entries: int | None = None):
        if max_entries is not None and max_entries < 1:
            raise ValueError("max_entries must be at least 1 (or None: no bound)")
        self.sources, self.max_confidence = set(sources), max_confidence
        # what this process has seen; with `backing`, a read-through memo of its hits (a miss is not memoised: another
        # writer of the backing store may teach that key later). `max_entries` bounds it, least recently used out first;
        # None (the default) keeps everything. Without `backing` an evicted entry is forgotten.
        self.store: OrderedDict[str, dict] = OrderedDict()
        self.max_entries = max_entries
        self.backing = store                 # a core.store Store: entries live there as nodes `cache:<key>`, with their source
        self.hits = 0

    def config(self) -> dict:
        """What decides its answers, for compose.describe and config_hash (no state)."""
        return {"sources": sorted(self.sources), "max_confidence": self.max_confidence, "max_entries": self.max_entries}

    def decide(self, state, questions: dict) -> Decision:
        key = _key(state, questions)
        got = self.store.get(key)
        if got is None and self.backing is not None:
            node = self.backing.get(f"cache:{key}")
            got = node["answers"] if node else None
        if got is None:
            raise Pass()
        self._remember(key, got)
        self.hits += 1
        answers = copy.deepcopy(got)
        return Decision(answers, {}, self.model, "cache", 0, {"answers": answers}, decider_scores=False)

    def learn(self, state, questions: dict, answers: dict, source: str) -> None:
        if source not in self.sources:
            return
        capped = copy.deepcopy(answers)
        for a in capped.values():
            if isinstance(a, dict) and isinstance(a.get("confidence"), (int, float)):
                a["confidence"] = min(float(a["confidence"]), self.max_confidence)
        key = _key(state, questions)
        self._remember(key, capped)
        if self.backing is not None:
            self.backing.put(f"cache:{key}", {"answers": capped, "source": source})


    def _remember(self, key: str, answers: dict) -> None:
        self.store[key] = answers
        self.store.move_to_end(key)
        while self.max_entries is not None and len(self.store) > self.max_entries:
            self.store.popitem(last=False)


def _signature(questions: dict) -> str:
    return json.dumps({k: [v.get("type"), sorted((v.get("criteria") or {}))] for k, v in sorted(questions.items())})


def _choices(answers: dict) -> str:
    """What a set of answers decided, without how sure it was: the vote compares these."""
    return json.dumps({k: (a.get("choice") if isinstance(a, dict) else a) for k, a in sorted(answers.items())},
                      sort_keys=True, default=str)


class NearestCase:
    """A kNN tier (plan §2c): the answers given to the closest earlier cases, when those cases agree.

    `embed(state) -> vector` is injected (the harness imports no embedding model). Cases live in a core.store Store as nodes
    `case:<id>` with a vector under `model`; only cases taught by `sources` (default System 2 and a person, never System 1's
    own answers) are kept. It answers when at least `agree` of the `k` nearest cases that asked the same questions are within
    `min_similarity` and all decided the same; otherwise it passes. Its confidence is capped at `max_confidence`, below the
    irreversible threshold. Whether it may answer at all is the router's call, from the ledger (core/situation.py)."""

    model = "cache/nearest"

    def __init__(self, store, embed, *, k: int = 3, agree: int = 2, min_similarity: float = 0.95, vectors: str = "knn",
                 sources: tuple[str, ...] = ("s2", "person"), max_confidence: float = 0.85):
        if not 1 <= agree <= k:
            raise ValueError("agree must be between 1 and k")
        self.store, self.embed, self.k, self.agree = store, embed, k, agree
        self.min_similarity, self.vectors, self.sources, self.max_confidence = min_similarity, vectors, set(sources), max_confidence
        self.hits = 0

    def config(self) -> dict:
        """What decides its answers, for compose.describe and config_hash (no state)."""
        from .compose import callable_id
        return {"k": self.k, "agree": self.agree, "min_similarity": self.min_similarity, "vectors": self.vectors,
                "sources": sorted(self.sources), "max_confidence": self.max_confidence, "embed": callable_id(self.embed)}

    def decide(self, state, questions: dict) -> Decision:
        sig = _signature(questions)
        close = []
        for cid, sim in self.store.nearest(self.vectors, self.embed(state), self.k):
            node = self.store.get(cid) if sim >= self.min_similarity else None
            if node and node.get("questions") == sig:
                close.append(node["answers"])
        if len(close) < self.agree or len({_choices(a) for a in close}) != 1:
            raise Pass()
        self.hits += 1
        answers = copy.deepcopy(close[0])
        for a in answers.values():
            if isinstance(a, dict) and isinstance(a.get("confidence"), (int, float)):
                a["confidence"] = min(float(a["confidence"]), self.max_confidence)
        return Decision(answers, {}, self.model, "knn", 0, {"answers": answers}, decider_scores=False)

    def learn(self, state, questions: dict, answers: dict, source: str) -> None:
        if source not in self.sources:
            return
        cid = f"case:{_key(state, questions)}"
        self.store.put(cid, {"answers": copy.deepcopy(answers), "questions": _signature(questions), "source": source})
        self.store.vector(cid, self.vectors, self.embed(state))


class Abstain:
    """The last tier of a cascade whose other tiers are all gated: it answers with no confidence, so the gate refuses and the
    step goes to System 2 (or a person). Without it, a cascade in which nothing is trusted yet raises `NoTierAnswered`, which
    the controller treats as a failure of the provider, not as a reason to ask System 2."""

    model = "abstain"

    def decide(self, state, questions: dict) -> Decision:
        answers = {}
        for k, q in questions.items():
            crit = list(q.get("criteria") or {})
            answers[k] = {"type": "choice", "choice": crit[0] if crit else None,
                          "probabilities": {c: 1 / len(crit) for c in crit}, "confidence": 0.0}
        return Decision(answers, {}, self.model, "abstain", 0, {"answers": answers}, decider_scores=False)
