"""Record the eval cases of the order-desk skill in the Elixir tests (build step 3) from the Python order desk.

Each dev seed is played from its start along a shortest plan; at every state the oracle says which actions are on
one. A case is that state's input (the goal and the observer's fields) and the actions expected, none where the order
cannot be done as asked and the skill should abstain. The refunds, chargebacks and labels the old skill's cases.jsonl
says are not applicable are added, also expected to abstain.

    .venv/bin/python scripts/replay/record_order_desk_cases.py test/fixtures/skills/order-desk/system1/evals/cases.jsonl
"""
from __future__ import annotations

import importlib.util
import json
import random
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))

from cascode.envs.seeded_order_desk import SeededOrderDesk  # noqa: E402
from cascode.evaluator.oracle import _moves, plan_from  # noqa: E402
from cascode.skill.loader import load  # noqa: E402

SEEDS = range(1000, 1060)
SKILL = load(ROOT / "skills" / "order-desk")
spec = importlib.util.spec_from_file_location("order_desk_observer", SKILL.observer_path)
observer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(observer)


def case(cid: str, env: SeededOrderDesk, goal: str, expect: list[str]) -> dict:
    return {"id": cid, "input": {"env": "order-desk", "goal": goal, "fields": observer.observe(env.raw(), goal, None)["fields"]},
            "expect": expect}


def episode(seed: int):
    env, rng, step = SeededOrderDesk(seed), random.Random(seed), 0
    while (plan := plan_from(env, SKILL.space)) is None or plan:
        if plan is None:
            yield case(f"{seed}-{step}", env, env.goal, [])
            return
        here, best = env.snapshot(), []
        for action, params in list(_moves(env, SKILL.space, False)):
            env.restore(here)
            if env.execute(action, params).ok:
                rest = plan_from(env, SKILL.space)
                if rest is not None and len(rest) == len(plan) - 1:
                    best.append((action, params))
        env.restore(here)
        yield case(f"{seed}-{step}", env, env.goal, sorted({a for a, _ in best}))
        env.execute(*rng.choice(best))
        step += 1


out = [c for seed in SEEDS for c in episode(seed)]
out += [case(c["id"], SeededOrderDesk(c["seed"]), c["goal"], []) for c in SKILL.cases if c["expect"]["outcome"] == "not_applicable"]
Path(sys.argv[1]).write_text("".join(json.dumps(c, sort_keys=True) + "\n" for c in out))
print(len(out), "cases")
