"""Observer written by cascode new-skill: passes an Observation-shaped raw() through, and otherwise shows the raw
dict as text with its scalar values as fields. Replace it with one that states what matters for the decision.

Pure function: standard library only, no I/O, no clock, no randomness.
"""
import json


def observe(raw, goal, prev):
    if isinstance(raw.get("fields"), dict) or "candidates" in raw:
        fields = dict(raw.get("fields") or {})
        text = str(raw.get("text") or "")
        candidates = dict(raw.get("candidates") or {})
    else:
        fields = {k: v for k, v in raw.items() if isinstance(v, (str, int, float, bool))}
        text = json.dumps(raw, sort_keys=True, default=str)
        candidates = {}
    return {"text": text, "fields": fields, "candidates": candidates, "terminal": bool(raw.get("terminal")),
            "artifacts": [], "realtime": False}
