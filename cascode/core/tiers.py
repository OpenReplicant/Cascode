"""Cheap tiers for a cascade (core/cascade.py). Each is a Decider that answers or raises `Pass`.

`ExactCache`: an exact match on the goal, the observation and the questions asked, fed only by the sources it is told to
trust (default System 2 and a person, never System 1's own answers). Its answers carry `max_confidence`, below the
irreversible threshold, so a cached answer can never auto-run an irreversible action. Whether it may answer at all is
the router's call, from the ledger (core/situation.py), not the cache's.
"""
from __future__ import annotations

import copy
import hashlib
import json

from .cascade import Pass
from .decider import Decision


def _key(state, questions: dict) -> str:
    body = {"goal": state.get("goal"), "observation": state.get("observation"),
            "questions": {k: [v.get("type"), sorted((v.get("criteria") or {}))] for k, v in questions.items()}}
    return hashlib.sha256(json.dumps(body, sort_keys=True, default=str).encode()).hexdigest()


class ExactCache:
    model = "cache/exact"

    def __init__(self, sources: tuple[str, ...] = ("s2", "person"), max_confidence: float = 0.85):
        self.sources, self.max_confidence = set(sources), max_confidence
        self.store: dict[str, dict] = {}
        self.hits = 0

    def decide(self, state, questions: dict) -> Decision:
        got = self.store.get(_key(state, questions))
        if got is None:
            raise Pass()
        self.hits += 1
        answers = copy.deepcopy(got)
        return Decision(answers, {}, self.model, "cache", 0, {"answers": answers})

    def learn(self, state, questions: dict, answers: dict, source: str) -> None:
        if source not in self.sources:
            return
        capped = copy.deepcopy(answers)
        for a in capped.values():
            if isinstance(a, dict) and isinstance(a.get("confidence"), (int, float)):
                a["confidence"] = min(float(a["confidence"]), self.max_confidence)
        self.store[_key(state, questions)] = capped
