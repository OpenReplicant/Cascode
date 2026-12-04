"""BabyAI observer: BALROG's description lines -> Observation (contracts §1).

Pure function: standard library only, no I/O, no clock, no randomness. It restates what the
description lines say as fields (objects with their offsets, walls, what is carried) and adds no
derived advice, so the text a model reads is BALROG's text.
"""
import re

_SEE = re.compile(r"^You see an? (?:(locked|open|closed) )?(\w+) (\w+)\s*(.*)$")
_CARRY = re.compile(r"^You carry an? (\w+) (\w+)$")
_OFF = re.compile(r"(\d+) steps? (left|right|forward)")


def _offsets(rest):
    out = {"right": 0, "forward": 0}
    for n, d in _OFF.findall(rest):
        n = int(n)
        if d == "left":
            out["right"] = -n
        else:
            out[d] = n
    return out


def observe(raw, goal, prev):
    lines = list(raw.get("descriptions") or [])
    carrying = None
    objects = []
    walls = {}
    for line in lines:
        m = _CARRY.match(line)
        if m:
            carrying = f"{m.group(1)} {m.group(2)}"
            continue
        if line.startswith("You see a wall"):
            off = _offsets(line)
            for d in ("left", "right", "forward"):
                if re.search(rf"\b{d}\b", line):
                    walls[d] = abs(off["right"]) if d != "forward" else off["forward"]
            continue
        m = _SEE.match(line)
        if m:
            state, a, b, rest = m.groups()
            # "a red ball ..." -> colour red, type ball
            obj = {"colour": a, "type": b, **_offsets(rest)}
            if state:
                obj["state"] = state
            objects.append(obj)
    text = "Mission: " + (raw.get("mission") or goal or "") + "\n" + "\n".join(lines)
    return {
        "text": text,
        "fields": {"mission": raw.get("mission") or goal, "carrying": carrying, "objects": objects,
                   "walls": walls, "steps_used": raw.get("step"), "step_budget": raw.get("max_steps")},
        "candidates": {},
        "terminal": False,
        "artifacts": [],
        "realtime": False,
    }
