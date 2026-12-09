"""Morphogen scorer for the `cascode-harness` cell. Runs from the base, standard library only, no harness import.

MORPHOGEN_PRIVATE (verdicts) or the search directory (probes) holds cases.json: the seeds (as strings) this split
expects. Per case: completed = 1 when the workload printed the seed with a status other than harness_error (an
episode that ran to its end, whatever its outcome); a seed missing from the output counts as 0.

Last line: {"completed": mean, "cases_seen", "cases_expected", "per_case": {seed: {"group", "completed"}}}.
"""
from __future__ import annotations

import json
import os
import sys
from pathlib import Path

ENDED = {"completed", "incomplete", "failed"}     # a trace status: the harness ran the episode to an end


def score(lines, expected: list[str]) -> dict:
    seen = {}
    for raw in lines:
        raw = raw.strip()
        if not raw.startswith("{"):
            continue
        try:
            r = json.loads(raw)
        except json.JSONDecodeError:
            continue
        if isinstance(r, dict) and str(r.get("case")) in expected:
            seen[str(r["case"])] = 1 if r.get("status") in ENDED else 0
    per = {c: {"group": c, "completed": seen.get(c, 0)} for c in expected}
    return {"completed": sum(v["completed"] for v in per.values()) / max(len(per), 1),
            "cases_seen": len(seen), "cases_expected": len(expected), "per_case": per}


def main() -> int:
    expected = [str(x) for x in json.loads((Path(os.environ["MORPHOGEN_PRIVATE"]) / "cases.json").read_text())]
    print(json.dumps(score(sys.stdin, expected)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
