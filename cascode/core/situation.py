"""Situations (plan §2a): a recognised kind of state that carries its own tier order and its own evidence.

The cascade is adaptive when a cheaper tier switches on *for a situation* once counted evidence supports it, not when
someone edits a list. Three parts:

- `Situations`: rules over the state's fields (dotted paths into the encoder's state, e.g. `observation.authenticated`)
  name the situation; the first rule that matches wins, else the default.
- `Ledger`: counts of right and wrong per (situation, tier). It is a snapshot made on the evaluator's side from graded
  decisions and read here; nothing in the loop can write a count or see a grade (hidden keys never reach a decision).
- `SituationRouter`: for a state, the tiers to ask, in order. A tier marked `gated` is asked only when the ledger says
  its error upper bound (Wilson 95%) in this situation is within the situation's target on at least `min_n` decisions;
  until then it is skipped and the next tier answers. A tier that is not gated is always asked.

Configuration (YAML or a dict):

    situations:
      - name: authenticated_lookup
        when: {all: [{field: observation.authenticated, eq: true}, {field: observation.intent, in: [lookup, status]}]}
        tiers: [{name: cache, gated: true}, decider]
        target_error: 0.05
        min_n: 30
    default: {tiers: [decider]}

Conditions: `field` with one of eq, ne, in, exists, gt, lt; or `all`, `any`, `not` over conditions.
"""
from __future__ import annotations

import json
from dataclasses import dataclass, field
from pathlib import Path


MISSING = object()


def lookup(state, path: str):
    cur = state
    for part in path.split("."):
        if isinstance(cur, dict) and part in cur:
            cur = cur[part]
        else:
            return MISSING
    return cur


def matches(state, cond: dict) -> bool:
    if "all" in cond:
        return all(matches(state, c) for c in cond["all"])
    if "any" in cond:
        return any(matches(state, c) for c in cond["any"])
    if "not" in cond:
        return not matches(state, cond["not"])
    got = lookup(state, cond["field"])
    if "exists" in cond:
        return (got is not MISSING) == bool(cond["exists"])
    if got is MISSING:
        return False
    if "eq" in cond:
        return got == cond["eq"]
    if "ne" in cond:
        return got != cond["ne"]
    if "in" in cond:
        return got in cond["in"]
    try:
        if "gt" in cond:
            return got > cond["gt"]
        if "lt" in cond:
            return got < cond["lt"]
    except TypeError:
        return False
    raise ValueError(f"a condition needs one of eq, ne, in, exists, gt, lt, all, any, not: {cond}")


@dataclass
class Ledger:
    """counts[situation][tier] = [right, wrong]. Built where grades are known; only read in the loop."""
    counts: dict = field(default_factory=dict)
    store: object = None      # a core.store Store: counts then live there, as `situation:X --tier--> T` with right and wrong

    def _held(self, situation: str, tier: str) -> list:
        if self.store is not None:
            for e in self.store.neighbours(f"situation:{situation}", "tier"):
                if e["target"] == tier:
                    return [int(e["fields"].get("right", 0)), int(e["fields"].get("wrong", 0))]
            return [0, 0]
        return self.counts.get(situation, {}).get(tier, [0, 0])

    def add(self, situation: str, tier: str, right: bool) -> None:
        if self.store is not None:
            self.store.count(f"situation:{situation}", "tier", tier, "right" if right else "wrong")
            return
        c = self.counts.setdefault(situation, {}).setdefault(tier, [0, 0])
        c[0 if right else 1] += 1

    def n(self, situation: str, tier: str) -> int:
        return sum(self._held(situation, tier))

    def error_upper(self, situation: str, tier: str) -> float:
        from ..calibration.fit import wilson_upper      # here, not at the top: calibration imports core
        right, wrong = self._held(situation, tier)
        return wilson_upper(wrong, right + wrong) if right + wrong else 1.0

    def eligible(self, situation: str, tier: str, target_error: float, min_n: int) -> bool:
        return self.n(situation, tier) >= min_n and self.error_upper(situation, tier) <= target_error

    def to_json(self) -> str:
        return json.dumps({"counts": self.counts}, sort_keys=True)

    @classmethod
    def load(cls, path: str | Path) -> "Ledger":
        return cls(json.loads(Path(path).read_text())["counts"])


class SituationRouter:
    """`router(state, questions) -> [tier names in order]`; `last` is the situation of the latest call."""

    def __init__(self, spec: dict, ledger: Ledger | None = None):
        self.rules = [self._rule(r) for r in spec.get("situations", [])]
        self.default = self._rule({"name": "other", **(spec.get("default") or {"tiers": []})})
        names = [r["name"] for r in self.rules]
        if len(set(names)) != len(names):
            raise ValueError(f"situation names must be unique: {names}")
        self.ledger = ledger or Ledger()
        self.last = self.default["name"]

    @staticmethod
    def _rule(r: dict) -> dict:
        tiers = [(t, False) if isinstance(t, str) else (t["name"], bool(t.get("gated"))) for t in r.get("tiers", [])]
        return {"name": r["name"], "when": r.get("when"), "tiers": tiers,
                "target_error": float(r.get("target_error", 0.05)), "min_n": int(r.get("min_n", 30))}

    def recognise(self, state) -> dict:
        for r in self.rules:
            if r["when"] is not None and matches(state, r["when"]):
                return r
        return self.default

    def __call__(self, state, questions=None) -> list[str]:
        r = self.recognise(state)
        self.last = r["name"]
        return [t for t, gated in r["tiers"]
                if not gated or self.ledger.eligible(r["name"], t, r["target_error"], r["min_n"])]
