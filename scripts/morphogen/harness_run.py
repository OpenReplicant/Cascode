"""Morphogen workload for the `cascode-harness` cell, offline: the BabyAI pair (System 1 and System 2 both recorded
policies, no model calls) on every seed in MORPHOGEN_INPUTS/seeds.json (unset: seeds 0-19).

What it measures is the harness's health, not task success: does every episode finish without the harness itself
failing (a trace that breaks its contract, a crash)? The 2026-12-08 bug (a) class. Prompt bugs such as (b) need a
live System 2 and are the τ² cell's (docs/integrations/morphogen-live-monitor.md). It prints no reward and no
evaluator outcome: one JSON line per seed {"case", "group", "status", "reason", "steps"}, a crashed episode as
{"case", "group", "status": "harness_error", "error"}, then {"seeds": n} (Morphogen drops the last JSON line).
"""
from __future__ import annotations

import json
import os
import sys
import tempfile
from pathlib import Path


def main() -> int:
    inputs = os.environ.get("MORPHOGEN_INPUTS")
    seeds = json.loads((Path(inputs) / "seeds.json").read_text()) if inputs else list(range(20))
    from cascode.experiment.runner import run_arm
    tmp = Path(tempfile.mkdtemp(prefix="harness-run-"))
    for seed in seeds:                       # one run per seed, so one crash costs one case, not the rest
        out = tmp / f"s{seed}"
        try:
            run_arm("pair_step", [seed], out, skill_dir="skills/babyai", policy="noisy", stop_early=False)
            t = json.loads(next((out / "traces").glob("*.json")).read_text())
            line = {"status": t["status"], "reason": t["reason"], "steps": len(t["steps"])}
        except Exception as e:               # the harness failed: that is the measurement
            line = {"status": "harness_error", "error": f"{type(e).__name__}: {str(e)[:200]}"}
        print(json.dumps({"case": str(seed), "group": str(seed), **line}), flush=True)
    print(json.dumps({"seeds": len(seeds)}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
