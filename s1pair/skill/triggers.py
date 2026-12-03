"""triggers.yaml (skill-spec §5.4): layered applicability, cheapest first, each layer only narrows.

Predicate grammar, no eval:
    <field> == <literal>      <field> != <literal>      <field> in [<literal>, ...]
    has <field>               len(<field>) <op> <int>   <field> <op> <number>       (<op>: < <= > >=)
Fields are dotted paths into Observation.fields; literals parse as upstream `objective._literal`.

Layer 3 (one fast decision) is parsed but not evaluated in M1: no applicability binding exists yet.
"""
from __future__ import annotations

import operator
import re
from dataclasses import dataclass, field
from typing import Any

from systemone_harness.objective import _literal   # pinned e45a20d: true/false/null/int/float/string

_OPS = {"<": operator.lt, "<=": operator.le, ">": operator.gt, ">=": operator.ge}
_MISSING = object()
_FIELD = r"([A-Za-z_][\w.]*)"


class TriggerError(ValueError):
    pass


@dataclass(frozen=True)
class Predicate:
    text: str
    kind: str
    path: str
    op: str = ""
    value: Any = None

    def holds(self, fields: dict) -> bool:
        v = _get(fields, self.path)
        if self.kind == "has":
            return v is not _MISSING
        if v is _MISSING:
            return False
        if self.kind == "eq":
            return v == self.value
        if self.kind == "ne":
            return v != self.value
        if self.kind == "in":
            return v in self.value
        if self.kind == "len":
            return hasattr(v, "__len__") and _OPS[self.op](len(v), self.value)
        if self.kind == "cmp":
            return isinstance(v, (int, float)) and not isinstance(v, bool) and _OPS[self.op](v, self.value)
        raise AssertionError(self.kind)


def parse_predicate(text: str) -> Predicate:
    t = str(text).strip()
    if m := re.fullmatch(rf"has\s+{_FIELD}", t):
        return Predicate(t, "has", m.group(1))
    if m := re.fullmatch(rf"len\(\s*{_FIELD}\s*\)\s*(<=|>=|<|>)\s*(-?\d+)", t):
        return Predicate(t, "len", m.group(1), m.group(2), int(m.group(3)))
    if m := re.fullmatch(rf"{_FIELD}\s+in\s+\[(.*)\]", t):
        items = [x for x in (s.strip() for s in m.group(2).split(",")) if x]
        return Predicate(t, "in", m.group(1), value=tuple(_literal(x) for x in items))
    if m := re.fullmatch(rf"{_FIELD}\s*(==|!=)\s*(.+)", t):
        return Predicate(t, "eq" if m.group(2) == "==" else "ne", m.group(1), value=_literal(m.group(3)))
    if m := re.fullmatch(rf"{_FIELD}\s*(<=|>=|<|>)\s*(-?\d+(?:\.\d+)?)", t):
        return Predicate(t, "cmp", m.group(1), m.group(2), float(m.group(3)))
    raise TriggerError(f"not in the predicate grammar: {t!r}")


def _get(fields: dict, path: str):
    cur: Any = fields
    for part in path.split("."):
        if not isinstance(cur, dict) or part not in cur:
            return _MISSING
        cur = cur[part]
    return cur


@dataclass
class AntiTrigger:
    predicate: Predicate | None = None
    goal_regex: re.Pattern | None = None

    def matches(self, fields: dict, goal: str) -> bool:
        if self.predicate is not None:
            return self.predicate.holds(fields)
        return bool(self.goal_regex.search(goal or ""))

    @property
    def text(self) -> str:
        return self.predicate.text if self.predicate else f"goal_matches: {self.goal_regex.pattern}"


@dataclass
class Triggers:
    env_ids: list[str] = field(default_factory=list)
    require_tools: list[str] = field(default_factory=list)
    require_fields: list[str] = field(default_factory=list)
    predicates: list[Predicate] = field(default_factory=list)
    layer3: dict | None = None
    anti: list[AntiTrigger] = field(default_factory=list)
    priority: int = 0

    @classmethod
    def from_dict(cls, d: dict | None) -> "Triggers":
        d = d or {}
        known = {"layer1_events", "layer2_predicates", "layer3_applicability", "anti_triggers", "priority"}
        if set(d) - known:
            raise TriggerError(f"unknown triggers keys: {sorted(set(d) - known)}")
        l1 = d.get("layer1_events") or {}
        if set(l1) - {"env_ids", "require_tools", "require_fields"}:
            raise TriggerError(f"unknown layer1_events keys: {sorted(set(l1) - {'env_ids', 'require_tools', 'require_fields'})}")
        anti = []
        for a in d.get("anti_triggers") or []:
            if isinstance(a, dict):
                if set(a) != {"goal_matches"}:
                    raise TriggerError(f"anti-trigger mapping must be {{goal_matches: regex}}: {a!r}")
                try:
                    anti.append(AntiTrigger(goal_regex=re.compile(str(a["goal_matches"]))))
                except re.error as exc:
                    raise TriggerError(f"bad goal_matches regex: {exc}") from exc
            else:
                anti.append(AntiTrigger(predicate=parse_predicate(a)))
        l3 = d.get("layer3_applicability")
        if l3 is not None and (not isinstance(l3, dict) or "question" not in l3):
            raise TriggerError("layer3_applicability needs a question")
        return cls(env_ids=[str(x) for x in l1.get("env_ids") or []],
                   require_tools=[str(x) for x in l1.get("require_tools") or []],
                   require_fields=[str(x) for x in l1.get("require_fields") or []],
                   predicates=[parse_predicate(p) for p in d.get("layer2_predicates") or []],
                   layer3=l3, anti=anti, priority=int(d.get("priority") or 0))

    def evaluate(self, *, env_id: str, fields: dict, goal: str, tools: list[str] | None = None) -> "TriggerResult":
        """Layers 1, 2 and anti-triggers. Layer 3 is reported as skipped (no model call here)."""
        for a in self.anti:
            if a.matches(fields, goal):
                return TriggerResult(False, "anti", f"anti-trigger matched: {a.text}")
        if self.env_ids and env_id not in self.env_ids:
            return TriggerResult(False, "layer1", f"env {env_id!r} not in {self.env_ids}")
        if tools is not None:
            missing = [t for t in self.require_tools if t not in tools]
            if missing:
                return TriggerResult(False, "layer1", f"missing tools {missing}")
        missing = [f for f in self.require_fields if _get(fields, f) is _MISSING]
        if missing:
            return TriggerResult(False, "layer1", f"missing fields {missing}")
        for p in self.predicates:
            if not p.holds(fields):
                return TriggerResult(False, "layer2", f"predicate false: {p.text}")
        return TriggerResult(True, "layer2", "layer3 skipped" if self.layer3 else "")


@dataclass(frozen=True)
class TriggerResult:
    applicable: bool
    layer: str
    reason: str
