"""Morphogen scorer for a skill cell (the judge's code: standard library, no import from the harness). Reads the workload's output on stdin.

MORPHOGEN_PRIVATE (verdicts) or the search directory (probes) holds `labels.jsonl`: {"case", "action"?, "params"?} per case, the answer the
operator says is right. A case is right when its decided action equals `action` (if given) and every key in `params` equals the decided
one. Cases in the labels but absent from the run count as held.

Per case: held (1 = System 1 refused), wrong (1 = decided and not the label), right. Last line: {"held", "wrong", "right" (means over the
labelled cases), "cases_seen", "cases_expected", "per_case": {id: {"group", "held", "wrong", "right"}}}.
"""
from __future__ import annotations

import json
import os
import sys
from pathlib import Path


def matches(label: dict, r: dict) -> bool:
    if "action" in label and label["action"] != r.get("action"):
        return False
    got = r.get("params") or {}
    return all(got.get(k) == v for k, v in (label.get("params") or {}).items())


def main() -> int:
    d = Path(os.environ["MORPHOGEN_PRIVATE"])
    labels = {}
    for raw in (d / "labels.jsonl").read_text().splitlines():
        if raw.strip():
            x = json.loads(raw)
            labels[str(x["case"])] = x
    seen = {}
    for line in sys.stdin:
        line = line.strip()
        if line.startswith("{"):
            r = json.loads(line)
            if str(r.get("case")) in labels:
                seen[str(r["case"])] = r
    per_case = {}
    for case, label in labels.items():
        r = seen.get(case)
        held = 1 if r is None or not r.get("decided") else 0
        wrong = 1 if not held and not matches(label, r) else 0
        per_case[case] = {"group": str((r or {}).get("group") or case), "held": held, "wrong": wrong, "right": 1 - held - wrong}
    n = len(labels)
    mean = (lambda k: sum(c[k] for c in per_case.values()) / n) if n else (lambda k: 0.0)
    print(json.dumps({"held": mean("held"), "wrong": mean("wrong"), "right": mean("right"),
                      "cases_seen": len(seen), "cases_expected": n, "per_case": per_case}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
