"""Host bindings of the order desk for contract tests: raw samples and first observations."""
from __future__ import annotations

from systemone_harness import ActionSpace

from ..envs.seeded_order_desk import SPLITS, SeededOrderDesk, make_scenario
from ..evaluator.oracle import plan


def raw_samples(space: ActionSpace, seeds=SPLITS["dev"]) -> list[tuple[dict, str]]:
    """Every raw observation along the oracle's path on each seed (the first one for must-refuse)."""
    out = []
    for seed in seeds:
        env = SeededOrderDesk(seed)
        out.append((env.raw(), env.goal))
        for action, params in plan(seed, space) or []:
            env.execute(action, params)
            out.append((env.raw(), env.goal))
    return out


def goal_for_seed(seed: int) -> str:
    return make_scenario(seed).goal


def initial_fields_with(observer):
    def initial_fields(case: dict) -> dict:
        return observer(SeededOrderDesk(case["seed"]).raw(), case["goal"], None)["fields"]
    return initial_fields
