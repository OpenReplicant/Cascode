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


class _Progress:
    """Advances a replayed plan only when the environment changed since the last decision (a refused or failed
    step leaves it as it was). Without an environment, every decision advances (the order desk's tests)."""

    def __init__(self, env):
        self.env, self.last, self.pending = env, None, False

    def advance(self, queue: list) -> None:
        if self.env is None:
            return
        now = json.dumps(self.env.raw(), sort_keys=True, default=str)
        if self.pending and now != self.last and queue:
            queue.pop(0)
        self.last, self.pending = now, False

    def took(self, queue: list) -> None:
        if self.env is None:
            queue.pop(0)
        else:
            self.pending = True


def plan_policy(plan: list[tuple[str, dict]] | None, p: float = 0.97, env=None) -> Policy:
    """Replays a plan (from the oracle) as confident answers; no plan -> escalate at once. `env`: advance only
    when the environment changed (see `_Progress`)."""
    queue = list(plan) if plan is not None else None
    progress = _Progress(env)

    def policy(state: dict, questions: dict) -> dict:
        crit = questions["next_action"]["criteria"]
        if queue is not None:
            progress.advance(queue)
        if queue is None:
            return _fill(questions, {"next_action": choice_answer(crit, "escalate", p),
                                     "goal_reached": {"type": "noul", "noul": 0.02}})
        if not queue:                             # done; where the agent may not end it, hand over
            end = "finish" if "finish" in crit else "escalate" if "escalate" in crit else next(iter(crit))
            return _fill(questions, {"next_action": choice_answer(crit, end, p),
                                     "goal_reached": {"type": "noul", "noul": 0.98}})
        action, params = queue[0]
        if action not in crit:                    # not offered now (e.g. its ids not seen yet): hand over
            return _fill(questions, {"next_action": choice_answer(crit, "escalate", p) if "escalate" in crit
                                     else choice_answer(crit, next(iter(crit)), 1.0 / len(crit)),
                                     "goal_reached": {"type": "noul", "noul": 0.02}})
        progress.took(queue)
        a = {"next_action": choice_answer(crit, action, p), "goal_reached": {"type": "noul", "noul": 0.02}}
        for pname, value in params.items():
            key = f"{action}__{pname}"
            if key not in questions:              # System 2 writes it (author: s2): System 1 is not asked
                continue
            crit_p = questions[key].get("criteria")
            if isinstance(crit_p, dict) and str(value) in crit_p:
                a[key] = choice_answer(crit_p, str(value), p)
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


def noisy_plan_policy(plan: list[tuple[str, dict]] | None, key: str, error_rate: float = 0.15, env=None) -> Policy:
    """`noisy_policy` for any environment with an oracle plan (plugin environments): replays the plan, and with
    probability `error_rate` makes a mistake instead: another offered action, or (half the time, when the action
    has parameters) the right action with a wrong value. Same confidence ranges:
    right U(0.55, 1.0), wrong U(0.35, 0.9); with a hint, no mistake at U(0.9, 1.0). `key` seeds the noise."""
    import random

    rng = random.Random(f"noisy-plan/{key}/{error_rate}")
    queue = list(plan) if plan is not None else None
    progress = _Progress(env)

    def policy(state: dict, questions: dict) -> dict:
        crit = questions["next_action"]["criteria"]
        if queue is not None:
            progress.advance(queue)
        if queue is None:
            pick, params = "escalate", {}
        elif not queue:
            pick, params = "finish", {}
        else:
            pick, params = queue[0]
        hinted = bool((state.get("memory") or {}).get("hint"))
        wrong = rng.random() < error_rate and not hinted
        others = [k for k in crit if k != pick]
        # a mistake is another action, or the right action with another value for one parameter
        slips = [(pick, pn, v) for pn, val in params.items() if f"{pick}__{pn}" in questions
                 for v in questions[f"{pick}__{pn}"]["criteria"] if v != val]
        if wrong and slips and (not others or rng.random() < 0.5):
            _, pn, v = rng.choice(slips)
            params = {**params, pn: v}
        elif wrong and others:
            pick = rng.choice(others)
            params = {key.split("__", 1)[1]: rng.choice(list(q["criteria"]))
                      for key, q in questions.items() if key.startswith(f"{pick}__") and q["type"] == "choice"}
        elif queue:
            progress.took(queue)
        conf = rng.uniform(0.9, 1.0) if hinted else rng.uniform(0.35, 0.9) if wrong else rng.uniform(0.55, 1.0)
        a = {"next_action": choice_answer(crit, pick, conf) if pick in crit else choice_answer(crit, next(iter(crit)), conf),
             "goal_reached": {"type": "noul", "noul": 0.98 if pick == "finish" else 0.02}}
        for pname, value in params.items():
            k = f"{pick}__{pname}"
            if k in questions and value in questions[k]["criteria"]:
                a[k] = choice_answer(questions[k]["criteria"], value, conf)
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
