"""A Morphogen workload for any skill: System 1 alone decides every case with the skill as it is in the working tree.

    python -m cascode.skillrun SKILL_DIR            (run from the candidate's worktree, so a candidate's SKILL.md is what is read)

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


def main(argv=None) -> int:
    args = list(sys.argv[1:] if argv is None else argv)
    if len(args) != 1:
        print(__doc__, file=sys.stderr)
        return 2
    cases_file = Path(os.environ.get("MORPHOGEN_INPUTS", ".")) / "cases.jsonl"
    cases = [json.loads(x) for x in cases_file.read_text().splitlines() if x.strip()]
    from .models import _make_s1
    from .serve import DecisionService
    provider, _ = _make_s1("systemone", os.environ.get("CASCODE_DECIDER_URL", "http://127.0.0.1:8092"))
    # "auto": the skill folder's calibration.json only if the operator signed it (CASCODE_CALIBRATION_KEY), so a candidate's
    # own record cannot raise its decided rate (calibration/record.py)
    svc = DecisionService(Path(args[0]), tempfile.mkdtemp(prefix="skillrun-"), provider=provider, arm="s1_only", calibration="auto")
    try:
        for i, c in enumerate(cases):
            req = {k: v for k, v in c.items() if k in ("goal", "raw", "observation", "situation", "span")}
            r = svc.decide({**req, "episode_id": f"c{i}"})
            print(json.dumps({"case": c["case"], "group": c.get("group") or c["case"], "decided": r["status"] == "decided",
                              "action": r.get("action") if r["status"] == "decided" else None,
                              "params": r.get("params") if r["status"] == "decided" else None}))
    finally:
        svc.close()
    print(json.dumps({"cases": len(cases)}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
