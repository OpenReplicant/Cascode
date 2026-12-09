"""The ledger of a cascade (core/situation.py), fitted where grades are known: from run directories whose steps carry a
`tier` and a `situation` and whose `evaluator/labels.jsonl` grades them. Right is `optimal` or `acceptable`, wrong is
`wrong`; `unknown` is not counted. A step with no tier (a lone decider) is not counted, and a step with no situation counts
under `other`. The result is the file a `SituationRouter` reads; the loop itself can neither write it nor see a grade.
"""
from __future__ import annotations

import json
from pathlib import Path

from ..core import Ledger


def fit_ledger(run_dirs: list[str | Path], source: str = "oracle") -> tuple[Ledger, dict]:
    ledger, seen = Ledger(), {"steps": 0, "counted": 0, "unknown": 0, "no_tier": 0}
    for d in map(Path, run_dirs):
        labels = {}
        for line in (d / "evaluator" / "labels.jsonl").read_text().splitlines():
            lab = json.loads(line)
            if lab["source"] == source:
                labels[(lab["run_id"], lab["step"])] = lab["label"]
        for p in sorted((d / "traces").glob("*.json")):
            t = json.loads(p.read_text())
            for i, s in enumerate(t["steps"]):
                if s.get("actor") != "s1":
                    continue
                seen["steps"] += 1
                if not s.get("tier"):
                    seen["no_tier"] += 1
                    continue
                lab = labels.get((t["run_id"], i))
                if lab in (None, "unknown"):
                    seen["unknown"] += 1
                    continue
                ledger.add(s.get("situation") or "other", s["tier"], lab != "wrong")
                seen["counted"] += 1
    return ledger, seen
