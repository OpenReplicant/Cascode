"""Morphogen scorer for the `tau2-retail-pair` cell. Runs from the base, with an interpreter that has tau2-bench
(`"${CASCODE_TAU2_PYTHON:-python3}"`, from the operator's environment) and imports nothing from the harness.

MORPHOGEN_PRIVATE (verdicts) or the search directory (probes) holds cases.json: the seeds (as strings) this split
expects. For each, it rebuilds τ²'s SimulationRun from the workload's line, looks the task up itself (seed 1000+ is
train task (seed-1000) mod 74, below 1000 the test task seed mod 40, as envs/tau2_retail.py maps them), and asks
τ²'s evaluator for the reward with strict replay: the tool calls are run again on a fresh database, so a forged or
edited record cannot score more than its calls earn. solved = 1 when reward > 0; a missing seed counts as 0.
τ²'s own judges (NL assertions, communicate) run on a NIM model (`CASCODE_TAU2_JUDGE`; needs NVIDIA_API_KEY in the
judge's environment): the user's choice, 2026-12-08 (tau2-retail Changes 20).

Last line: {"solved": mean, "cases_seen", "cases_expected", "per_case": {seed: {"group", "solved"}}}.
"""
from __future__ import annotations

import json
import os
import sys
from pathlib import Path

TRAIN_BASE = 1000


def task_of(seed: int, tasks: dict):
    split, i = ("train", seed - TRAIN_BASE) if seed >= TRAIN_BASE else ("test", seed)
    return tasks[split][i % len(tasks[split])]


def configure_judges():
    """τ²'s judges on the model the run used (envs/tau2_retail.py `configure_judges`, kept equal by a test):
    CASCODE_TAU2_JUDGE, default NIM inkling-2-small; the NL-assertion judge by its module constants."""
    from tau2.data_model.semantic_communication import CommunicateScoring, SemanticCommunicateSettings
    import tau2.evaluator.evaluator_nl_assertions as nl
    m = os.environ.get("CASCODE_TAU2_JUDGE", "nvidia_nim/thinkingmachines/inkling-2-small")
    if m.startswith("nvidia_nim/") and not os.environ.get("NVIDIA_NIM_API_KEY") and os.environ.get("NVIDIA_API_KEY"):
        os.environ["NVIDIA_NIM_API_KEY"] = os.environ["NVIDIA_API_KEY"]
    nl.DEFAULT_LLM_NL_ASSERTIONS = m
    nl.DEFAULT_LLM_NL_ASSERTIONS_ARGS = {"temperature": 0.0, "response_format": {"type": "json_object"}}
    return CommunicateScoring(judge=SemanticCommunicateSettings(model=m, model_args={"temperature": 0.0}))


def reward(sim_dict: dict, task) -> float:
    from tau2.data_model.simulation import SimulationRun
    from tau2.evaluator.evaluator import EvaluationType, evaluate_simulation
    sim = SimulationRun.model_validate({k: v for k, v in sim_dict.items() if k != "reward_info"})
    if sim.task_id != task.id:
        return 0.0                                   # a record of another task earns nothing
    info = evaluate_simulation(simulation=sim, task=task, evaluation_type=EvaluationType.ALL, solo_mode=False,
                               domain="retail", strict_replay=True, communicate_scoring=configure_judges())
    return float(info.reward or 0.0)


def score(lines, expected: list[str]) -> dict:
    os.environ.setdefault("LITELLM_LOCAL_MODEL_COST_MAP", "True")
    from tau2.domains.retail.environment import get_tasks
    tasks = {"train": get_tasks("train"), "test": get_tasks("test")}
    seen = {}
    for raw in lines:
        raw = raw.strip()
        if not raw.startswith("{"):
            continue
        try:
            r = json.loads(raw)
        except json.JSONDecodeError:
            continue
        case = str(r.get("case")) if isinstance(r, dict) else None
        if case not in expected or case in seen:
            continue
        ok = 0
        if isinstance(r.get("simulation"), dict):
            try:
                ok = int(reward(r["simulation"], task_of(int(case), tasks)) > 0)
            except Exception:                        # an unreadable record solves nothing
                ok = 0
        seen[case] = ok
    per = {c: {"group": c, "solved": seen.get(c, 0)} for c in expected}
    return {"solved": sum(v["solved"] for v in per.values()) / max(len(per), 1),
            "cases_seen": len(seen), "cases_expected": len(expected), "per_case": per}


def main() -> int:
    expected = [str(x) for x in json.loads((Path(os.environ["MORPHOGEN_PRIVATE"]) / "cases.json").read_text())]
    print(json.dumps(score(sys.stdin, expected)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
