"""Morphogen workload for the `tau2-retail-pair` cell, live: the pair (System 1 the local decider, System 2 from
CASCODE_S2_MODEL) on every seed in MORPHOGEN_INPUTS/seeds.json (unset: the 74 train tasks, seeds 1000-1073).

The run never reports a reward. For each seed it prints τ²'s own record of the conversation with the reward
removed (CASCODE_TAU2_SIMS, envs/tau2_retail.py); the scorer (tau2_score.py, from the base) replays it in τ²'s
evaluator. One JSON line per seed {"case", "group", "seed", "simulation"} or {"case", "group", "status": "no_run",
"error"}, then {"seeds": n} (Morphogen drops the last JSON line).

Settings, from the operator's env file: CASCODE_DECIDER_URL (default http://127.0.0.1:8092), CASCODE_S2_MODEL
(default nvidia_nim/... as the τ² runs use), and the NIM key; offline tests set CASCODE_TAU2_OFFLINE=1 (recorded
System 1 and System 2, litellm's mock customer).
"""
from __future__ import annotations

import json
import os
import sys
import tempfile
from pathlib import Path


def main() -> int:
    inputs = os.environ.get("MORPHOGEN_INPUTS")
    seeds = json.loads((Path(inputs) / "seeds.json").read_text()) if inputs else list(range(1000, 1074))
    tmp = Path(tempfile.mkdtemp(prefix="tau2-run-"))
    os.environ["CASCODE_TAU2_SIMS"] = str(tmp / "sims")
    from cascode.experiment.runner import run_arm
    offline = os.environ.get("CASCODE_TAU2_OFFLINE") == "1"
    kw = {"policy": "perfect"} if offline else {
        "live": True, "s1_wire": "systemone", "s1_model": os.environ.get("CASCODE_DECIDER_URL", "http://127.0.0.1:8092"),
        "s2_model": os.environ["CASCODE_S2_MODEL"], "calibration": "auto"}
    for seed in seeds:
        err = ""
        try:
            run_arm("pair_step", [seed], tmp / f"s{seed}", skill_dir="skills/tau2-retail", stop_early=False, **kw)
        except Exception as e:               # a harness failure is an unsolved case, not a crash of the workload
            err = f"{type(e).__name__}: {str(e)[:200]}"
        f = tmp / "sims" / f"{seed}.json"
        if f.exists():
            rec = json.loads(f.read_text())
            line = {"seed": seed, "simulation": rec["simulation"]}
        else:
            line = {"status": "no_run", "error": err or "the episode ended before τ² did"}
        print(json.dumps({"case": str(seed), "group": str(seed), **line}), flush=True)
    print(json.dumps({"seeds": len(seeds)}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
