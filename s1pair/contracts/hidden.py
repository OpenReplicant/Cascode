"""The hidden channel (contracts §0.2, §1.3): keys that must never reach a decision state.

contracts §1.3 lists `expected`; harness-spec M1 and the eval-case format use `expect`. Both are
forbidden here.
"""
from __future__ import annotations

from typing import Any, Iterable

FORBIDDEN_KEYS = frozenset({"reward", "goal_met", "label", "expected", "expect", "oracle", "score_hidden"})


class ContractViolation(RuntimeError):
    pass


def find_forbidden(obj: Any, extra_keys: Iterable[str] = (), literals: Iterable[str] = (), path: str = "$") -> list[str]:
    """Every path where a forbidden key (case-insensitive, any depth) or a forbidden literal string
    value appears. `literals` catches hidden values smuggled under innocent keys."""
    keys = {k.lower() for k in FORBIDDEN_KEYS} | {k.lower() for k in extra_keys}
    lits = [x for x in literals if x]
    hits: list[str] = []

    def walk(o: Any, p: str) -> None:
        if isinstance(o, dict):
            for k, v in o.items():
                if str(k).lower() in keys:
                    hits.append(f"{p}.{k}")
                if lits and isinstance(k, str) and any(x in k for x in lits):
                    hits.append(f"{p}.{k} (literal in key)")
                walk(v, f"{p}.{k}")
        elif isinstance(o, (list, tuple)):
            for i, v in enumerate(o):
                walk(v, f"{p}[{i}]")
        elif isinstance(o, str) and lits:
            for x in lits:
                if x in o:
                    hits.append(f"{p} (contains {x!r})")

    walk(obj, path)
    return hits


def assert_clean(obj: Any, where: str, extra_keys: Iterable[str] = (), literals: Iterable[str] = ()) -> None:
    hits = find_forbidden(obj, extra_keys, literals)
    if hits:
        raise ContractViolation(f"hidden-channel leak in {where}: {', '.join(hits[:5])}")
