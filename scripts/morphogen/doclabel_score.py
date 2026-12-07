"""Morphogen scorer for the `doclabel-skill` cell. Runs from the base commit; reads the workload's output on stdin.

MORPHOGEN_PRIVATE (verdicts) or the search directory (probes) holds, for one split of the corpus:
    gold.jsonl   {"doc_id", "line", "start", "end", "type"} per gold span (format: s1-specs/doclabel-format.md)
    cases.json   the case ids ("<doc_id>#<candidate id>") this split expects
Only cases listed in cases.json are scored. A span with no gold match has the answer not_an_entity.

Per case: held (1 = System 1 refused, so a person or System 2 decides it), wrong (1 = decided and not gold), right.
Standard library only, and no import from the harness: it is the judge's code, run by any python3, and it applies the
matching rule as published (s1-specs/doclabel-format.md section 2), so a change to the harness cannot move the score.

Last line: {"held", "wrong", "right" (means over the expected cases), "cases_seen", "cases_expected",
"per_case": {id: {"group": doc_id, "held", "wrong", "right"}}}.
"""
from __future__ import annotations

import json
import os
import sys
from pathlib import Path


NONE = "not_an_entity"


def load_gold(path: Path) -> dict:
    by = {}
    for raw in path.read_text().splitlines():
        if raw.strip():
            g = json.loads(raw)
            by.setdefault((str(g["doc_id"]), int(g["line"])), []).append((int(g["start"]), int(g["end"]), str(g["type"])))
    return by


def gold_type(gold: dict, doc: str, line: int, s: int, e: int) -> str:
    """Exact offsets first; else a gold span on the line that contains the candidate or lies inside it (larger
    overlap wins, then the first listed); else not_an_entity."""
    spans = gold.get((doc, line), [])
    for gs, ge, t in spans:
        if (gs, ge) == (s, e):
            return t
    best, size = NONE, 0
    for gs, ge, t in spans:
        if (gs <= s and e <= ge) or (s <= gs and ge <= e):
            ov = min(e, ge) - max(s, gs)
            if ov > size:
                best, size = t, ov
    return best


def main() -> int:
    d = Path(os.environ["MORPHOGEN_PRIVATE"])
    gold_spans = load_gold(d / "gold.jsonl")

    expected = set(json.loads((d / "cases.json").read_text()))
    per_case = {}
    for line in sys.stdin:
        line = line.strip()
        if not line.startswith("{"):
            continue
        r = json.loads(line)
        if r.get("case") not in expected:
            continue
        gold = gold_type(gold_spans, r["group"], int(r["line"]), int(r["start"]), int(r["end"]))
        held = 0 if r["decided"] else 1
        wrong = 1 if r["decided"] and r["type"] != gold else 0
        per_case[r["case"]] = {"group": r["group"], "held": held, "wrong": wrong, "right": 1 - held - wrong}
    n = len(expected)
    mean = (lambda k: sum(c[k] for c in per_case.values()) / n) if n else (lambda k: 0.0)
    print(json.dumps({"held": mean("held"), "wrong": mean("wrong"), "right": mean("right"),
                      "cases_seen": len(per_case), "cases_expected": n, "per_case": per_case}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
