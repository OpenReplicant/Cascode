"""`s1pair run --arm s1_only|s2_only --seeds 0-99` and helpers.

Offline by default (recorded System 1, scripted System 2). `--live` calls models over OpenRouter;
keys come from the environment or `--env-file` (values are never printed).
"""
from __future__ import annotations

import argparse
import json
import sys

from .experiment.runner import (DEFAULT_S1_MODEL, DEFAULT_S2_MODEL, DEFAULT_SKILL, POLICIES, ContractTestFailure,
                                load_env_file, parse_seeds, run_arm)
from .skill.loader import StaleSkillError


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="s1pair")
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("run", help="run an experiment arm over seeds")
    r.add_argument("--arm", default="s1_only", choices=["s1_only", "s2_only", "pair_step", "pair_hint"])
    r.add_argument("--seeds", default="0-99")
    r.add_argument("--policy", default="perfect", choices=POLICIES, help="recorded System 1 policy (offline)")
    r.add_argument("--live", action="store_true", help="call live models (needs OPENROUTER_API_KEY)")
    r.add_argument("--s1-model", default=DEFAULT_S1_MODEL, help="System 1 model id")
    r.add_argument("--s1-wire", default="decisions", choices=["decisions", "chat", "local", "systemone"],
                   help="decisions: OpenRouter /api/alpha/decisions (B1); chat: a chat LLM prompted into the contract (B6); "
                   "local: llama-server letter logprobs (B7), --s1-model = server URL; "
                   "systemone: a local decision server's /v1/systemone (B1), --s1-model = base URL")
    r.add_argument("--s2-model", default=DEFAULT_S2_MODEL,
                   help="OpenRouter chat model id, or claude-code/<haiku|sonnet|opus> for a Claude Code session on your plan")
    r.add_argument("--env-file", default=None, help="load KEY=VALUE lines (e.g. .env) before a live run")
    r.add_argument("--workers", type=int, default=1, help="episodes in parallel")
    r.add_argument("--skill", default=str(DEFAULT_SKILL))
    r.add_argument("--out", default="runs/latest")
    r.add_argument("--max-steps", type=int, default=40)
    r.add_argument("--host-policy", default=None, help="host policy YAML (e.g. sealed/host-policy.yaml); "
                   "sets thresholds, risk floors, approvals and budgets for every arm")
    s = sub.add_parser("schemas", help="write the c0 JSON Schemas")
    s.add_argument("--out", default="schemas/c0")
    a = ap.parse_args(argv)
    if a.cmd == "schemas":
        from .contracts.export import write
        for p in write(a.out):
            print(p)
        return 0
    if a.live and a.env_file:
        print(f"loaded from {a.env_file}: {', '.join(load_env_file(a.env_file)) or '(nothing new)'}", file=sys.stderr)
    try:
        summary = run_arm(a.arm, parse_seeds(a.seeds), a.out, policy=a.policy, skill_dir=a.skill, live=a.live,
                          s1_model=a.s1_model, s2_model=a.s2_model, max_steps=a.max_steps, workers=a.workers,
                          s1_wire=a.s1_wire, host_policy=a.host_policy)
    except (StaleSkillError, ContractTestFailure) as exc:
        print(f"refused: {exc}", file=sys.stderr)
        return 3
    print(json.dumps({k: v for k, v in summary.items() if k not in ("contract_tests", "skill")}, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
