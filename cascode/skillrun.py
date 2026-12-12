"""A Morphogen workload for any skill: System 1 alone decides every case with the skill as it is in the working tree.

    cascode skillrun SKILL_DIR                      (run from the candidate's worktree, so a candidate's skill is what is read)
    python -m cascode.skillrun SKILL_DIR            (the same)

MORPHOGEN_INPUTS holds the operator's read-only `cases.jsonl`, one decision request per line: {"case", "group"?, "goal"?, "raw": {...},
"observation"?: {...}} (what `cascode decide` takes, minus the episode id). The run never sees a label; the scorer
(scripts/morphogen/skill_score.py, the judge's code) holds them. Prints one JSON line per case,
{"case", "group", "decided", "action", "params"}, then a last JSON line {"cases": n} (Morphogen keeps the last JSON line as what the run
reports about itself). Settings from the environment: the same as `cascode mcp` (CASCODE_GATEWAY_URL, CASCODE_GATEWAY_KEY,
CASCODE_DECIDER_MODEL), or CASCODE_DECIDER_URL for a decider served directly (default http://127.0.0.1:8092).
"""
from __future__ import annotations

import json
import os
import sys
import tempfile
from pathlib import Path


FIELDS = ("goal", "raw", "observation", "situation", "span")   # what a decision request may carry: never a label


def run(skill_dir, cases, provider) -> list[dict]:
    """One line per case, System 1 alone deciding with the skill in SKILL_DIR, then {"cases": n}. Only FIELDS of a
    case reach the decision, so an answer left in the cases file (expected, label, action) cannot."""
    from .serve import DecisionService
    out = []
    with tempfile.TemporaryDirectory(prefix="skillrun-") as tmp:
        # "auto": the skill folder's calibration.json only if the operator signed it (CASCODE_CALIBRATION_KEY), so a
        # candidate's own record cannot raise its decided rate (calibration/record.py)
        svc = DecisionService(Path(skill_dir), tmp, provider=provider, arm="s1_only", calibration="auto")
        try:
            for i, c in enumerate(cases):
                r = svc.decide({**{k: v for k, v in c.items() if k in FIELDS}, "episode_id": f"c{i}"})
                decided = r["status"] == "decided"
                out.append({"case": c["case"], "group": c.get("group") or c["case"], "decided": decided,
                            "action": r.get("action") if decided else None, "params": r.get("params") if decided else None})
        finally:
            svc.close()
    return out + [{"cases": len(cases)}]


def main(argv=None) -> int:
    args = list(sys.argv[1:] if argv is None else argv)
    if len(args) != 1:
        print(__doc__, file=sys.stderr)
        return 2
    cases_file = Path(os.environ.get("MORPHOGEN_INPUTS", ".")) / "cases.jsonl"
    cases = [json.loads(x) for x in cases_file.read_text().splitlines() if x.strip()]
    from .models import make_s1
    provider, _ = make_s1("systemone", os.environ.get("CASCODE_DECIDER_URL", "http://127.0.0.1:8092"))
    for line in run(args[0], cases, provider):
        print(json.dumps(line))
    return 0


if __name__ == "__main__":
    sys.exit(main())
