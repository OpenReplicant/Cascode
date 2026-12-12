"""Small shared helpers."""
from __future__ import annotations

import hashlib
import json
import math


def num(v) -> float:
    try:
        return float(v)
    except (TypeError, ValueError):
        return 0.0


def finite(v) -> bool:
    """True if `v` reads as a finite number (not NaN, not infinite, not text)."""
    try:
        return math.isfinite(float(v))
    except (TypeError, ValueError):
        return False


def prob(v) -> float:
    """A probability or confidence as the gate reads it: clamped to [0, 1]; NaN, an infinity or a non-number is 0, so a
    malformed score can only refuse (2026-12-12: 1.7 passed every threshold and a NaN dropped out of `min()`)."""
    return min(max(float(v), 0.0), 1.0) if finite(v) else 0.0


def join(a: str, b: str) -> str:
    return "; ".join(x for x in (a, b) if x)


def state_hash(obs) -> str:
    """The repeat signature's state part: text and fields of an observation."""
    return hashlib.sha256(json.dumps({"t": obs.text, "f": obs.fields}, sort_keys=True, default=str).encode()).hexdigest()[:16]


def literal(text: str):
    """A predicate's right-hand side: true/false, null/none, int, float, else the unquoted string."""
    t = text.strip()
    if t.lower() in ("true", "false"):
        return t.lower() == "true"
    if t.lower() in ("null", "none"):
        return None
    for cast in (int, float):
        try:
            return cast(t)
        except ValueError:
            pass
    return t.strip("'\"")


def estimate_tokens(obj) -> int:
    """A ceiling estimate: four characters per token."""
    text = obj if isinstance(obj, str) else json.dumps(obj, ensure_ascii=False)
    return len(text) // 4 + 1
