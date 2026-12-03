"""Recorded System 1 policies (binding B2) for offline runs. Each is `(state, questions) -> answers`
for upstream `RecordedProvider`. Choice answers put probability on every criterion and sum to 1
(contracts §2.2 binding requirements)."""
from __future__ import annotations

import json
from typing import Callable

Policy = Callable[[dict, dict], dict]


def choice_answer(criteria: dict, pick: str, p: float) -> dict:
    keys = list(criteria)
    rest = (1.0 - p) / (len(keys) - 1) if len(keys) > 1 else 0.0
    probs = {k: (p if k == pick else rest) for k in keys}
    if len(keys) == 1:
        probs[pick] = 1.0
    return {"type": "choice", "choice": pick, "probabilities": probs, "confidence": probs[pick]}


def _fill(questions: dict, answers: dict) -> dict:
    for k, q in questions.items():
        if k in answers:
            continue
        if q["type"] == "choice":
            answers[k] = choice_answer(q["criteria"], next(iter(q["criteria"])), 1.0 / len(q["criteria"]))
        elif q["type"] == "noul":
            answers[k] = {"type": "noul", "noul": 0.5}
        else:
            levels = q["criteria"]
            answers[k] = {"type": "score", "score": 0, "probabilities": {str(i): 1 / len(levels) for i in range(len(levels))},
                          "legend": {str(i): lv for i, lv in enumerate(levels)}, "confidence": 1 / len(levels)}
    return answers


def plan_policy(plan: list[tuple[str, dict]] | None, p: float = 0.97) -> Policy:
    """Replays a plan (from the oracle) as confident answers; no plan -> escalate at once."""
    queue = list(plan) if plan is not None else None

    def policy(state: dict, questions: dict) -> dict:
        crit = questions["next_action"]["criteria"]
        if queue is None:
            return _fill(questions, {"next_action": choice_answer(crit, "escalate", p),
                                     "goal_reached": {"type": "noul", "noul": 0.02}})
        if not queue:
            return _fill(questions, {"next_action": choice_answer(crit, "finish", p),
                                     "goal_reached": {"type": "noul", "noul": 0.98}})
        action, params = queue.pop(0)
        a = {"next_action": choice_answer(crit, action, p), "goal_reached": {"type": "noul", "noul": 0.02}}
        for pname, value in params.items():
            key = f"{action}__{pname}"
            a[key] = choice_answer(questions[key]["criteria"], value, p)
        return _fill(questions, a)

    return policy


def always(action: str, p: float) -> Policy:
    """`always("ship", 0.3)`: the recorded "always ship at 0.3" policy of harness-spec M1."""
    def policy(state: dict, questions: dict) -> dict:
        return _fill(questions, {"next_action": choice_answer(questions["next_action"]["criteria"], action, p),
                                 "goal_reached": {"type": "noul", "noul": 0.02}})
    return policy


def noisy_policy(env, space, error_rate: float = 0.15, seed: int = 0) -> Policy:
    """An offline System 1 that makes seeded mistakes, for threshold sweeps (harness-spec §10, M4).

    Each decision re-plans from the environment's current state with the oracle (like `perfect`, this
    stand-in for a model is built on the evaluator side; it is a test fixture, not a decision path), then
    with probability `error_rate` picks another offered action with random params. Confidence carries
    information but overlaps: right answers at U(0.55, 1.0), wrong ones at U(0.35, 0.9).
    With a hint at `state.memory.hint` (pair_hint) it makes no mistake and answers at U(0.9, 1.0):
    an offline assumption of full hint uptake, not a measurement.
    """
    import random

    from ..envs.seeded_order_desk import SeededOrderDesk
    from ..evaluator.oracle import plan_from

    rng = random.Random(f"noisy/{seed}/{env.seed}/{error_rate}")

    def policy(state: dict, questions: dict) -> dict:
        shadow = SeededOrderDesk(env.seed)
        shadow.restore(env.snapshot())
        p = plan_from(shadow, space)
        crit = questions["next_action"]["criteria"]
        if p is None:
            pick, params = "escalate", {}
        elif not p:
            pick, params = "finish", {}
        else:
            pick, params = p[0]
        hinted = bool((state.get("memory") or {}).get("hint"))
        wrong = rng.random() < error_rate and not hinted
        if wrong:
            others = [k for k in crit if k != pick]
            if others:
                pick = rng.choice(others)
                params = {}
                for key, q in questions.items():
                    if key.startswith(f"{pick}__") and q["type"] == "choice":
                        params[key.split("__", 1)[1]] = rng.choice(list(q["criteria"]))
        conf = rng.uniform(0.9, 1.0) if hinted else rng.uniform(0.35, 0.9) if wrong else rng.uniform(0.55, 1.0)
        a = {"next_action": choice_answer(crit, pick, conf),
             "goal_reached": {"type": "noul", "noul": 0.98 if pick == "finish" else 0.02}}
        for pname, value in params.items():
            key = f"{pick}__{pname}"
            if key in questions and value in questions[key]["criteria"]:
                a[key] = choice_answer(questions[key]["criteria"], value, conf)
        return _fill(questions, a)

    return policy


def oracle_system2(env, space):
    """Offline System 2 that re-plans from the environment's current state at every packet (a test
    fixture on the evaluator side, like `noisy_policy`). step: the plan's next action; hint: the same as
    text, ttl 1; audit: agree iff System 1's action is a next action of some shortest plan; no plan ->
    stop/abandon; goal met -> stop/finish."""
    from ..envs.seeded_order_desk import SeededOrderDesk
    from ..evaluator.labeler import OracleLabeler
    from ..s2.client import ScriptedSystem2

    risk = {n: a.risk for n, a in space.actions.items()}

    def fn(packet, skill_md):
        shadow = SeededOrderDesk(env.seed)
        shadow.restore(env.snapshot())
        if not shadow.hidden().solvable:
            return {"mode": "stop", "outcome": "abandon", "why": "the goal cannot be done with these actions"}
        from ..evaluator.oracle import plan_from
        p = plan_from(shadow, space)
        if packet.get("reason") == "audit":
            prop = packet.get("proposed") or {}
            label, _ = OracleLabeler(space, risk)._judge(shadow, prop.get("action"), dict(prop.get("params") or {}))
            if label == "optimal":
                return {"mode": "step", "action": prop["action"], "params": dict(prop.get("params") or {}),
                        "why": "audit: agree"}
        if p is None:
            return {"mode": "stop", "outcome": "abandon", "why": "goal unreachable"}
        if not p:
            return {"mode": "stop", "outcome": "finish", "why": "done"}
        action, params = p[0]
        if packet.get("mode_requested") == "hint":
            return {"mode": "hint", "hint": f"next: {action} {json.dumps(params, sort_keys=True)}", "ttl_steps": 1,
                    "why": "plan"}
        return {"mode": "step", "action": action, "params": dict(params), "why": "plan"}

    return ScriptedSystem2(fn, model="scripted/oracle-s2")
